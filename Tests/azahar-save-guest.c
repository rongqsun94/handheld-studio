// SPDX-License-Identifier: CC0-1.0
#include <3ds.h>
#include <stdio.h>
#include <string.h>

enum { notFormatted = 340, directoryExists = 185 };
typedef struct {
    char signature[8];
    u32 counter;
    u32 check;
} Record;

static Result open_archive(FS_Archive *archive) {
    const FS_Path root = fsMakePath(PATH_EMPTY, "");
    Result result = FSUSER_OpenArchive(archive, ARCHIVE_SAVEDATA, root);
    if (R_FAILED(result) && R_MODULE(result) == RM_FS && R_DESCRIPTION(result) == notFormatted) {
        result = FSUSER_FormatSaveData(ARCHIVE_SAVEDATA, root, 64, 4, 4, 5, 5, false);
        if (R_SUCCEEDED(result)) result = FSUSER_OpenArchive(archive, ARCHIVE_SAVEDATA, root);
    }
    return result;
}

static bool read_record(FS_Archive archive, u32 *counter) {
    Handle file;
    const Result opened = FSUSER_OpenFile(&file, archive, fsMakePath(PATH_ASCII, "/profile/Counter.bin"),
                                           FS_OPEN_READ, 0);
    if (R_FAILED(opened)) return R_MODULE(opened) == RM_FS && R_SUMMARY(opened) == RS_NOTFOUND;

    Record record = {0};
    u32 length = 0;
    const Result result = FSFILE_Read(file, &length, 0, &record, sizeof(record));
    FSFILE_Close(file);
    if (R_FAILED(result) || length != sizeof(record) || memcmp(record.signature, "HH3DSAV1", 8) != 0 ||
        record.check != (record.counter ^ 0xa55a10f0U)) return false;
    *counter = record.counter;
    return true;
}

static bool commit_record(FS_Archive archive, u32 counter) {
    const Result created = FSUSER_CreateDirectory(archive, fsMakePath(PATH_ASCII, "/profile"), 0);
    if (R_FAILED(created) && (R_MODULE(created) != RM_FS || R_DESCRIPTION(created) != directoryExists)) {
        return false;
    }
    Handle file;
    if (R_FAILED(FSUSER_OpenFile(&file, archive, fsMakePath(PATH_ASCII, "/profile/Counter.bin"),
                                  FS_OPEN_WRITE | FS_OPEN_CREATE, 0))) return false;
    Record record = {.counter = counter, .check = counter ^ 0xa55a10f0U};
    memcpy(record.signature, "HH3DSAV1", sizeof(record.signature));
    u32 written = 0;
    const Result result = FSFILE_Write(file, &written, 0, &record, sizeof(record), FS_WRITE_FLUSH);
    FSFILE_Close(file);
    return R_SUCCEEDED(result) && written == sizeof(record) &&
           R_SUCCEEDED(FSUSER_ControlArchive(archive, ARCHIVE_ACTION_COMMIT_SAVE_DATA, NULL, 0, NULL, 0));
}

static void draw(u32 counter, const char *status, bool valid) {
    printf("\x1b[2J\x1b[H3DS save archive check\n\nCounter: %lu\n%s\n\nA: increment and commit\nSTART: quit\n",
           (unsigned long)counter, status);
    u16 width, height;
    u8 *pixel = gfxGetFramebuffer(GFX_BOTTOM, GFX_LEFT, &width, &height);
    for (size_t index = 0; index < (size_t)width * height; ++index) {
        *pixel++ = valid ? 160 : 16;
        *pixel++ = valid ? (u8)counter : 16;
        *pixel++ = valid ? 32 : 240;
    }
    gfxFlushBuffers();
}

#ifdef HANDHELD_TEST_OPEN_ROMFS
static bool position_asset(FILE *asset, u32 counter) {
    const long offset = 32 + 300000 * counter;
    return fseek(asset, offset, SEEK_SET) == 0 && fgetc(asset) == (int)(0x38 + counter);
}
#endif

int main(void) {
    gfxInitDefault();
    consoleInit(GFX_TOP, NULL);
    gfxSetDoubleBuffering(GFX_BOTTOM, false);
    FS_Archive archive;
    const Result opened = open_archive(&archive);
    u32 counter = 0;
    bool valid = R_SUCCEEDED(opened) && read_record(archive, &counter);
#ifdef HANDHELD_TEST_OPEN_ROMFS
    const Result mounted = romfsInit();
    FILE *asset = R_SUCCEEDED(mounted) ? fopen("romfs:/payload.bin", "rb") : NULL;
    if (asset) setvbuf(asset, NULL, _IONBF, 0);
    valid = valid && asset && position_asset(asset, counter);
#endif
    draw(counter, valid ? "Opened the saved counter" : "Could not read the save archive", valid);
    while (aptMainLoop()) {
        hidScanInput();
        const u32 keys = hidKeysDown();
        if (keys & KEY_START) break;
        if (valid && (keys & KEY_A)) {
            bool asset_ok = true;
#ifdef HANDHELD_TEST_OPEN_ROMFS
            // Check the saved cursor before seeking into the next compressed frame.
            asset_ok = fgetc(asset) == (int)(0x50 + counter) && position_asset(asset, counter + 1);
#endif
            if (asset_ok && commit_record(archive, counter + 1)) {
                draw(++counter, "Committed to the 3DS archive", true);
            } else {
                valid = false;
                draw(counter, "Could not commit the counter", false);
            }
        }
        gspWaitForVBlank();
    }
    if (R_SUCCEEDED(opened)) FSUSER_CloseArchive(archive);
#ifdef HANDHELD_TEST_OPEN_ROMFS
    if (asset) fclose(asset);
    if (R_SUCCEEDED(mounted)) romfsExit();
#endif
    gfxExit();
    return 0;
}
