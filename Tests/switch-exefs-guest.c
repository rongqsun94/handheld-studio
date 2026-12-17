#include <stdio.h>
#include <switch.h>

int main(void)
{
    static const char started[] = "HandheldNSP original Switch guest executed\n";
    svcOutputDebugString(started, sizeof(started) - 1);

    PrintConsole *console = consoleInit(NULL);
    if (!console->consoleInitialised) {
        return 1;
    }

    padConfigureInput(1, HidNpadStyleSet_NpadStandard);
    PadState pad;
    padInitializeDefault(&pad);

    puts("Handheld Studio  /  Switch ExeFS");
    puts("Original guest loaded from NSP");
    puts("");
    puts("Press A to count, Plus to exit.");
    unsigned count = 0;
    printf("Count: %u\n", count);
    consoleUpdate(NULL);

    static const char updated[] = "HandheldNSP guest updated its console\n";
    svcOutputDebugString(updated, sizeof(updated) - 1);

    while (appletMainLoop()) {
        padUpdate(&pad);
        u64 down = padGetButtonsDown(&pad);
        if (down & HidNpadButton_Plus) {
            break;
        }
        if (down & HidNpadButton_A) {
            printf("\x1b[5;1HCount: %u\n", ++count);
            static const char pressed[] = "HandheldNSP guest received A\n";
            svcOutputDebugString(pressed, sizeof(pressed) - 1);
        }
        consoleUpdate(NULL);
    }

    consoleExit(NULL);
    return 0;
}
