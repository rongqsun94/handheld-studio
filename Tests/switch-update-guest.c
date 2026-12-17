#include <switch.h>

#include <stdio.h>

#ifndef HANDHELD_FIXTURE_VERSION
#define HANDHELD_FIXTURE_VERSION "1.0.0"
#endif

int main(void)
{
    static const char receipt[] = "Handheld Title Update guest: " HANDHELD_FIXTURE_VERSION "\n";
    svcOutputDebugString(receipt, sizeof(receipt) - 1);

    PrintConsole *console = consoleInit(NULL);
    if (!console->consoleInitialised) {
        return 1;
    }
    puts("Handheld Studio / Switch title update");
    puts("");
    puts("Running original program version " HANDHELD_FIXTURE_VERSION);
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
