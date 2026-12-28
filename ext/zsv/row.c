/* Row handling and conversion implementation */
#include "row.h"

#define INITIAL_ROW_CAPACITY 32
/* Small inputs (a single parsed line) are not worth a cache */
#define ROWS_BEFORE_CACHE 16

zsv_row_builder_t *zsv_row_builder_new(rb_encoding *encoding)
{
    zsv_row_builder_t *builder = ZALLOC(zsv_row_builder_t);

    builder->headers = Qnil;
    builder->encoding = encoding;
    return builder;
}

void zsv_row_builder_free(zsv_row_builder_t *builder)
{
    if (builder) {
        xfree(builder->slots);
        xfree(builder->columns);
        xfree(builder->cache);
        xfree(builder);
    }
}

void zsv_row_builder_mark(zsv_row_builder_t *builder)
{
    rb_gc_mark_movable(builder->headers);
    for (size_t i = 0; i < builder->count; i++) {
        rb_gc_mark_movable(builder->slots[i]);
    }
    if (builder->cache) {
        zsv_field_cache_mark(builder->cache);
    }
}

void zsv_row_builder_compact(zsv_row_builder_t *builder)
{
    builder->headers = rb_gc_location(builder->headers);
    for (size_t i = 0; i < builder->count; i++) {
        builder->slots[i] = rb_gc_location(builder->slots[i]);
    }
    if (builder->cache) {
        zsv_field_cache_compact(builder->cache);
    }
}

size_t zsv_row_builder_memsize(const zsv_row_builder_t *builder)
{
    return sizeof(*builder) + builder->capacity * sizeof(VALUE) +
           builder->column_count * sizeof(size_t) + (builder->cache ? sizeof(*builder->cache) : 0);
}

static void zsv_row_builder_ensure_capacity(zsv_row_builder_t *builder, size_t needed)
{
    if (needed <= builder->capacity) {
        return;
    }

    size_t new_capacity = builder->capacity ? builder->capacity : INITIAL_ROW_CAPACITY;
    while (new_capacity < needed) {
        new_capacity *= 2;
    }

    ZSV_REALLOC_N(builder->slots, VALUE, new_capacity);
    builder->capacity = new_capacity;
}

/* ---- layout ----------------------------------------------------------------- */

/* Header strings are copied and frozen so that the caller mutating its
 * header array (or the strings in it) cannot change the keys mid-parse, and
 * so that inserting them does not dup an unfrozen String key on every row. */
static VALUE zsv_freeze_headers(VALUE headers)
{
    long count = RARRAY_LEN(headers);
    VALUE copy = rb_ary_new_capa(count);

    for (long i = 0; i < count; i++) {
        VALUE header = RARRAY_AREF(headers, i);
        rb_ary_push(copy, RB_TYPE_P(header, T_STRING) ? rb_str_new_frozen(header) : header);
    }

    return rb_ary_freeze(copy);
}

/* { header => index of its first column } */
static VALUE zsv_index_headers(VALUE headers)
{
    VALUE index = rb_hash_new();

    for (long i = 0; i < RARRAY_LEN(headers); i++) {
        VALUE header = RARRAY_AREF(headers, i);
        if (rb_hash_lookup2(index, header, Qundef) == Qundef) {
            rb_hash_aset(index, header, LONG2FIX(i));
        }
    }
    return index;
}

/* The column an entry of columns: stands for, or SIZE_MAX when there is none.
 * Without headers (index is nil) any index is a column, though a row can be
 * too short to have it. */
static size_t zsv_find_column(const zsv_row_builder_t *builder, VALUE index, VALUE entry)
{
    if (RB_INTEGER_TYPE_P(entry)) {
        size_t limit = NIL_P(index) ? SIZE_MAX : builder->header_count;
        size_t column = FIXNUM_P(entry) ? (size_t)FIX2LONG(entry) : SIZE_MAX - 1;
        return column < limit ? column : SIZE_MAX;
    }

    VALUE column = NIL_P(index) ? Qundef : rb_hash_lookup2(index, entry, Qundef);
    return column == Qundef ? SIZE_MAX : (size_t)FIX2LONG(column);
}

/* Append a column to the layout. The first column of a repeated header name
 * wins, as in CSV::Row#to_h; seen holds the names listed so far. */
static void zsv_row_builder_add_column(zsv_row_builder_t *builder, VALUE seen, size_t column)
{
    if (!NIL_P(builder->headers)) {
        VALUE header = RARRAY_AREF(builder->headers, (long)column);
        if (rb_hash_lookup2(seen, header, Qundef) != Qundef) {
            return;
        }
        rb_hash_aset(seen, header, Qtrue);
    }
    builder->columns[builder->column_count++] = column;
}

/* Returns Qundef, or the entry of columns that names no column */
static VALUE zsv_row_builder_select_columns(zsv_row_builder_t *builder, VALUE columns)
{
    VALUE index = NIL_P(builder->headers) ? Qnil : zsv_index_headers(builder->headers);
    VALUE seen = rb_hash_new();

    ZSV_REALLOC_N(builder->columns, size_t, RARRAY_LEN(columns));
    for (long i = 0; i < RARRAY_LEN(columns); i++) {
        VALUE entry = RARRAY_AREF(columns, i);
        size_t column = zsv_find_column(builder, index, entry);
        if (column == SIZE_MAX) {
            return entry;
        }
        zsv_row_builder_add_column(builder, seen, column);
    }
    return Qundef;
}

static void zsv_row_builder_select_all(zsv_row_builder_t *builder)
{
    VALUE seen = rb_hash_new();

    ZSV_REALLOC_N(builder->columns, size_t, builder->header_count);
    for (size_t column = 0; column < builder->header_count; column++) {
        zsv_row_builder_add_column(builder, seen, column);
    }
}

VALUE zsv_row_builder_set_layout(zsv_row_builder_t *builder, VALUE headers, VALUE columns)
{
    bool keyed = !NIL_P(headers);

    builder->count = 0;
    builder->column_count = 0;
    builder->projected = !NIL_P(columns);
    builder->headers = keyed ? zsv_freeze_headers(headers) : Qnil;
    builder->header_count = keyed ? (size_t)RARRAY_LEN(builder->headers) : 0;

    if (builder->projected) {
        VALUE missing = zsv_row_builder_select_columns(builder, columns);
        if (missing != Qundef) {
            return missing;
        }
    } else if (keyed) {
        zsv_row_builder_select_all(builder);
    }

    if (keyed) {
        zsv_row_builder_ensure_capacity(builder, 2 * builder->column_count);
        for (size_t i = 0; i < builder->column_count; i++) {
            builder->slots[2 * i] = RARRAY_AREF(builder->headers, (long)builder->columns[i]);
            builder->slots[2 * i + 1] = Qnil;
        }
        builder->count = 2 * builder->column_count;
    }
    return Qundef;
}

/* ---- rows ------------------------------------------------------------------- */

/* Undo zsv_end_input() for a quoted field that is not closed. A field that is
 * nothing but the opening quote stays that quote, as zsv has it. */
static struct zsv_cell zsv_drop_last_byte(struct zsv_cell cell)
{
    if (cell.len > 1) {
        cell.len--;
    } else {
        cell.str = (unsigned char *)"\"";
    }
    return cell;
}

static inline VALUE zsv_row_builder_field(zsv_row_builder_t *builder, zsv_parser zsv, size_t column)
{
    struct zsv_cell cell = zsv_get_cell(zsv, column);
    if (builder->drop_last_byte && column + 1 == zsv_cell_count(zsv)) {
        cell = zsv_drop_last_byte(cell);
    }
    const char *data = (const char *)cell.str;

    if (builder->cache && cell.len <= ZSV_FIELD_CACHE_MAX_LENGTH) {
        return zsv_field_cache_fetch(builder->cache, column, data, cell.len, builder->encoding);
    }
    return zsv_field_new(data, cell.len, builder->encoding);
}

/* Creating a field can run the GC, which is why slots counts (and the parser
 * marks) the fields collected so far. */
VALUE zsv_row_builder_array(zsv_row_builder_t *builder, zsv_parser zsv, size_t cell_count)
{
    builder->count = 0;
    zsv_row_builder_ensure_capacity(builder, cell_count);
    for (size_t i = 0; i < cell_count; i++) {
        builder->slots[i] = zsv_row_builder_field(builder, zsv, i);
        builder->count++;
    }
    return rb_ary_new_from_values((long)cell_count, builder->slots);
}

static VALUE zsv_row_builder_projected_array(zsv_row_builder_t *builder, zsv_parser zsv,
                                             size_t cell_count)
{
    if (cell_count == 0) {
        return rb_ary_new();
    }

    builder->count = 0;
    zsv_row_builder_ensure_capacity(builder, builder->column_count);
    for (size_t i = 0; i < builder->column_count; i++) {
        size_t column = builder->columns[i];
        builder->slots[i] =
            column < cell_count ? zsv_row_builder_field(builder, zsv, column) : Qnil;
        builder->count++;
    }
    return rb_ary_new_from_values((long)builder->column_count, builder->slots);
}

static VALUE zsv_row_builder_hash(zsv_row_builder_t *builder, zsv_parser zsv, size_t cell_count)
{
    size_t keyed = 2 * builder->column_count;

    /* Like CSV, every header is a key; missing trailing fields are nil */
    for (size_t i = 0; i < builder->column_count; i++) {
        size_t column = builder->columns[i];
        builder->slots[2 * i + 1] =
            column < cell_count ? zsv_row_builder_field(builder, zsv, column) : Qnil;
    }

    /* Rare case: more cells than headers, add with numeric keys */
    if (!builder->projected && cell_count > builder->header_count) {
        zsv_row_builder_ensure_capacity(builder, keyed + 2 * (cell_count - builder->header_count));
        for (size_t i = builder->header_count; i < cell_count; i++) {
            VALUE field = zsv_row_builder_field(builder, zsv, i);
            builder->slots[builder->count++] = SIZET2NUM(i);
            builder->slots[builder->count++] = field;
        }
    }

    VALUE hash = rb_hash_new_capa((long)(builder->count / 2));
    rb_hash_bulk_insert((long)builder->count, builder->slots, hash);
    builder->count = keyed;
    return hash;
}

VALUE zsv_row_builder_row(zsv_row_builder_t *builder, zsv_parser zsv, size_t cell_count)
{
    if (!builder->cache && ++builder->uncached_rows > ROWS_BEFORE_CACHE) {
        builder->cache = zsv_field_cache_new();
    }

    if (!NIL_P(builder->headers)) {
        return zsv_row_builder_hash(builder, zsv, cell_count);
    }
    if (builder->projected) {
        return zsv_row_builder_projected_array(builder, zsv, cell_count);
    }
    return zsv_row_builder_array(builder, zsv, cell_count);
}
