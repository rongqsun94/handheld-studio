#ifndef HANDHELD_STUDIO_ROM_ARCHIVE_BRIDGE_H
#define HANDHELD_STUDIO_ROM_ARCHIVE_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct HSZipReader HSZipReader;

typedef struct {
    const char *name;
    int64_t size;
    bool is_regular;
    bool is_encrypted;
} HSZipEntry;

/* The caller keeps its regular-file descriptor. Reading uses the same file offset. */
HSZipReader *hs_zip_open(int descriptor, char *error, size_t capacity);

/* 1 for an entry, 0 at archive EOF, -1 on failure. The UTF-8 name lasts until the
 * next call or close, and is NULL if unavailable. An unknown size is -1. */
int hs_zip_next(HSZipReader *reader, HSZipEntry *entry);

/* Read to 0 to validate the entry's CRC. A negative result means failure. */
int64_t hs_zip_read(HSZipReader *reader, void *buffer, size_t capacity);

/* Skip the current member. Returns 0 on success or -1 on failure. */
int hs_zip_skip(HSZipReader *reader);

/* A borrowed message from the first failure on this reader. */
const char *hs_zip_error(const HSZipReader *reader);

void hs_zip_close(HSZipReader *reader);

#endif
