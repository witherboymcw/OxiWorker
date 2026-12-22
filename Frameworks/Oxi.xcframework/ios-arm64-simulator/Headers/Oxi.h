#pragma once
#include <stdint.h>
#include <stddef.h>
// Borrow input only for the synchronous call. Zero-initialize output fields.
// On return each slot owns either an output or UTF-8 error. Release once.
typedef struct {
    const uint8_t *input;
    size_t length;
    uint8_t *output;
    size_t size;
    char *error;
} OxiItem;
typedef struct {
    uint8_t level, strip, alpha, zopfli, verify;
    size_t raw_limit;
} OxiOptions;
int32_t oxi_batch(OxiItem *items, size_t count, OxiOptions options);
void oxi_release(OxiItem *item);
