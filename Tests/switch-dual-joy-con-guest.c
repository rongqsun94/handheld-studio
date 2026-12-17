// SPDX-License-Identifier: CC0-1.0
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <switch.h>

#define PLAYER_COUNT 2

typedef struct {
    HidNpadIdType id;
    PadState pad;
    u32 style;
    HidSixAxisSensorHandle motion;
    HidSixAxisSensorState sample;
    bool sensing;
    int gyro_peak[3];
} Player;

static const u32 styles = HidNpadStyleTag_NpadJoyLeft | HidNpadStyleTag_NpadJoyRight;

static const char *name_of(u32 style)
{
    switch (style) {
        case HidNpadStyleTag_NpadJoyLeft: return "JoyLeft";
        case HidNpadStyleTag_NpadJoyRight: return "JoyRight";
        default: return "None";
    }
}

static int milli(float value)
{
    return isfinite(value) ? (int)(fmaxf(-2000, fminf(2000, value)) * 1000.0f) : 0;
}

static void stop_sensor(Player *player)
{
    if (player->sensing) hidStopSixAxisSensor(player->motion);
    player->sensing = false;
    player->sample = (HidSixAxisSensorState){0};
}

static void update_player(Player *player)
{
    padUpdate(&player->pad);
    const u32 style = padIsConnected(&player->pad) ? hidGetNpadStyleSet(player->id) & styles : 0;
    if (style != player->style) {
        stop_sensor(player);
        player->style = style;
        memset(player->gyro_peak, 0, sizeof(player->gyro_peak));
        if (style == HidNpadStyleTag_NpadJoyLeft || style == HidNpadStyleTag_NpadJoyRight) {
            Result result = hidGetSixAxisSensorHandles(&player->motion, 1, player->id, style);
            if (R_SUCCEEDED(result)) result = hidStartSixAxisSensor(player->motion);
            player->sensing = R_SUCCEEDED(result);
            if (!player->sensing) {
                char line[96];
                snprintf(line, sizeof(line), "HHS-JOY sensor startup id=%x style=%s result=%08x\n",
                         (unsigned)player->id, name_of(style), result);
                svcOutputDebugString(line, strlen(line));
            }
        }
    }
    if (!player->sensing || hidGetSixAxisSensorStates(player->motion, &player->sample, 1) == 0) {
        player->sample = (HidSixAxisSensorState){0};
        return;
    }
    const int gyro[] = {milli(player->sample.angular_velocity.x), milli(player->sample.angular_velocity.y),
                        milli(player->sample.angular_velocity.z)};
    for (unsigned axis = 0; axis < 3; ++axis) {
        if (abs(gyro[axis]) > abs(player->gyro_peak[axis])) player->gyro_peak[axis] = gyro[axis];
    }
}

static void report_player(unsigned frame, unsigned number, const Player *player)
{
    const HidSixAxisSensorState *sample = &player->sample;
    const HidAnalogStickState left = padGetStickPos(&player->pad, 0);
    const HidAnalogStickState right = padGetStickPos(&player->pad, 1);
    char line[256];
    int size = snprintf(line, sizeof(line),
                        "HHS-JOY frame=%u player=%u id=%x style=%s pad=%u device=%u sensor=%u sample=%llu "
                        "buttons=%llx left=%d,%d right=%d,%d accel=%d,%d,%d gyro=%d,%d,%d\n",
                        frame, number, (unsigned)player->id, name_of(player->style), padIsConnected(&player->pad),
                        player->sensing ? (unsigned)player->motion.device_idx : 255,
                        (sample->attributes & HidSixAxisSensorAttribute_IsConnected) != 0,
                        (unsigned long long)sample->sampling_number, (unsigned long long)padGetButtons(&player->pad),
                        left.x, left.y, right.x, right.y,
                        milli(sample->acceleration.x), milli(sample->acceleration.y), milli(sample->acceleration.z),
                        milli(sample->angular_velocity.x), milli(sample->angular_velocity.y), milli(sample->angular_velocity.z));
    if (size > 0 && (size_t)size < sizeof(line)) svcOutputDebugString(line, (size_t)size);
}

static void display_player(unsigned number, const Player *player)
{
    const HidSixAxisSensorState *sample = &player->sample;
    printf("Player %u   %s   Npad %x   %s   Sample %llu\n"
           "Buttons %08llx     Gyro %+5d %+5d %+5d\n"
           "Accel   %+5d %+5d %+5d    Peak %+5d %+5d %+5d\n\n",
           number, name_of(player->style), (unsigned)player->id,
           (sample->attributes & HidSixAxisSensorAttribute_IsConnected) ? "connected" : "waiting",
           (unsigned long long)sample->sampling_number, (unsigned long long)padGetButtons(&player->pad),
           milli(sample->angular_velocity.x), milli(sample->angular_velocity.y), milli(sample->angular_velocity.z),
           milli(sample->acceleration.x), milli(sample->acceleration.y), milli(sample->acceleration.z),
           player->gyro_peak[0], player->gyro_peak[1], player->gyro_peak[2]);
}

#ifdef HHS_DUAL_JOY_CON_APPLET
static void request_controllers(void)
{
    HidLaControllerSupportArg argument;
    hidLaCreateControllerSupportArg(&argument);
    argument.hdr.player_count_min = PLAYER_COUNT;
    argument.hdr.player_count_max = PLAYER_COUNT;
    argument.hdr.enable_permit_joy_dual = 0;
    argument.hdr.enable_single_mode = 0;
    HidLaControllerSupportResultInfo chosen = {0};
    const Result result = hidLaShowControllerSupport(&chosen, &argument);
    char line[80];
    snprintf(line, sizeof(line), "HHS-JOY applet result=%08x players=%d selected=%x\n",
             result, chosen.player_count, chosen.selected_id);
    svcOutputDebugString(line, strlen(line));
}
#endif

int main(void)
{
    PrintConsole *console = consoleInit(NULL);
    const bool show = console && console->consoleInitialised;
    padConfigureInput(PLAYER_COUNT, styles);
    const Result hold_result = hidSetNpadJoyHoldType(HidNpadJoyHoldType_Horizontal);
    u32 enabled_styles = 0;
    const Result style_result = hidGetSupportedNpadStyleSet(&enabled_styles);
    char settings[96];
    snprintf(settings, sizeof(settings), "HHS-JOY ready mask=%08x style_result=%08x hold_result=%08x\n",
             enabled_styles, style_result, hold_result);
    svcOutputDebugString(settings, strlen(settings));
#ifdef HHS_DUAL_JOY_CON_APPLET
    request_controllers();
#endif

    Player players[PLAYER_COUNT] = {{.id = HidNpadIdType_No1}, {.id = HidNpadIdType_No2}};
    for (unsigned index = 0; index < PLAYER_COUNT; ++index) padInitialize(&players[index].pad, players[index].id);
    unsigned frame = 0;
    u64 last_report = 0;
    while (appletMainLoop()) {
        bool button_event = false;
        for (unsigned index = 0; index < PLAYER_COUNT; ++index) {
            update_player(&players[index]);
            const PadState *pad = &players[index].pad;
            if (padGetButtonsDown(pad) || padGetButtonsUp(pad)) button_event = true;
        }
        const u64 now = armTicksToNs(armGetSystemTick());
        if (button_event || now - last_report >= 32000000ULL) {
            for (unsigned index = 0; index < PLAYER_COUNT; ++index) report_player(frame, index + 1, &players[index]);
            last_report = now;
        }
        if (show && frame % 6 == 0) {
            puts("\x1b[H\x1b[2J\nSwitch Dual Joy-Con Diagnostic\n");
            for (unsigned index = 0; index < PLAYER_COUNT; ++index) display_player(index + 1, &players[index]);
            puts("Separate Npad slots. Motion values are scaled by 1000.");
            consoleUpdate(NULL);
        }
        frame++;
        svcSleepThread(8000000);
    }
    for (unsigned index = 0; index < PLAYER_COUNT; ++index) stop_sensor(&players[index]);
    if (show) consoleExit(NULL);
    return 0;
}
