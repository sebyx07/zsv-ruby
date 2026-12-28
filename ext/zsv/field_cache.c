/* Reuse of equal short fields within one parser: see field_cache.h */
#include "field_cache.h"
#include <string.h>

/* A column is judged on SAMPLE lookups. With fewer than MIN_HITS hits its next
 * SKIP fields are built directly, then it is sampled again. */
#define SAMPLE 64
#define MIN_HITS 8
#define SKIP 2048

zsv_field_cache_t *zsv_field_cache_new(void)
{
    return ZALLOC(zsv_field_cache_t);
}

void zsv_field_cache_mark(const zsv_field_cache_t *cache)
{
    for (size_t i = 0; i < ZSV_FIELD_CACHE_SIZE; i++) {
        if (cache->entries[i].string) {
            rb_gc_mark_movable(cache->entries[i].string);
        }
    }
}

void zsv_field_cache_compact(zsv_field_cache_t *cache)
{
    for (size_t i = 0; i < ZSV_FIELD_CACHE_SIZE; i++) {
        if (cache->entries[i].string) {
            cache->entries[i].string = rb_gc_location(cache->entries[i].string);
        }
    }
}

static inline uint64_t load_8(const char *data)
{
    uint64_t value;
    memcpy(&value, data, sizeof(value));
    return value;
}

static inline uint64_t load_4(const char *data)
{
    uint32_t value;
    memcpy(&value, data, sizeof(value));
    return value;
}

static inline uint64_t load_1(const char *data)
{
    return (unsigned char)*data;
}

/* Read the whole field in at most two loads that may overlap, never past its
 * end. Together with the length, low and high determine every byte. */
static inline void zsv_field_load(const char *data, size_t length, uint64_t *low, uint64_t *high)
{
    *low = 0;
    *high = 0;
    if (length >= 8) {
        *low = load_8(data);
        *high = load_8(data + length - 8);
    } else if (length >= 4) {
        *low = load_4(data) | load_4(data + length - 4) << 32;
    } else if (length > 0) {
        *low = load_1(data) | load_1(data + length / 2) << 8 | load_1(data + length - 1) << 16;
    }
}

static inline size_t zsv_field_slot(uint64_t low, uint64_t high, size_t length)
{
    uint64_t hash =
        (low ^ (high * UINT64_C(0x9E3779B97F4A7C15)) ^ length) * UINT64_C(0xD6E8FEB86659FD93);
    return (size_t)(hash >> (64 - ZSV_FIELD_CACHE_BITS));
}

static inline void zsv_field_cache_sample(zsv_field_cache_column_t *column, bool hit)
{
    column->hits += hit;
    if (++column->lookups == SAMPLE) {
        column->skip = column->hits < MIN_HITS ? SKIP : 0;
        column->lookups = 0;
        column->hits = 0;
    }
}

VALUE zsv_field_cache_fetch(zsv_field_cache_t *cache, size_t column, const char *data,
                            size_t length, rb_encoding *encoding)
{
    zsv_field_cache_column_t *statistics = &cache->columns[column % ZSV_FIELD_CACHE_COLUMNS];
    if (statistics->skip > 0) {
        statistics->skip--;
        return zsv_field_new(data, length, encoding);
    }

    uint64_t low, high;
    zsv_field_load(data, length, &low, &high);
    zsv_field_cache_entry_t *entry = &cache->entries[zsv_field_slot(low, high, length)];
    bool hit = entry->string && entry->length == length && entry->low == low && entry->high == high;
    zsv_field_cache_sample(statistics, hit);
    if (hit) {
        return entry->string;
    }

    VALUE string = zsv_field_new(data, length, encoding);
    entry->low = low;
    entry->high = high;
    entry->length = length;
    entry->string = string;
    return string;
}
