/* Main entry point for zsv Ruby extension */
#include "common.h"
#include "options.h"
#include "options_internal.h"
#include "parser.h"
#include "row.h"

/* Module and class definitions */
VALUE mZSV = Qnil;
VALUE cParser = Qnil;
VALUE eZSVError = Qnil;
VALUE eMalformedCSVError = Qnil;
VALUE eInvalidEncodingError = Qnil;

static void zsv_parser_gc_mark(void *ptr)
{
    zsv_parser_mark((zsv_ruby_parser_t *)ptr);
}

static void zsv_parser_gc_compact(void *ptr)
{
    zsv_parser_compact((zsv_ruby_parser_t *)ptr);
}

static void zsv_parser_gc_free(void *ptr)
{
    zsv_parser_free((zsv_ruby_parser_t *)ptr);
}

static size_t zsv_parser_gc_memsize(const void *ptr)
{
    return zsv_parser_memsize((const zsv_ruby_parser_t *)ptr);
}

/* Not write-barrier protected: the parser stores VALUEs (row cells, headers)
 * in C memory without RB_OBJ_WRITE, so it is always rescanned by the GC. */
static const rb_data_type_t zsv_parser_type = {
    .wrap_struct_name = "ZSV::Parser",
    .function =
        {
            .dmark = zsv_parser_gc_mark,
            .dfree = zsv_parser_gc_free,
            .dsize = zsv_parser_gc_memsize,
            .dcompact = zsv_parser_gc_compact,
        },
    .flags = RUBY_TYPED_FREE_IMMEDIATELY,
};

/* Unwrap parser from Ruby object */
static zsv_ruby_parser_t *get_parser(VALUE self)
{
    zsv_ruby_parser_t *parser;
    TypedData_Get_Struct(self, zsv_ruby_parser_t, &zsv_parser_type, parser);
    return parser;
}

typedef void (*zsv_parser_init_t)(zsv_ruby_parser_t *parser, VALUE source, VALUE opts_hash);

/* Create a parser over a source. The class has no allocator, so this is the
 * only way to get one and no method ever sees a parser without a source. The
 * struct is owned by the object from the start: if init raises, it is freed
 * with the object. */
static VALUE zsv_parser_create(VALUE klass, zsv_parser_init_t init, int argc, VALUE *argv)
{
    VALUE source, opts;
    rb_scan_args(argc, argv, "11", &source, &opts);

    zsv_ruby_parser_t *parser;
    VALUE obj = TypedData_Make_Struct(klass, zsv_ruby_parser_t, &zsv_parser_type, parser);
    zsv_parser_init_struct(parser);
    init(parser, source, opts);
    return obj;
}

/*
 * call-seq:
 *   ZSV::Parser.from_string(csv, **options) -> parser
 *
 * Creates a parser over CSV data held in a String (never a file path).
 */
static VALUE rb_zsv_parser_s_from_string(int argc, VALUE *argv, VALUE klass)
{
    return zsv_parser_create(klass, zsv_parser_init_string, argc, argv);
}

/*
 * call-seq:
 *   ZSV::Parser.from_path(path, **options) -> parser
 *
 * Creates a parser over the file at +path+ (a String or Pathname).
 */
static VALUE rb_zsv_parser_s_from_path(int argc, VALUE *argv, VALUE klass)
{
    return zsv_parser_create(klass, zsv_parser_init_path, argc, argv);
}

/*
 * call-seq:
 *   ZSV::Parser.from_io(io, **options) -> parser
 *
 * Creates a parser over an IO-like object (anything responding to #read), read
 * from its current position as the rows are consumed.
 */
static VALUE rb_zsv_parser_s_from_io(int argc, VALUE *argv, VALUE klass)
{
    return zsv_parser_create(klass, zsv_parser_init_io, argc, argv);
}

/*
 * call-seq:
 *   parser.shift -> array or hash or nil
 *
 * Reads and returns the next row. Returns nil at EOF.
 */
static VALUE rb_zsv_parser_shift(VALUE self)
{
    return zsv_parser_shift(get_parser(self));
}

/*
 * call-seq:
 *   parser.each {|row| block } -> parser
 *   parser.each -> enumerator
 *
 * Iterates over the remaining rows. Aliased as #each_row.
 */
static VALUE rb_zsv_parser_each(VALUE self)
{
    RETURN_ENUMERATOR(self, 0, 0);

    zsv_ruby_parser_t *parser = get_parser(self);
    VALUE row;
    while (!NIL_P(row = zsv_parser_shift(parser))) {
        rb_yield(row);
    }
    return self;
}

/*
 * call-seq:
 *   parser.rewind -> nil
 *
 * Rewinds the parser to the beginning.
 */
static VALUE rb_zsv_parser_rewind(VALUE self)
{
    zsv_parser_rewind(get_parser(self));
    return Qnil;
}

/*
 * call-seq:
 *   parser.close -> nil
 *
 * Closes the parser and releases resources.
 */
static VALUE rb_zsv_parser_close(VALUE self)
{
    zsv_parser_close(get_parser(self));
    return Qnil;
}

/*
 * call-seq:
 *   parser.headers -> array or nil
 *
 * Returns the headers if header mode is enabled.
 */
static VALUE rb_zsv_parser_headers_get(VALUE self)
{
    return zsv_parser_headers(get_parser(self));
}

/*
 * call-seq:
 *   parser.closed? -> bool
 *
 * Returns true if the parser is closed.
 */
static VALUE rb_zsv_parser_closed_p(VALUE self)
{
    return zsv_parser_closed(get_parser(self)) ? Qtrue : Qfalse;
}

/*
 * call-seq:
 *   parser.read -> array
 *
 * Reads all remaining rows. Aliased as #to_a.
 */
static VALUE rb_zsv_parser_read(VALUE self)
{
    return zsv_parser_read_all(get_parser(self));
}

/* rb_ensure callback: close the parser even if parsing or the block raised */
static VALUE zsv_close_parser_object(VALUE parser_obj)
{
    zsv_parser_close(get_parser(parser_obj));
    return Qnil;
}

/*
 * call-seq:
 *   ZSV.foreach(path, **options) {|row| block } -> nil
 *
 * Efficiently streams rows from a CSV file.
 */
static VALUE rb_zsv_foreach(int argc, VALUE *argv, VALUE klass)
{
    (void)klass;
    VALUE parser = zsv_parser_create(cParser, zsv_parser_init_path, argc, argv);
    rb_ensure(rb_zsv_parser_each, parser, zsv_close_parser_object, parser);
    return Qnil;
}

/*
 * call-seq:
 *   ZSV.parse(string, **options) -> array
 *
 * Parses a CSV string and returns all rows as an array.
 */
static VALUE rb_zsv_parse(int argc, VALUE *argv, VALUE klass)
{
    (void)klass;
    VALUE parser = zsv_parser_create(cParser, zsv_parser_init_string, argc, argv);
    return rb_ensure(rb_zsv_parser_read, parser, zsv_close_parser_object, parser);
}

/*
 * call-seq:
 *   ZSV.read(path, **options) -> array
 *
 * Reads entire CSV file into an array of rows.
 */
static VALUE rb_zsv_read(int argc, VALUE *argv, VALUE klass)
{
    (void)klass;
    VALUE parser = zsv_parser_create(cParser, zsv_parser_init_path, argc, argv);
    return rb_ensure(rb_zsv_parser_read, parser, zsv_close_parser_object, parser);
}

/*
 * call-seq:
 *   ZSV.open(path, **options) -> parser
 *   ZSV.open(path, **options) {|parser| block } -> result
 *
 * Opens a CSV file for reading. If a block is given, the parser is
 * automatically closed after the block completes.
 */
static VALUE rb_zsv_open(int argc, VALUE *argv, VALUE klass)
{
    (void)klass;
    VALUE parser = zsv_parser_create(cParser, zsv_parser_init_path, argc, argv);
    if (rb_block_given_p()) {
        return rb_ensure(rb_yield, parser, zsv_close_parser_object, parser);
    }
    return parser;
}

/* Initialize the extension */
void Init_zsv(void)
{
    /* No mutable global state: parsers are per-object and never shareable */
#ifdef HAVE_RB_EXT_RACTOR_SAFE
    rb_ext_ractor_safe(true);
#endif

    /* Define module */
    mZSV = rb_define_module("ZSV");

    /* Define Parser class */
    cParser = rb_define_class_under(mZSV, "Parser", rb_cObject);
    rb_include_module(cParser, rb_mEnumerable);
    rb_undef_alloc_func(cParser); /* see zsv_parser_create */
    rb_define_singleton_method(cParser, "from_string", rb_zsv_parser_s_from_string, -1);
    rb_define_singleton_method(cParser, "from_path", rb_zsv_parser_s_from_path, -1);
    rb_define_singleton_method(cParser, "from_io", rb_zsv_parser_s_from_io, -1);
    rb_define_method(cParser, "shift", rb_zsv_parser_shift, 0);
    rb_define_method(cParser, "each", rb_zsv_parser_each, 0);
    rb_define_alias(cParser, "each_row", "each");
    rb_define_method(cParser, "read", rb_zsv_parser_read, 0);
    rb_define_alias(cParser, "to_a", "read");
    rb_define_method(cParser, "rewind", rb_zsv_parser_rewind, 0);
    rb_define_method(cParser, "close", rb_zsv_parser_close, 0);
    rb_define_method(cParser, "headers", rb_zsv_parser_headers_get, 0);
    rb_define_method(cParser, "closed?", rb_zsv_parser_closed_p, 0);

    /* Define module methods */
    rb_define_module_function(mZSV, "foreach", rb_zsv_foreach, -1);
    rb_define_module_function(mZSV, "parse", rb_zsv_parse, -1);
    rb_define_module_function(mZSV, "read", rb_zsv_read, -1);
    rb_define_module_function(mZSV, "open", rb_zsv_open, -1);

    /* Define exceptions */
    eZSVError = rb_define_class_under(mZSV, "Error", rb_eStandardError);
    eMalformedCSVError = rb_define_class_under(mZSV, "MalformedCSVError", eZSVError);
    eInvalidEncodingError = rb_define_class_under(mZSV, "InvalidEncodingError", eZSVError);

    /* Initialize submodules */
    Init_zsv_options();
    Init_zsv_parser();
}
