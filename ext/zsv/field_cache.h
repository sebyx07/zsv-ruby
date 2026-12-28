/* Reuse of equal short fields within one parser
 *
 * CSV columns repeat themselves (a status, a currency, a country, an empty
 * field), and a field String is frozen, so equal fields can be one object. A
 * hit costs a few instructions; a new String costs an allocation now and
 * marking and sweeping later.
 *
 * The cache is direct-mapped and holds the bytes of each field inline, so a
 * lookup never touches the String itself. A column whose fields rarely repeat
 * (an id, a timestamp) stops being looked up and is probed again later. */
#ifndef ZSV_RUBY_FIELD_CACHE_H
#define ZSV_RUBY_FIELD_CACHE_H

#include "common.h"
#include <stdint.h>

/* Longest field that is cached: what two overlapping 8-byte loads cover */
#define ZSV_FIELD_CACHE_MAX_LENGTH 16
#define ZSV_FIELD_CACHE_BITS 9
#define ZSV_FIELD_CACHE_SIZE (1 << ZSV_FIELD_CACHE_BITS)
/* Columns share a counter when there are more than this */
#define ZSV_FIELD_CACHE_COLUMNS 128

typedef struct {
    uint64_t low; /* the field's bytes; with the length they identify it */
    uint64_t high;
    VALUE string; /* frozen String, 0 when the entry is empty */
    size_t length;
} zsv_field_cache_entry_t;

typedef struct {
    uint8_t lookups; /* lookups in the current sample */
    uint8_t hits;
    uint16_t skip; /* fields still to build without a lookup */
} zsv_field_cache_column_t;

typedef struct {
    zsv_field_cache_entry_t entries[ZSV_FIELD_CACHE_SIZE];
    zsv_field_cache_column_t columns[ZSV_FIELD_CACHE_COLUMNS];
} zsv_field_cache_t;

/* An empty cache; free it with xfree() */
zsv_field_cache_t *zsv_field_cache_new(void);

/* GC support */
void zsv_field_cache_mark(const zsv_field_cache_t *cache);
void zsv_field_cache_compact(zsv_field_cache_t *cache);

/* The frozen String for a field of at most ZSV_FIELD_CACHE_MAX_LENGTH bytes */
VALUE zsv_field_cache_fetch(zsv_field_cache_t *cache, size_t column, const char *data,
                            size_t length, rb_encoding *encoding);

/* A new frozen String for a field */
static inline VALUE zsv_field_new(const char *data, size_t length, rb_encoding *encoding)
{
    /* Not rb_str_freeze(): it first trims spare capacity, which a String
     * created at its final length does not have */
    VALUE string = rb_enc_str_new(data, (long)length, encoding);
    RB_OBJ_FREEZE(string);
    return string;
}

#endif /* ZSV_RUBY_FIELD_CACHE_H */
