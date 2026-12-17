#include <stdio.h>
#include <string.h>
#include <switch.h>

int main(void)
{
    char outcome[96] = {0};
    Result mounted = romfsMountFromCurrentProcess("probe");
    if (R_FAILED(mounted)) {
        snprintf(outcome, sizeof(outcome), "RomFS mount failed: 0x%08x", mounted);
    } else {
        FILE *message = fopen("probe:/fixture.txt", "r");
        if (message != NULL && fgets(outcome, sizeof(outcome), message) != NULL) {
            outcome[strcspn(outcome, "\r\n")] = '\0';
        } else {
            snprintf(outcome, sizeof(outcome), "RomFS file read failed");
        }
        if (message != NULL) {
            fclose(message);
        }
        romfsUnmount("probe");
    }

    char receipt[128];
    int size = snprintf(receipt, sizeof(receipt), "Handheld ROMFS probe: %s\n", outcome);
    if (size > 0 && (size_t)size < sizeof(receipt)) {
        svcOutputDebugString(receipt, (size_t)size);
    }

    PrintConsole *console = consoleInit(NULL);
    if (!console->consoleInitialised) {
        return 1;
    }
    puts("Handheld Studio  /  Switch RomFS");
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
