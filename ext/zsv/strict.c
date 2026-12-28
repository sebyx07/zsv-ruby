/* Streaming well-formedness check: see strict.h. Runs inside zsv's read
 * callback, so nothing here may raise or allocate a Ruby object. */
#include "strict.h"
#include <string.h>

void zsv_strict_reset(zsv_strict_t *strict, rb_encoding *encoding, char delimiter,
                      size_t max_length)
{
    memset(strict, 0, sizeof(*strict));
    strict->encoding = encoding;
    strict->delimiter = delimiter;
    strict->max_length = max_length;
    strict->last = '\n';
}

/* Complete the character the last chunk cut in two. Returns how many bytes of
 * this chunk belong to it. */
static size_t zsv_strict_complete_character(zsv_strict_t *strict, const char *data, size_t length)
{
    size_t used = 0;
    while (strict->partial_length > 0 && used < length) {
        strict->partial[strict->partial_length++] = data[used++];

        int result = rb_enc_precise_mbclen(
            strict->partial, strict->partial + strict->partial_length, strict->encoding);
        if (MBCLEN_CHARFOUND_P(result)) {
            strict->partial_length = 0;
        } else if (MBCLEN_INVALID_P(result) || strict->partial_length == sizeof(strict->partial)) {
            strict->error = ZSV_STRICT_INVALID_ENCODING;
            strict->invalid_length = strict->partial_length - 1;
            return used - 1;
        }
    }
    return used;
}

/* Returns the offset of the first invalid byte and sets the error, or length */
static size_t zsv_strict_check_encoding(zsv_strict_t *strict, const char *data, size_t length)
{
    size_t start = zsv_strict_complete_character(strict, data, length);
    if (strict->error || start == length) {
        return start;
    }

    int coderange = ENC_CODERANGE_UNKNOWN;
    long scanned = rb_str_coderange_scan_restartable(data + start, data + length, strict->encoding,
                                                     &coderange);
    size_t end = start + (size_t)scanned;
    if (coderange == ENC_CODERANGE_BROKEN || length - end >= sizeof(strict->partial)) {
        strict->error = ZSV_STRICT_INVALID_ENCODING;
        return end;
    }
    if (coderange == ENC_CODERANGE_UNKNOWN) { /* the chunk ends inside a character */
        strict->partial_length = length - end;
        memcpy(strict->partial, data + end, strict->partial_length);
    }
    return length;
}

static bool zsv_strict_ends_field(const zsv_strict_t *strict, char byte)
{
    return byte == strict->delimiter || byte == '\n' || byte == '\r';
}

/* Returns the offset of the first quoting error and sets the error, or length.
 * Only quotes matter: everything between two of them is skipped by memchr. */
static size_t zsv_strict_check_quoting(zsv_strict_t *strict, const char *data, size_t length)
{
    size_t position = 0;

    if (strict->state == ZSV_STRICT_QUOTE_PENDING && length > 0) {
        if (data[0] == '"') { /* an escaped quote, split between two chunks */
            strict->state = ZSV_STRICT_QUOTED;
            position = 1;
        } else if (zsv_strict_ends_field(strict, data[0])) {
            strict->state = ZSV_STRICT_UNQUOTED;
        } else {
            strict->error = ZSV_STRICT_TEXT_AFTER_QUOTE;
            return 0;
        }
    }

    while (position < length) {
        const char *quote = memchr(data + position, '"', length - position);
        if (!quote) {
            break;
        }
        position = (size_t)(quote - data);

        if (strict->state == ZSV_STRICT_UNQUOTED) {
            if (!zsv_strict_ends_field(strict, position > 0 ? data[position - 1] : strict->last)) {
                strict->error = ZSV_STRICT_ILLEGAL_QUOTING;
                return position;
            }
            strict->state = ZSV_STRICT_QUOTED;
            position++;
        } else if (position + 1 == length) {
            strict->state = ZSV_STRICT_QUOTE_PENDING;
            break;
        } else if (data[position + 1] == '"') {
            position += 2;
        } else if (zsv_strict_ends_field(strict, data[position + 1])) {
            strict->state = ZSV_STRICT_UNQUOTED;
            position++;
        } else {
            strict->error = ZSV_STRICT_TEXT_AFTER_QUOTE;
            return position + 1;
        }
    }

    if (length > 0) {
        strict->last = data[length - 1];
    }
    return length;
}

static bool zsv_strict_has_line_ending(const char *data, size_t length)
{
    return memchr(data, '\n', length) || memchr(data, '\r', length);
}

/* CSV checks the encoding of a line before its quoting: an invalid byte
 * anywhere on the line of a quoting error is the error it reports. Read on from
 * the quoting error to the end of its line, or for max_length bytes: a line
 * that never ends must not keep the error from being raised. */
static void zsv_strict_finish_line(zsv_strict_t *strict, const char *data, size_t length)
{
    zsv_strict_error_t quoting_error = strict->error;
    size_t window = length < strict->lookahead ? length : strict->lookahead;

    strict->error = ZSV_STRICT_OK;
    size_t valid = zsv_strict_check_encoding(strict, data, window);
    strict->invalid_length = 0; /* zsv got nothing after the quoting error */
    strict->lookahead -= window;

    bool line_ended = zsv_strict_has_line_ending(data, valid);
    strict->line_open = !line_ended && !strict->error && strict->lookahead > 0;
    if (line_ended || !strict->error) {
        strict->error = quoting_error;
    }
}

size_t zsv_strict_check(zsv_strict_t *strict, const char *data, size_t length)
{
    if (strict->line_open) {
        zsv_strict_finish_line(strict, data, length);
    }
    if (strict->error) {
        return 0;
    }

    size_t valid = zsv_strict_check_encoding(strict, data, length);
    zsv_strict_error_t encoding_error = strict->error;
    strict->error = ZSV_STRICT_OK;

    size_t accepted = zsv_strict_check_quoting(strict, data, valid);
    if (strict->error) {
        strict->partial_length = 0;
        strict->lookahead = strict->max_length;
        zsv_strict_finish_line(strict, data + accepted, length - accepted);
    } else {
        strict->error = encoding_error;
    }
    return accepted;
}

size_t zsv_strict_lookahead(const zsv_strict_t *strict)
{
    return strict->line_open ? strict->lookahead : 0;
}

zsv_strict_error_t zsv_strict_finish(zsv_strict_t *strict)
{
    bool cut_character = strict->partial_length > 0;
    if (!strict->error && cut_character) {
        strict->error = ZSV_STRICT_INVALID_ENCODING;
        strict->invalid_length = strict->partial_length;
    } else if (strict->line_open && cut_character) {
        strict->error = ZSV_STRICT_INVALID_ENCODING;
    } else if (!strict->error && strict->state == ZSV_STRICT_QUOTED) {
        strict->error = ZSV_STRICT_UNCLOSED_QUOTE;
    }
    strict->line_open = false;
    return strict->error;
}
