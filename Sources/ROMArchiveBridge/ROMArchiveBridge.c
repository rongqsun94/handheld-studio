#include "ROMArchiveBridge.h"

#include <CoreFoundation/CFString.h>
#include <CoreFoundation/CFStringEncodingExt.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/* macOS ships libarchive and a linker stub, but omits its headers from the SDK.
 * These declarations match archive.h and archive_entry.h in Apple's public
 * libarchive sources: https://github.com/apple-oss-distributions/libarchive */
struct archive;
struct archive_entry;

extern struct archive *archive_read_new(void);
extern int archive_read_support_format_zip_seekable(struct archive *);
extern int archive_read_set_format_option(struct archive *, const char *, const char *, const char *);
extern int archive_read_open_fd(struct archive *, int, size_t);
extern int archive_read_next_header(struct archive *, struct archive_entry **);
extern ssize_t archive_read_data(struct archive *, void *, size_t);
extern int archive_read_data_skip(struct archive *);
extern int archive_read_free(struct archive *);
extern const char *archive_error_string(struct archive *);

extern const char *archive_entry_pathname(struct archive_entry *);
extern const char *archive_entry_pathname_utf8(struct archive_entry *);
extern mode_t archive_entry_filetype(struct archive_entry *);
extern const char *archive_entry_hardlink(struct archive_entry *);
extern const char *archive_entry_symlink(struct archive_entry *);
extern int archive_entry_is_encrypted(struct archive_entry *);
extern int archive_entry_size_is_set(struct archive_entry *);
extern int64_t archive_entry_size(struct archive_entry *);

enum { ARCHIVE_OK = 0, ARCHIVE_EOF = 1 };

struct HSZipReader {
    struct archive *archive;
    int descriptor;
    bool failed;
    bool member_open;
    bool member_readable;
    char *legacy_name;
    char error[512];
};

static void write_error(char *output, size_t capacity, const char *message) {
    if (output != NULL && capacity > 0) {
        snprintf(output, capacity, "%s", message);
    }
}

static void zip_failure(HSZipReader *reader, const char *fallback) {
    const char *message = reader->archive != NULL ? archive_error_string(reader->archive) : NULL;
    write_error(reader->error, sizeof(reader->error), message != NULL ? message : fallback);
    reader->failed = true;
}

static bool empty_zip(int descriptor, off_t length) {
    // A blank ZIP has only the end-of-central-directory record and its comment.
    // libarchive's seekable reader expects at least one central-directory entry.
    static const uint8_t empty_record[20] = { 'P', 'K', 5, 6 };
    uint8_t record[22];
    if (length < (off_t)sizeof(record) || length > (off_t)(sizeof(record) + UINT16_MAX) ||
        pread(descriptor, record, sizeof(record), 0) != (ssize_t)sizeof(record)) return false;
    unsigned comment_length = record[20] | ((unsigned)record[21] << 8);
    return memcmp(record, empty_record, sizeof(empty_record)) == 0 &&
        length == (off_t)(sizeof(record) + comment_length);
}

static char *decode_cp437_name(const char *bytes) {
    if (bytes == NULL) return NULL;
    CFStringRef name = CFStringCreateWithCString(kCFAllocatorDefault, bytes, kCFStringEncodingDOSLatinUS);
    if (name == NULL) return NULL;
    CFIndex capacity = CFStringGetMaximumSizeForEncoding(CFStringGetLength(name), kCFStringEncodingUTF8) + 1;
    char *result = capacity > 0 ? malloc((size_t)capacity) : NULL;
    if (result != NULL && !CFStringGetCString(name, result, capacity, kCFStringEncodingUTF8)) {
        free(result);
        result = NULL;
    }
    CFRelease(name);
    return result;
}

HSZipReader *hs_zip_open(int descriptor, char *error, size_t capacity) {
    struct stat status;
    if (fstat(descriptor, &status) != 0) {
        write_error(error, capacity, strerror(errno));
        return NULL;
    }
    if (!S_ISREG(status.st_mode)) {
        write_error(error, capacity, "ZIP input must be a regular file.");
        return NULL;
    }
    int owned_descriptor = fcntl(descriptor, F_DUPFD_CLOEXEC, 0);
    if (owned_descriptor < 0) {
        write_error(error, capacity, strerror(errno));
        return NULL;
    }
    HSZipReader *reader = calloc(1, sizeof(*reader));
    if (reader == NULL) {
        close(owned_descriptor);
        write_error(error, capacity, "Cannot allocate a ZIP reader.");
        return NULL;
    }
    reader->descriptor = owned_descriptor;
    if (empty_zip(owned_descriptor, status.st_size)) return reader;
    reader->archive = archive_read_new();
    if (reader->archive == NULL) {
        write_error(error, capacity, "Cannot allocate a libarchive reader.");
        hs_zip_close(reader);
        return NULL;
    }
    // The seekable ZIP reader uses the central directory, including ZIP64 and
    // Unix file types. Resource-fork entries must not be opened automatically.
    if (archive_read_support_format_zip_seekable(reader->archive) != ARCHIVE_OK ||
        archive_read_set_format_option(reader->archive, "zip", "mac-ext", NULL) != ARCHIVE_OK ||
        archive_read_open_fd(reader->archive, owned_descriptor, 64 * 1024) != ARCHIVE_OK) {
        zip_failure(reader, "Cannot open the ZIP directory.");
        write_error(error, capacity, reader->error);
        hs_zip_close(reader);
        return NULL;
    }
    return reader;
}

int hs_zip_next(HSZipReader *reader, HSZipEntry *entry) {
    if (reader->failed) return -1;
    free(reader->legacy_name);
    reader->legacy_name = NULL;
    struct archive_entry *member = NULL;
    *entry = (HSZipEntry){ .size = -1 };
    reader->member_open = false;
    reader->member_readable = false;
    if (reader->archive == NULL) return 0;
    int result = archive_read_next_header(reader->archive, &member);
    if (result == ARCHIVE_EOF) return 0;
    if (result != ARCHIVE_OK || member == NULL) {
        zip_failure(reader, "Cannot read a ZIP entry header.");
        return -1;
    }

    entry->name = archive_entry_pathname_utf8(member);
    if (entry->name == NULL) {
        // Info-ZIP on macOS writes UTF-8 without always setting the ZIP UTF-8
        // flag. Decode legacy CP437 only when the native UTF-8 conversion fails.
        reader->legacy_name = decode_cp437_name(archive_entry_pathname(member));
        entry->name = reader->legacy_name;
    }
    entry->size = archive_entry_size_is_set(member) ? archive_entry_size(member) : -1;
    entry->is_regular = S_ISREG(archive_entry_filetype(member)) &&
        archive_entry_hardlink(member) == NULL && archive_entry_symlink(member) == NULL;
    entry->is_encrypted = archive_entry_is_encrypted(member) != 0;
    reader->member_open = true;
    reader->member_readable = entry->is_regular && !entry->is_encrypted;
    return 1;
}

int64_t hs_zip_read(HSZipReader *reader, void *buffer, size_t capacity) {
    if (reader->failed) return -1;
    if (!reader->member_readable || buffer == NULL || capacity == 0) {
        zip_failure(reader, "ZIP entry does not support reading.");
        return -1;
    }
    if (!reader->member_open) return 0;

    ssize_t result = archive_read_data(reader->archive, buffer, capacity);
    if (result < 0) {
        zip_failure(reader, "Cannot decompress or verify the ZIP entry.");
        return -1;
    }
    if (result == 0) reader->member_open = false;
    return result;
}

int hs_zip_skip(HSZipReader *reader) {
    if (reader->failed) return -1;
    if (!reader->member_open) return 0;
    if (archive_read_data_skip(reader->archive) != ARCHIVE_OK) {
        zip_failure(reader, "Cannot skip a ZIP entry.");
        return -1;
    }
    reader->member_open = false;
    reader->member_readable = false;
    return 0;
}

const char *hs_zip_error(const HSZipReader *reader) {
    return reader->error;
}

void hs_zip_close(HSZipReader *reader) {
    if (reader == NULL) return;
    if (reader->archive != NULL) archive_read_free(reader->archive);
    close(reader->descriptor);
    free(reader->legacy_name);
    free(reader);
}
