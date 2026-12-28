/* Streaming well-formedness check behind liberal_parsing: false
 *
 * zsv never rejects input, so the bytes are checked on their way into zsv, one
 * chunk at a time and in one pass. The check finds the first place where CSV
 * would raise and cuts the input there: zsv then completes every record before
 * the malformed one, and the parser raises once those rows are consumed. */
#ifndef ZSV_RUBY_STRICT_H
#define ZSV_RUBY_STRICT_H

#include "common.h"

/* Longest multibyte character of any Ruby encoding, with room to spare */
#define ZSV_STRICT_MAX_CHARACTER 16

typedef enum {
    ZSV_STRICT_OK = 0,
    ZSV_STRICT_ILLEGAL_QUOTING,  /* a quote inside an unquoted field */
    ZSV_STRICT_TEXT_AFTER_QUOTE, /* text between a closing quote and the separator */
    ZSV_STRICT_UNCLOSED_QUOTE,   /* the input ends inside a quoted field */
    ZSV_STRICT_INVALID_ENCODING, /* bytes that are no character of the encoding */
} zsv_strict_error_t;

typedef enum {
    ZSV_STRICT_UNQUOTED = 0,
    ZSV_STRICT_QUOTED,
    ZSV_STRICT_QUOTE_PENDING, /* the chunk ended on a quote inside a quoted field */
} zsv_strict_state_t;

/* Holds no Ruby object and no allocation: nothing to mark, nothing to free */
typedef struct {
    rb_encoding *encoding;
    char delimiter;
    size_t max_length;        /* longest record: how far to read on after a quoting error */
    char last;                /* last byte checked; a line ending at the start of the input */
    bool line_open;           /* a quoting error was found, the rest of its line is not checked */
    size_t lookahead;         /* bytes of that line still to check */
    zsv_strict_state_t state; /* quoting state at the end of the last chunk */
    zsv_strict_error_t error; /* first error; nothing after it reaches zsv */
    size_t partial_length;    /* bytes of a character that the last chunk cut in two */
    size_t invalid_length;    /* bytes zsv got of a character that turned out to be invalid */
    char partial[ZSV_STRICT_MAX_CHARACTER];
} zsv_strict_t;

/* Start over at the beginning of an input */
void zsv_strict_reset(zsv_strict_t *strict, rb_encoding *encoding, char delimiter,
                      size_t max_length);

/* Check the next chunk. Returns how many of its bytes zsv may see: all of them,
 * or those before the first error. */
size_t zsv_strict_check(zsv_strict_t *strict, const char *data, size_t length);

/* How many bytes have to be read on, although zsv may see none of them, to tell
 * which error the malformed line has. Never read more: the source can be a pipe
 * that has no more to give. */
size_t zsv_strict_lookahead(const zsv_strict_t *strict);

/* The end of the input was reached. Returns the error, if there is one. */
zsv_strict_error_t zsv_strict_finish(zsv_strict_t *strict);

#endif /* ZSV_RUBY_STRICT_H */
