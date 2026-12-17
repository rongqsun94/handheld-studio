#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <switch.h>

static const char *counter_path = "game:/counter.bin";

static Result select_user(AccountUid *user)
{
    Result result = accountInitialize(AccountServiceType_Application);
    if (R_FAILED(result)) {
        return result;
    }
    result = accountGetPreselectedUser(user);
    if (R_FAILED(result) || !accountUidIsValid(user)) {
        result = accountGetLastOpenedUser(user);
    }
    accountExit();
    return result;
}

static void advance_counter(char *outcome, size_t capacity)
{
    uint32_t current = 0;
    FILE *file = fopen(counter_path, "rb");
    if (file != NULL) {
        bool read = fread(&current, sizeof(current), 1, file) == 1 && fgetc(file) == EOF && !ferror(file);
        fclose(file);
        if (!read || current == UINT32_MAX) {
            snprintf(outcome, capacity, "Invalid saved counter");
            return;
        }
    } else if (errno != ENOENT) {
        snprintf(outcome, capacity, "Save read failed: errno %d", errno);
        return;
    }

    uint32_t next = current + 1;
    file = fopen(counter_path, "wb");
    if (file == NULL) {
        snprintf(outcome, capacity, "Save open failed: errno %d", errno);
        return;
    }
    bool written = fwrite(&next, sizeof(next), 1, file) == 1;
    if (fclose(file) != 0 || !written) {
        snprintf(outcome, capacity, "Save write failed: errno %d", errno);
        return;
    }
    Result committed = fsdevCommitDevice("game");
    if (R_FAILED(committed)) {
        snprintf(outcome, capacity, "Save commit failed: 0x%08x", committed);
        return;
    }
    snprintf(outcome, capacity, "Read %u | Wrote %u", current, next);
}

static void report(const char *outcome)
{
    char receipt[128];
    int size = snprintf(receipt, sizeof(receipt), "Handheld Switch save probe: %s\n", outcome);
    if (size > 0 && (size_t)size < sizeof(receipt)) {
        svcOutputDebugString(receipt, (size_t)size);
    }
}

static void draw(const char *outcome)
{
    consoleClear();
    puts("Handheld Studio  /  Switch account save");
    puts("");
    puts(outcome);
    puts("");
    puts("Press A to save again, or Plus to exit.");
    consoleUpdate(NULL);
}

int main(void)
{
    AccountUid user = {0};
    char outcome[84];
    Result result = select_user(&user);
    bool mounted = false;
    if (R_FAILED(result) || !accountUidIsValid(&user)) {
        snprintf(outcome, sizeof(outcome), "Account selection failed: 0x%08x", result);
    } else {
        result = fsdevMountSaveData("game", FS_SAVEDATA_CURRENT_APPLICATIONID, user);
        mounted = R_SUCCEEDED(result);
        if (mounted) {
            advance_counter(outcome, sizeof(outcome));
        } else {
            snprintf(outcome, sizeof(outcome), "Account save mount failed: 0x%08x", result);
        }
    }
    report(outcome);

    PrintConsole *console = consoleInit(NULL);
    if (!console->consoleInitialised) {
        if (mounted) {
            fsdevUnmountDevice("game");
        }
        return 1;
    }
    draw(outcome);
    padConfigureInput(1, HidNpadStyleSet_NpadStandard);
    PadState pad;
    padInitializeDefault(&pad);
    while (appletMainLoop()) {
        padUpdate(&pad);
        u64 pressed = padGetButtonsDown(&pad);
        if (pressed & HidNpadButton_Plus) {
            break;
        }
        if (mounted && (pressed & HidNpadButton_A)) {
            advance_counter(outcome, sizeof(outcome));
            report(outcome);
            draw(outcome);
        } else {
            consoleUpdate(NULL);
        }
    }
    if (mounted) {
        fsdevUnmountDevice("game");
    }
    consoleExit(NULL);
    return 0;
}
