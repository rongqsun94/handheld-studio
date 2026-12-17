#include <stdio.h>
#include <string.h>
#include <switch.h>

#ifndef HANDHELD_FIXTURE_VERSION
#define HANDHELD_FIXTURE_VERSION "1.0.0"
#endif

#define DLC_BASE 0x0100000012ab7000ULL

static bool read_add_on(u32 index, const char *expected)
{
    if (R_FAILED(romfsMountFromDataArchive(DLC_BASE + index, NcmStorageId_None, "addon"))) {
        return false;
    }
    char contents[64];
    FILE *file = fopen("addon:/fixture.txt", "r");
    bool matches = file != NULL && fgets(contents, sizeof(contents), file) != NULL &&
        strcmp(expected, contents) == 0 && fgetc(file) == EOF && !ferror(file);
    if (file != NULL) {
        fclose(file);
    }
    romfsUnmount("addon");
    return matches;
}

static void describe_add_ons(char *outcome, size_t capacity)
{
    Service service;
    Result result = smGetService(&service, "aoc:u");
    if (R_FAILED(result)) {
        snprintf(outcome, capacity, "DLC service error 0x%08x", result);
        return;
    }
    u32 count = 0;
    u64 process = 0;
    result = serviceDispatchInOut(&service, 2, process, count, .in_send_pid = true);
    u32 indexes[8] = {0};
    u32 returned = 0;
    if (R_SUCCEEDED(result) && count > 0 && count <= sizeof(indexes) / sizeof(indexes[0])) {
        struct {
            u32 offset;
            u32 count;
            u64 process;
        } input = {0, count, 0};
        result = serviceDispatchInOut(&service, 3, input, returned,
            .in_send_pid = true,
            .buffer_attrs = {SfBufferAttr_Out | SfBufferAttr_HipcMapAlias},
            .buffers = {{indexes, sizeof(indexes)}});
    }
    serviceClose(&service);
    if (R_FAILED(result) || count != returned) {
        snprintf(outcome, capacity, "DLC query error 0x%08x (%u/%u)", result, returned, count);
        return;
    }
    bool first = false;
    bool second = false;
    for (u32 i = 0; i < returned; i++) {
        first |= indexes[i] == 1;
        second |= indexes[i] == 2;
    }
    bool first_read = first && read_add_on(1, "Original Orchard DLC\n");
    bool second_read = second && read_add_on(2, "Original Workshop DLC\n");
    snprintf(outcome, capacity, "DLC count %u | Orchard %s | Workshop %s",
        count, first ? (first_read ? "read" : "unreadable") : "off",
        second ? (second_read ? "read" : "unreadable") : "off");
}

int main(void)
{
    char outcome[120];
    describe_add_ons(outcome, sizeof(outcome));
    char receipt[178];
    int length = snprintf(receipt, sizeof(receipt), "Handheld DLC guest " HANDHELD_FIXTURE_VERSION ": %s\n", outcome);
    if (length > 0 && (size_t)length < sizeof(receipt)) {
        svcOutputDebugString(receipt, (size_t)length);
    }

    PrintConsole *console = consoleInit(NULL);
    if (!console->consoleInitialised) {
        return 1;
    }
    puts("Handheld Studio / Switch DLC / " HANDHELD_FIXTURE_VERSION);
    puts("");
    puts(outcome);
    puts("");
    puts("Press Plus to exit.");
    consoleUpdate(NULL);

    padConfigureInput(1, HidNpadStyleSet_NpadStandard);
    PadState pad;
    padInitializeDefault(&pad);
    while (appletMainLoop()) {
        padUpdate(&pad);
        if (padGetButtonsDown(&pad) & HidNpadButton_Plus) {
            break;
        }
        consoleUpdate(NULL);
    }
    consoleExit(NULL);
    return 0;
}
