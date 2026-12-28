/* Parser wrapper implementation using zsv's callback API
 *
 * zsv pushes rows into zsv_row_handler() from inside zsv_parse_more(). Ruby
 * code that can raise (allocation, Hash#[]= on custom header objects, IO#read)
 * therefore runs below zsv's C frames. A longjmp through those frames would
 * leave zsv half-way through a buffer, so every callback runs its Ruby code
 * under rb_protect(), records the jump state, and returns normally; the
 * exception is re-raised once control is back in our code, after the parser
 * has been closed.
 *
 * Errors in the data (a row over a limit, malformed CSV in strict mode) are
 * not raised where they are found: the rows before them are already parsed but
 * not returned yet. They wait in pending_error until row_buffer is drained, so
 * the rows a caller sees do not depend on how the input was cut into chunks.
 *
 * Row size: zsv holds a row in one buffer and, when a row fills it, warns
 * through errprintf and hands the row on cut short. The buffer is therefore
 * sized to hold any row of max_row_size bytes, a longer one is an error, and
 * so is the truncation warning: no row is ever returned incomplete. zsv's
 * overflow_row_handler is not used: zsv 1.4.4 calls it with its own scanner as
 * the context instead of ours. */
#include "parser.h"
#include <errno.h>
#include <string.h>

#define BYTE_ORDER_MARK "\xEF\xBB\xBF"

static ID id_new;
static ID id_read;
static ID id_rewind;

static void zsv_parser_create_zsv(zsv_ruby_parser_t *parser);

void zsv_parser_init_struct(zsv_ruby_parser_t *parser)
{
    memset(parser, 0, sizeof(*parser));
    parser->source = Qnil;
    parser->row_buffer = Qnil;
    parser->headers = Qnil;
    parser->pending_error = Qnil;
    parser->closed = true; /* until zsv_parser_create_zsv() */
    zsv_options_init(&parser->options);
}

/* ---- GC support ---------------------------------------------------------- */

void zsv_parser_mark(zsv_ruby_parser_t *parser)
{
    rb_gc_mark_movable(parser->source);
    rb_gc_mark_movable(parser->row_buffer);
    rb_gc_mark_movable(parser->headers);
    rb_gc_mark_movable(parser->pending_error);
    rb_gc_mark_movable(parser->options.header_array);
    rb_gc_mark_movable(parser->options.columns);
    if (parser->row_builder) {
        zsv_row_builder_mark(parser->row_builder);
    }
}

void zsv_parser_compact(zsv_ruby_parser_t *parser)
{
    parser->source = rb_gc_location(parser->source);
    parser->row_buffer = rb_gc_location(parser->row_buffer);
    parser->headers = rb_gc_location(parser->headers);
    parser->pending_error = rb_gc_location(parser->pending_error);
    parser->options.header_array = rb_gc_location(parser->options.header_array);
    parser->options.columns = rb_gc_location(parser->options.columns);
    if (parser->row_builder) {
        zsv_row_builder_compact(parser->row_builder);
    }
}

size_t zsv_parser_memsize(const zsv_ruby_parser_t *parser)
{
    size_t size = sizeof(*parser);
    if (parser->row_builder) {
        size += zsv_row_builder_memsize(parser->row_builder);
    }
    if (parser->zsv) {
        size += parser->zsv_buffer_size;
    }
    return size;
}

/* ---- zsv callbacks --------------------------------------------------------- */

/* An empty unquoted line: CSV returns [] for it, not [""] */
static bool zsv_parser_blank_row(zsv_ruby_parser_t *parser, size_t cell_count)
{
    if (cell_count == 0) {
        return true;
    }
    if (cell_count != 1) {
        return false;
    }
    struct zsv_cell cell = zsv_get_cell(parser->zsv, 0);
    return cell.len == 0 && !(cell.quoted & ZSV_PARSER_QUOTE_CLOSED);
}

/* Stop at an error in the data. A malformed record has a number: 1-based, as
 * in CSV ("... in line N.") */
static void zsv_parser_fail(zsv_ruby_parser_t *parser, VALUE klass, VALUE message, size_t record)
{
    parser->pending_error = rb_funcall(klass, id_new, 2, message, SIZET2NUM(record));
}

static void zsv_parser_fail_row_too_long(zsv_ruby_parser_t *parser, size_t record)
{
    zsv_parser_fail(
        parser, eMalformedCSVError,
        rb_sprintf("Row longer than max_row_size (%u bytes)", parser->options.max_row_size),
        record);
}

/* The first row holds the headers: rows are Hashes from here on */
static void zsv_parser_read_headers(zsv_ruby_parser_t *parser, size_t cell_count)
{
    parser->headers = zsv_row_builder_array(parser->row_builder, parser->zsv, cell_count);
    parser->header_expected = false;

    VALUE missing =
        zsv_row_builder_set_layout(parser->row_builder, parser->headers, parser->options.columns);
    if (missing != Qundef) {
        parser->pending_error = rb_exc_new_str(
            eZSVError, rb_sprintf("column %+" PRIsVALUE " not found in the header row", missing));
    }
}

/* The bytes of the current row, without its line ending. zsv_finish() (done is
 * set) reports the row it completes with bytes of its own. */
static size_t zsv_parser_row_length(const zsv_ruby_parser_t *parser)
{
    return parser->done ? parser->last_row_length : zsv_row_length_raw_bytes(parser->zsv);
}

static VALUE zsv_row_handler_body(VALUE arg)
{
    zsv_ruby_parser_t *parser = (zsv_ruby_parser_t *)arg;
    parser->record_count++;

    if (parser->row_truncated || zsv_parser_row_length(parser) > parser->options.max_row_size) {
        zsv_parser_fail_row_too_long(parser, parser->record_count);
        return Qnil;
    }
    if (parser->column_overflow) {
        zsv_parser_fail(
            parser, eMalformedCSVError,
            rb_sprintf("Row with more than max_columns (%u) fields", parser->options.max_columns),
            parser->record_count);
        return Qnil;
    }

    /* Skip lines if configured */
    if (parser->lines_skipped < (size_t)parser->options.skip_lines) {
        parser->lines_skipped++;
        return Qnil;
    }

    size_t cell_count = zsv_cell_count(parser->zsv);
    if (zsv_parser_blank_row(parser, cell_count)) {
        cell_count = 0;
    }

    if (parser->header_expected) {
        if (cell_count > 0) { /* blank lines before the header row are skipped */
            zsv_parser_read_headers(parser, cell_count);
        }
        return Qnil;
    }

    rb_ary_push(parser->row_buffer,
                zsv_row_builder_row(parser->row_builder, parser->zsv, cell_count));
    return Qnil;
}

static void zsv_row_handler(void *ctx)
{
    zsv_ruby_parser_t *parser = (zsv_ruby_parser_t *)ctx;
    if (parser->exception_state || !NIL_P(parser->pending_error)) {
        return; /* an earlier row ended the parse; drop the rest of this chunk */
    }
    rb_protect(zsv_row_handler_body, (VALUE)parser, &parser->exception_state);
}

/* zsv prints warnings to stderr. Silence them, and turn the two that mean
 * data loss into errors: both are printed just before the damaged row reaches
 * zsv_row_handler, which raises. */
static int zsv_errprintf(void *ctx, const char *format, ...)
{
    zsv_ruby_parser_t *parser = (zsv_ruby_parser_t *)ctx;
    if (strstr(format, "exceeds row max") != NULL) {
        parser->column_overflow = true; /* columns beyond max_columns dropped */
    } else if (strstr(format, "truncated") != NULL) {
        parser->row_truncated = true; /* a row that filled the whole buffer */
    }
    return 0;
}

/* ---- sources ---------------------------------------------------------------- */

static VALUE zsv_run_interrupts(VALUE unused)
{
    (void)unused;
    rb_thread_check_ints();
    return Qnil;
}

static size_t zsv_file_read(zsv_ruby_parser_t *parser, char *buffer, size_t size)
{
    size_t length = 0;
    for (;;) {
        errno = 0;
        length += fread(buffer + length, 1, size - length, parser->file);
        if (!ferror(parser->file)) {
            return length;
        }
        if (errno != EINTR) {
            parser->file_error = errno ? errno : EIO;
            return length;
        }
        /* A signal while a pipe was empty: run its handler, then read on */
        clearerr(parser->file);
        rb_protect(zsv_run_interrupts, Qnil, &parser->exception_state);
        if (parser->exception_state) {
            return length;
        }
    }
}

static size_t zsv_string_read(zsv_ruby_parser_t *parser, char *buffer, size_t size)
{
    /* The source is frozen, so its length cannot change between reads. The
     * pointer is re-read on every call because GC compaction may move it. */
    size_t available = (size_t)RSTRING_LEN(parser->source) - parser->source_offset;
    size_t length = available < size ? available : size;

    memcpy(buffer, RSTRING_PTR(parser->source) + parser->source_offset, length);
    parser->source_offset += length;
    return length;
}

typedef struct {
    zsv_ruby_parser_t *parser;
    size_t requested;
} zsv_io_read_args_t;

static VALUE zsv_io_read_chunk(VALUE arg)
{
    zsv_io_read_args_t *args = (zsv_io_read_args_t *)arg;
    VALUE io = args->parser->source;
    VALUE chunk = rb_funcall(io, id_read, 1, SIZET2NUM(args->requested));

    if (NIL_P(chunk)) {
        return Qnil;
    }
    StringValue(chunk);
    if ((size_t)RSTRING_LEN(chunk) > args->requested) {
        rb_raise(rb_eIOError, "%s#read returned more bytes than requested", rb_obj_classname(io));
    }
    return chunk;
}

static size_t zsv_io_read(zsv_ruby_parser_t *parser, char *buffer, size_t size)
{
    zsv_io_read_args_t args = {parser, size};
    VALUE chunk = rb_protect(zsv_io_read_chunk, (VALUE)&args, &parser->exception_state);
    if (parser->exception_state || NIL_P(chunk)) {
        return 0; /* zsv sees EOF; the driver re-raises the exception */
    }

    size_t length = (size_t)RSTRING_LEN(chunk);
    memcpy(buffer, RSTRING_PTR(chunk), length);
    RB_GC_GUARD(chunk);
    return length;
}

static size_t zsv_source_read(zsv_ruby_parser_t *parser, char *buffer, size_t size)
{
    switch (parser->source_kind) {
        case ZSV_SOURCE_FILE:
            return zsv_file_read(parser, buffer, size);
        case ZSV_SOURCE_STRING:
            return zsv_string_read(parser, buffer, size);
        case ZSV_SOURCE_IO:
            return zsv_io_read(parser, buffer, size);
    }
    return 0;
}

/* How much to read when zsv has room for space bytes. zsv asks for all the free
 * space in its buffer and gets buffer_size bytes at most, so that few rows are
 * alive at once. It gets more when the row it is in the middle of is longer
 * than that: zsv moves this row to the front of the buffer before every read,
 * and reading as much again each time keeps the cost of a long row linear. */
static size_t zsv_parser_read_size(const zsv_ruby_parser_t *parser, size_t space)
{
    size_t unfinished_row = parser->zsv_buffer_size - space;
    size_t size = parser->options.buffer_size;
    if (size < unfinished_row) {
        size = unfinished_row;
    }
    return size < space ? size : space;
}

/* The first read. zsv asks for three bytes to look for a byte order mark, and
 * takes fewer for an input without one. An IO can return the mark in pieces:
 * collect it, but never wait for more once the bytes cannot be one. */
static size_t zsv_read_start(zsv_ruby_parser_t *parser, char *buffer, size_t size)
{
    size_t length = 0;
    size_t piece;
    do {
        piece = zsv_source_read(parser, buffer + length, size - length);
        length += piece;
    } while (piece > 0 && length < size && !memcmp(buffer, BYTE_ORDER_MARK, length));
    return length;
}

/* Run the strict check on the bytes just read; returns how many zsv may see.
 * After an error that is none, but the malformed line is read on as far as the
 * check asks for. */
static size_t zsv_strict_filter(zsv_ruby_parser_t *parser, char *buffer, size_t length, size_t size)
{
    size_t accepted = zsv_strict_check(&parser->strict, buffer, length);
    size_t lookahead;
    while (accepted == 0 && length > 0 && (lookahead = zsv_strict_lookahead(&parser->strict)) > 0) {
        length = zsv_source_read(parser, buffer, lookahead < size ? lookahead : size);
        zsv_strict_check(&parser->strict, buffer, length);
    }
    if (length == 0) {
        zsv_strict_finish(&parser->strict);
    }
    return accepted;
}

static bool zsv_ends_line(char byte)
{
    return byte == '\n' || byte == '\r';
}

/* The end of the input. zsv 1.4.4 returns a wrong last field when it is quoted,
 * holds an escaped quote and no line ending follows it (a,"x ""y"""): its
 * zsv_finish() takes the closing quote for data. So the last row always gets a
 * line ending. Either that ends the row, as in any other input, or the input
 * ends inside a quoted field: only then does zsv_finish() still find a row, and
 * the byte added here is the last one of its last field, where the row builder
 * drops it. */
static size_t zsv_end_input(zsv_ruby_parser_t *parser, char *buffer, size_t unfinished_row)
{
    bool intact = !parser->exception_state && !parser->file_error && !parser->strict.error;
    if (!parser->input_ended && intact && !zsv_ends_line(parser->last_byte)) {
        parser->input_ended = true;
        parser->line_ending_added = true;
        buffer[0] = '\n';
        return 1;
    }

    /* zsv has now scanned everything: what it still holds is the last row */
    parser->input_ended = true;
    parser->last_row_length = unfinished_row;
    if (parser->line_ending_added && unfinished_row > 0) {
        parser->last_row_length--;
    }
    return 0;
}

/* zsv's read callback, for every source */
static size_t zsv_read_handler(void *data, size_t size, size_t count, void *ctx)
{
    zsv_ruby_parser_t *parser = (zsv_ruby_parser_t *)ctx;
    char *buffer = data;
    size_t space = size * count;
    /* zsv offers all the free space after the unfinished row, except in the
     * first read, which is for the byte order mark only */
    size_t unfinished_row = parser->started ? parser->zsv_buffer_size - space : 0;
    size_t lookahead = zsv_strict_lookahead(&parser->strict);
    if (parser->exception_state || space == 0) {
        return 0;
    }
    if (parser->input_ended || (parser->strict.error && lookahead == 0)) {
        return zsv_end_input(parser, buffer, unfinished_row);
    }

    size_t length;
    size_t wanted = zsv_parser_read_size(parser, space);
    if (lookahead > 0 && lookahead < wanted) {
        wanted = lookahead;
    }
    if (parser->started) {
        length = zsv_source_read(parser, buffer, wanted);
    } else {
        parser->started = true;
        length = zsv_read_start(parser, buffer, wanted);
        if (length == strlen(BYTE_ORDER_MARK) && !memcmp(buffer, BYTE_ORDER_MARK, length)) {
            return length; /* zsv drops it: the input starts after it */
        }
    }

    if (parser->options.strict) {
        length = zsv_strict_filter(parser, buffer, length, wanted);
    }
    if (length == 0) {
        return zsv_end_input(parser, buffer, unfinished_row);
    }
    parser->last_byte = buffer[length - 1];
    return length;
}

/* ---- setup ------------------------------------------------------------------ */

/* Bytes zsv's buffer has room for after a row: the line ending, which can be
 * the one of zsv_end_input(), the quote zsv_finish() closes an unclosed field
 * with, and a character the strict check does not know to be invalid yet. zsv
 * cuts a row short when the row alone fills the buffer. */
#define ROW_END_ROOM (2 + ZSV_STRICT_MAX_CHARACTER)

/* zsv's buffer holds a row of max_row_size bytes, and one read. A String source
 * never needs more than its own length. */
static size_t zsv_parser_buffer_size(const zsv_ruby_parser_t *parser)
{
    size_t size = (size_t)parser->options.max_row_size + ROW_END_ROOM;
    if (size < ROW_END_ROOM) { /* 32-bit size_t and max_row_size near UINT_MAX */
        size = SIZE_MAX;
    }
    if (size < parser->options.buffer_size) {
        size = parser->options.buffer_size;
    }
    if (parser->source_kind == ZSV_SOURCE_STRING) {
        size_t whole_input = (size_t)RSTRING_LEN(parser->source) + ROW_END_ROOM;
        size = size < whole_input ? size : whole_input;
    }
    return size;
}

/* The cells zsv allocates for a row: a String has no more fields than bytes */
static unsigned zsv_parser_max_columns(const zsv_ruby_parser_t *parser)
{
    unsigned max_columns = parser->options.max_columns;
    if (parser->source_kind == ZSV_SOURCE_STRING &&
        (size_t)RSTRING_LEN(parser->source) < max_columns) {
        max_columns = (unsigned)RSTRING_LEN(parser->source) + 1;
    }
    return max_columns;
}

static void zsv_parser_create_zsv(zsv_ruby_parser_t *parser)
{
    struct zsv_opts zopts;
    memset(&zopts, 0, sizeof(zopts));

    zopts.delimiter = parser->options.delimiter;
    zopts.buffsize = zsv_parser_buffer_size(parser);
    /* zsv only uses max_row_size to grow buffsize to twice its value: pass
     * half the buffer so zsv keeps ours (and its unsigned doubling cannot
     * wrap); the row limit itself is enforced by zsv_row_handler_body */
    zopts.max_row_size =
        (unsigned)(zopts.buffsize / 2 < UINT_MAX / 2 ? zopts.buffsize / 2 : UINT_MAX / 2);
    zopts.max_columns = zsv_parser_max_columns(parser);
    zopts.keep_empty_header_rows = 1; /* we handle blank lines ourselves */
    zopts.row_handler = zsv_row_handler;
    zopts.ctx = parser;
    zopts.errprintf = zsv_errprintf;
    zopts.errf = parser;
    zopts.read = zsv_read_handler;
    zopts.stream = parser;

    parser->zsv = zsv_new(&zopts);
    parser->closed = parser->zsv == NULL;
    if (parser->closed) {
        rb_raise(rb_eNoMemError, "failed to create zsv parser");
    }
    parser->zsv_buffer_size = zopts.buffsize; /* zsv raises it to its minimum */
}

/* Fix the shape of the rows, unless the header row that decides it is still to
 * be read (zsv_parser_read_headers) */
static void zsv_parser_set_layout(zsv_ruby_parser_t *parser)
{
    VALUE columns = parser->header_expected ? Qnil : parser->options.columns;
    VALUE missing = zsv_row_builder_set_layout(parser->row_builder, parser->headers, columns);
    if (missing != Qundef) {
        rb_raise(rb_eArgError, "column %+" PRIsVALUE " is not one of the headers", missing);
    }
}

static void zsv_parser_reset_state(zsv_ruby_parser_t *parser)
{
    parser->record_count = 0;
    parser->lines_skipped = 0;
    parser->started = false;
    parser->input_ended = false;
    parser->line_ending_added = false;
    parser->last_byte = '\n';
    parser->row_builder->drop_last_byte = false;
    parser->done = false;
    parser->column_overflow = false;
    parser->row_truncated = false;
    parser->file_error = 0;
    parser->exception_state = 0;
    parser->pending_error = Qnil;
    zsv_strict_reset(&parser->strict, parser->options.encoding, parser->options.delimiter,
                     parser->options.max_row_size);
    parser->row_buffer = rb_ary_new();

    /* Given headers are the column names; otherwise the first row has them */
    parser->headers = parser->options.header_array;
    parser->header_expected = parser->options.headers && NIL_P(parser->headers);
    zsv_parser_set_layout(parser);
}

/* Parse options and allocate Ruby-side state. Runs before any OS resource is
 * acquired so an invalid option cannot leak a FILE*. */
static void zsv_parser_setup(zsv_ruby_parser_t *parser, VALUE opts_hash)
{
    zsv_options_parse(opts_hash, &parser->options);
    parser->row_builder = zsv_row_builder_new(parser->options.encoding);
    zsv_parser_reset_state(parser);
}

void zsv_parser_init_path(zsv_ruby_parser_t *parser, VALUE path, VALUE opts_hash)
{
    FilePathValue(path);
    zsv_parser_setup(parser, opts_hash);

    while (!(parser->file = fopen(RSTRING_PTR(path), "rb"))) {
        if (errno != EINTR) { /* a signal while a named pipe had no writer */
            rb_sys_fail_str(path);
        }
        rb_thread_check_ints();
    }
    RB_GC_GUARD(path);
    parser->source_kind = ZSV_SOURCE_FILE;
    zsv_parser_create_zsv(parser);
}

void zsv_parser_init_string(zsv_ruby_parser_t *parser, VALUE string, VALUE opts_hash)
{
    StringValue(string);
    zsv_parser_setup(parser, opts_hash);

    /* A frozen copy (sharing the buffer) so mutating the caller's string
     * during the parse cannot free or change the bytes zsv is reading */
    parser->source = rb_str_new_frozen(string);
    parser->source_kind = ZSV_SOURCE_STRING;
    zsv_parser_create_zsv(parser);
}

void zsv_parser_init_io(zsv_ruby_parser_t *parser, VALUE io, VALUE opts_hash)
{
    if (!rb_respond_to(io, id_read)) {
        rb_raise(rb_eTypeError, "expected an IO-like object responding to #read, got %s",
                 rb_obj_classname(io));
    }
    zsv_parser_setup(parser, opts_hash);

    parser->source = io;
    parser->source_kind = ZSV_SOURCE_IO;
    zsv_parser_create_zsv(parser);
}

/* ---- teardown --------------------------------------------------------------- */

/* Release zsv and the FILE*. Never calls into Ruby: runs from dfree during GC. */
static void zsv_parser_release(zsv_ruby_parser_t *parser)
{
    parser->closed = true;

    if (parser->zsv) {
        zsv_delete(parser->zsv);
        parser->zsv = NULL;
    }

    if (parser->file) {
        fclose(parser->file);
        parser->file = NULL;
    }
}

void zsv_parser_free(zsv_ruby_parser_t *parser)
{
    if (!parser)
        return;

    zsv_parser_release(parser);
    zsv_row_builder_free(parser->row_builder);
    xfree(parser);
}

static void zsv_parser_ensure_not_parsing(zsv_ruby_parser_t *parser)
{
    if (parser->parsing) {
        rb_raise(eZSVError, "ZSV::Parser is in use (re-entered from a callback or another thread)");
    }
}

void zsv_parser_close(zsv_ruby_parser_t *parser)
{
    zsv_parser_ensure_not_parsing(parser);
    zsv_parser_release(parser);
}

/* ---- parsing ------------------------------------------------------------------ */

static const char *zsv_strict_message(zsv_strict_error_t error)
{
    switch (error) {
        case ZSV_STRICT_ILLEGAL_QUOTING:
            return "Illegal quoting";
        case ZSV_STRICT_TEXT_AFTER_QUOTE:
            return "Any value after quoted field isn't allowed";
        case ZSV_STRICT_UNCLOSED_QUOTE:
            return "Unclosed quoted field";
        case ZSV_STRICT_INVALID_ENCODING:
            return "Invalid byte sequence in";
        case ZSV_STRICT_OK:
            break;
    }
    return "";
}

/* The strict check cut the input inside a record: zsv has completed all those
 * before it, and the unfinished one is the malformed one. When that is already
 * over the limit, the limit is the error: with a smaller buffer_size the rest
 * of the row is never read. */
static void zsv_parser_fail_strict(zsv_ruby_parser_t *parser, zsv_strict_error_t error)
{
    size_t length = parser->last_row_length - parser->strict.invalid_length;
    if (length > parser->options.max_row_size) {
        zsv_parser_fail_row_too_long(parser, parser->record_count + 1);
        return;
    }

    bool encoding = error == ZSV_STRICT_INVALID_ENCODING;
    VALUE message = rb_str_new_cstr(zsv_strict_message(error));
    if (encoding) {
        rb_str_catf(message, " %s", rb_enc_name(parser->options.encoding));
    }
    zsv_parser_fail(parser, encoding ? eInvalidEncodingError : eMalformedCSVError, message,
                    parser->record_count + 1);
}

/* Feed zsv one buffer of input; at the end of the input flush the final row
 * with zsv_finish(), exactly once, unless that row is malformed. Ruby code only
 * runs under rb_protect() while zsv does. */
static void zsv_parser_parse_chunk(zsv_ruby_parser_t *parser)
{
    parser->parsing = true;
    enum zsv_status status = zsv_parse_more(parser->zsv);
    if (status == zsv_status_no_more_input && !parser->exception_state && !parser->file_error) {
        parser->done = true;
        parser->row_builder->drop_last_byte = parser->line_ending_added;
        status = parser->strict.error ? zsv_status_ok : zsv_finish(parser->zsv);
    }
    parser->parsing = false;

    if (parser->exception_state) {
        int state = parser->exception_state;
        zsv_parser_release(parser);
        rb_jump_tag(state);
    }
    if (parser->file_error) {
        int error = parser->file_error;
        zsv_parser_release(parser);
        rb_syserr_fail(error, "reading CSV file");
    }

    if (!NIL_P(parser->pending_error)) {
        parser->done = true;
    } else if (parser->done && parser->strict.error) {
        zsv_parser_fail_strict(parser, parser->strict.error);
    } else if (status != zsv_status_ok) {
        parser->done = true;
        parser->pending_error = rb_exc_new_str(
            eMalformedCSVError, rb_sprintf("CSV parsing error: %s", zsv_parse_status_desc(status)));
    }
}

static void zsv_parser_raise_pending_error(zsv_ruby_parser_t *parser)
{
    if (!NIL_P(parser->pending_error)) {
        VALUE error = parser->pending_error;
        parser->pending_error = Qnil;
        zsv_parser_release(parser);
        rb_exc_raise(error);
    }
}

VALUE zsv_parser_shift(zsv_ruby_parser_t *parser)
{
    zsv_parser_ensure_not_parsing(parser);

    /* A chunk can end without completing a row (long rows, skipped or header
     * rows, no trailing newline), so keep going until a row or the end */
    while (!parser->closed && RARRAY_LEN(parser->row_buffer) == 0 && !parser->done) {
        zsv_parser_parse_chunk(parser);
        rb_thread_check_ints(); /* outside zsv: safe to raise Interrupt here */
    }

    if (parser->closed) {
        return Qnil;
    }
    if (RARRAY_LEN(parser->row_buffer) > 0) {
        return rb_ary_shift(parser->row_buffer);
    }
    zsv_parser_raise_pending_error(parser);
    return Qnil;
}

VALUE zsv_parser_read_all(zsv_ruby_parser_t *parser)
{
    zsv_parser_ensure_not_parsing(parser);

    while (!parser->closed && !parser->done) {
        zsv_parser_parse_chunk(parser);
        rb_thread_check_ints();
    }

    if (parser->closed) {
        return rb_ary_new();
    }
    zsv_parser_raise_pending_error(parser);

    VALUE rows = parser->row_buffer;
    parser->row_buffer = rb_ary_new();
    return rows;
}

static VALUE zsv_parser_rewind_body(VALUE arg)
{
    zsv_ruby_parser_t *parser = (zsv_ruby_parser_t *)arg;
    switch (parser->source_kind) {
        case ZSV_SOURCE_FILE:
            if (fseek(parser->file, 0, SEEK_SET) != 0) {
                rb_sys_fail("rewind");
            }
            break;
        case ZSV_SOURCE_STRING:
            parser->source_offset = 0;
            break;
        case ZSV_SOURCE_IO:
            rb_funcall(parser->source, id_rewind, 0);
            break;
    }

    zsv_parser_reset_state(parser);
    zsv_delete(parser->zsv);
    parser->zsv = NULL;
    zsv_parser_create_zsv(parser);
    return Qnil;
}

void zsv_parser_rewind(zsv_ruby_parser_t *parser)
{
    zsv_parser_ensure_not_parsing(parser);
    if (parser->closed) {
        rb_raise(rb_eIOError, "closed parser");
    }

    parser->parsing = true;
    int state = 0;
    rb_protect(zsv_parser_rewind_body, (VALUE)parser, &state);
    parser->parsing = false;
    if (state) {
        zsv_parser_release(parser);
        rb_jump_tag(state);
    }
}

VALUE zsv_parser_headers(zsv_ruby_parser_t *parser)
{
    return parser->headers;
}

bool zsv_parser_closed(zsv_ruby_parser_t *parser)
{
    return parser->closed;
}

void Init_zsv_parser(void)
{
    id_new = rb_intern("new");
    id_read = rb_intern("read");
    id_rewind = rb_intern("rewind");
}
