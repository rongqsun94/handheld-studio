// SPDX-License-Identifier: CC0-1.0
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <switch.h>

typedef struct {
    HidSixAxisSensorHandle handle;
    int accel[3];
    int gyro[3];
    int peak[3];
    u64 sample;
    bool connected;
} Sensor;

static const u32 supported_styles = HidNpadStyleTag_NpadHandheld |
    HidNpadStyleTag_NpadJoyLeft | HidNpadStyleTag_NpadJoyRight;

static const char *style_name(u32 style)
{
    switch (style) {
        case HidNpadStyleTag_NpadHandheld: return "Handheld";
        case HidNpadStyleTag_NpadJoyLeft: return "JoyLeft";
        case HidNpadStyleTag_NpadJoyRight: return "JoyRight";
        default: return "Waiting";
    }
}

static bool start_sensor(Sensor *sensor, HidNpadIdType id, u32 style)
{
    if (!style) return false;
    HidSixAxisSensorHandle handle;
    Result result = hidGetSixAxisSensorHandles(&handle, 1, id, style);
    if (R_SUCCEEDED(result)) result = hidStartSixAxisSensor(handle);
    if (R_FAILED(result)) {
        char error[96];
        snprintf(error, sizeof(error), "HHS-MOTION start failed style=%s result=%08x\n", style_name(style), result);
        svcOutputDebugString(error, strlen(error));
        return false;
    }
    *sensor = (Sensor){.handle = handle};
    return true;
}

static int milli(float value)
{
    if (!isfinite(value)) return 0;
    return (int)(fmaxf(-2000, fminf(2000, value)) * 1000.0f);
}

static void update_sensor(Sensor *sensor)
{
    HidSixAxisSensorState state = {0};
    if (!hidGetSixAxisSensorStates(sensor->handle, &state, 1)) {
        sensor->connected = false;
        memset(sensor->accel, 0, sizeof(sensor->accel));
        memset(sensor->gyro, 0, sizeof(sensor->gyro));
        return;
    }
    sensor->sample = state.sampling_number;
    sensor->connected = (state.attributes & HidSixAxisSensorAttribute_IsConnected) != 0;
    const float accel[3] = {state.acceleration.x, state.acceleration.y, state.acceleration.z};
    const float gyro[3] = {state.angular_velocity.x, state.angular_velocity.y, state.angular_velocity.z};
    for (unsigned axis = 0; axis < 3; ++axis) {
        sensor->accel[axis] = milli(accel[axis]);
        sensor->gyro[axis] = milli(gyro[axis]);
        if (sensor->connected && abs(sensor->gyro[axis]) > abs(sensor->peak[axis])) {
            sensor->peak[axis] = sensor->gyro[axis];
        }
    }
}

static void report_sensor(const Sensor *sensor, u32 style,
                          HidAnalogStickState left, HidAnalogStickState right, u64 buttons)
{
    char line[256];
    int written = snprintf(line, sizeof(line),
        "HHS-MOTION style=%s side=%u connected=%u sample=%llu "
        "accel=%d,%d,%d gyro=%d,%d,%d left=%d,%d right=%d,%d buttons=%llx\n",
        style_name(style), (unsigned)sensor->handle.device_idx,
        (unsigned)sensor->connected, (unsigned long long)sensor->sample,
        sensor->accel[0], sensor->accel[1], sensor->accel[2],
        sensor->gyro[0], sensor->gyro[1], sensor->gyro[2],
        left.x, left.y, right.x, right.y, (unsigned long long)buttons);
    if (written > 0 && (size_t)written < sizeof(line)) svcOutputDebugString(line, (size_t)written);
}

static void report_pad(u32 style, HidNpadIdType id, u64 buttons)
{
    char line[96];
    int written = snprintf(line, sizeof(line), "HHS-MOTION pad style=%s id=%x buttons=%llx\n",
        style_name(style), (unsigned)id, (unsigned long long)buttons);
    if (written > 0 && (size_t)written < sizeof(line)) svcOutputDebugString(line, (size_t)written);
}

#ifdef HHS_MOTION_CONTROLLER_APPLET
static void request_controller(void)
{
    HidLaControllerSupportArg applet_arg;
    hidLaCreateControllerSupportArg(&applet_arg);
    applet_arg.hdr.player_count_min = 1;
    applet_arg.hdr.player_count_max = 1;
    applet_arg.hdr.enable_permit_joy_dual = 0;
    applet_arg.hdr.enable_single_mode = 1;
    HidLaControllerSupportResultInfo selected_pad = {0};
    Result result = hidLaShowControllerSupport(&selected_pad, &applet_arg);
    char line[96];
    snprintf(line, sizeof(line), "HHS-MOTION applet result=%08x players=%d id=%x\n",
             result, selected_pad.player_count, selected_pad.selected_id);
    svcOutputDebugString(line, strlen(line));
}
#endif

int main(void)
{
    PrintConsole *console = consoleInit(NULL);
    bool show = console && console->consoleInitialised;
    padConfigureInput(1, supported_styles);
    PadState pad;
    padInitializeDefault(&pad);
    u32 configured_styles = 0;
    Result result = hidGetSupportedNpadStyleSet(&configured_styles);
    char configuration[80];
    snprintf(configuration, sizeof(configuration), "HHS-MOTION style mask=%08x result=%08x\n",
             configured_styles, result);
    svcOutputDebugString(configuration, strlen(configuration));
    svcOutputDebugString("HHS-MOTION ready\n", sizeof("HHS-MOTION ready\n") - 1);
#ifdef HHS_MOTION_CONTROLLER_APPLET
    request_controller();
#endif

    Sensor sensor = {0};
    bool started = false;
    HidNpadIdType id = HidNpadIdType_No1;
    u32 style = 0;
    u64 last_report = 0;
    while (appletMainLoop()) {
        padUpdate(&pad);
        const u64 buttons = padGetButtons(&pad);
        const u64 pressed = padGetButtonsDown(&pad);

        const u32 selected = padGetStyleSet(&pad);
        const HidNpadIdType next_id = selected & HidNpadStyleTag_NpadHandheld ? HidNpadIdType_Handheld : HidNpadIdType_No1;
        const u32 next_style = hidGetNpadStyleSet(next_id) & supported_styles;
        if (style != next_style || id != next_id) {
            if (started) hidStopSixAxisSensor(sensor.handle);
            style = next_style;
            id = next_id;
            started = start_sensor(&sensor, id, style);
            report_pad(style, id, buttons);
        }

        if (pressed || padGetButtonsUp(&pad)) report_pad(style, id, buttons);
        if (pressed & (style == HidNpadStyleTag_NpadJoyLeft ? HidNpadButton_Minus : HidNpadButton_Plus)) break;
        if (started) update_sensor(&sensor);
        const u64 now = armTicksToNs(armGetSystemTick());
        if (now - last_report >= 45000000ULL) {
            const HidAnalogStickState left = padGetStickPos(&pad, 0);
            const HidAnalogStickState right = padGetStickPos(&pad, 1);
            if (started) report_sensor(&sensor, style, left, right, buttons);
            if (show) {
                printf("\x1b[H\x1b[2J\nSwitch Six-Axis Input Diagnostic\n\n"
                       "Controller  %s\nStick L     %+6d %+6d\nStick R     %+6d %+6d\n",
                       style_name(style), left.x, left.y, right.x, right.y);
                if (started) {
                    printf("\nSensor      %s  sample %llu\n"
                           "Accel x/y/z %+6d %+6d %+6d\n"
                           "Gyro  x/y/z %+6d %+6d %+6d\n"
                           "Peak  x/y/z %+6d %+6d %+6d\n",
                           sensor.connected ? "connected" : "waiting",
                           (unsigned long long)sensor.sample,
                           sensor.accel[0], sensor.accel[1], sensor.accel[2],
                           sensor.gyro[0], sensor.gyro[1], sensor.gyro[2],
                           sensor.peak[0], sensor.peak[1], sensor.peak[2]);
                } else {
                    puts("\nWaiting for a supported controller...");
                }
                printf("\nValues are scaled by 1000. %s exits.\n",
                       style == HidNpadStyleTag_NpadJoyLeft ? "Minus" : "Plus");
                consoleUpdate(NULL);
            }
            last_report = now;
        }
        svcSleepThread(8000000);
    }
    if (started) hidStopSixAxisSensor(sensor.handle);
    if (show) consoleExit(NULL);
    return 0;
}
