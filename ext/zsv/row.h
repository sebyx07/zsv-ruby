/* Row handling and conversion */
#ifndef ZSV_RUBY_ROW_H
#define ZSV_RUBY_ROW_H

#include "common.h"
#include "field_cache.h"

/* Turns the zsv cells of a row into a Ruby Array or Hash.
 * Every VALUE held here is reachable only through the C struct, so the owning
 * parser must call zsv_row_builder_mark() and zsv_row_builder_compact(). */
typedef struct {
    /* The row being built: the fields of an Array row, or key, value, key,
     * value ... of a Hash row, whose leading keys stay in place between rows */
    VALUE *slots;
    size_t count;    /* Slots in use (all of them are marked) */
    size_t capacity; /* Allocated slots */

    /* Layout of a row, resolved once by zsv_row_builder_set_layout() */
    VALUE headers;       /* Private frozen copy of the headers, nil for Array rows */
    size_t header_count; /* Columns named by the headers */
    size_t *columns;     /* Source column of each output field; unused for plain Array rows */
    size_t column_count; /* Output fields listed in columns */
    bool projected;      /* columns: was given, other fields are not built */

    bool drop_last_byte; /* The last field ends with a byte that is not in the input */

    zsv_field_cache_t *cache; /* Allocated once the parser has built a few rows */
    size_t uncached_rows;     /* Rows built without the cache */
    rb_encoding *encoding;    /* String encoding */
} zsv_row_builder_t;

/* Initialize row builder */
zsv_row_builder_t *zsv_row_builder_new(rb_encoding *encoding);

/* Free row builder */
void zsv_row_builder_free(zsv_row_builder_t *builder);

/* GC support */
void zsv_row_builder_mark(zsv_row_builder_t *builder);
void zsv_row_builder_compact(zsv_row_builder_t *builder);
size_t zsv_row_builder_memsize(const zsv_row_builder_t *builder);

/* Fix the shape of the rows. headers: an Array of the column names for Hash
 * rows, nil for Array rows. columns: an Array of the columns to build (indices
 * or header names), nil for all of them. Returns Qundef, or the first entry of
 * columns that names no column; the layout is unchanged then. */
VALUE zsv_row_builder_set_layout(zsv_row_builder_t *builder, VALUE headers, VALUE columns);

/* Build an Array of all the cells of the row zsv is at, whatever the layout (the header row) */
VALUE zsv_row_builder_array(zsv_row_builder_t *builder, zsv_parser zsv, size_t cell_count);

/* Build the row zsv is at in the current layout; a blank line has 0 cells */
VALUE zsv_row_builder_row(zsv_row_builder_t *builder, zsv_parser zsv, size_t cell_count);

#endif /* ZSV_RUBY_ROW_H */
