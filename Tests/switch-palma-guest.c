// SPDX-License-Identifier: CC0-1.0
#include <stdbool.h>
#include <stdint.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <switch.h>

static const char *phase_marker = "sdmc:/hhs-palma-phase.txt";

static void report(const char *line)
{
    svcOutputDebugString(line, strlen(line));
}

static void receipt(const char *name, Result result)
{
    char line[112];
    snprintf(line, sizeof(line), "HHS-PALMA %s rc=%08x\n", name, (unsigned)result);
    report(line);
}

static uint32_t digest(const void *data, size_t size)
{
    const uint8_t *bytes = data;
    uint32_t result = UINT32_C(2166136261);
    for (size_t index = 0; index < size; ++index)
        result = (result ^ bytes[index]) * UINT32_C(16777619);
    return result;
}

static bool complete(const char *name, Event *event, HidPalmaConnectionHandle handle,
                     Result submitted, HidPalmaOperationType expected_type,
                     HidPalmaOperationInfo *info)
{
    receipt(name, submitted);
    if (R_FAILED(submitted))
        return false;
    Result wait = eventWait(event, 900000000ULL);
    char line[196];
    if (R_FAILED(wait)) {
        snprintf(line, sizeof(line), "HHS-PALMA %s event=%08x\n", name, (unsigned)wait);
        report(line);
        return false;
    }
    Result result = hidGetPalmaOperationInfo(handle, info);
    snprintf(line, sizeof(line), "HHS-PALMA %s event=%08x info=%08x operation=%u result=%08x payload=%08x\n",
             name, (unsigned)wait, (unsigned)result, (unsigned)info->type, (unsigned)info->res,
             (unsigned)digest(info->data, sizeof(HidPalmaApplicationSectionAccessBuffer)));
    report(line);
    return R_SUCCEEDED(result) && R_SUCCEEDED(info->res) && info->type == (uint32_t)expected_type;
}

static void choose_phase(char *phase, size_t length)
{
    (void)fsdevMountSdmc();
    FILE *file = fopen(phase_marker, "rb");
    if (!file)
        return;
    char choice[16] = {0};
    if (fgets(choice, sizeof(choice), file)) {
        choice[strcspn(choice, "\r\n")] = 0;
        if (!strcmp(choice, "cold") || !strcmp(choice, "empty") ||
            !strcmp(choice, "queue") || !strcmp(choice, "control"))
            snprintf(phase, length, "%s", choice);
    }
    fclose(file);
}

static bool queue_checks(HidPalmaConnectionHandle handle, Event *event,
                         const HidPalmaApplicationSectionAccessBuffer *first)
{
    HidPalmaApplicationSectionAccessBuffer second = *first;
    for (size_t index = 0; index < sizeof(second.data); ++index)
        second.data[index] ^= 0xa5;
    const size_t bytes = sizeof(first->data);
    const Result write_first = hidWritePalmaApplicationSection(handle, 0, bytes, first);
    const Result read_first = hidReadPalmaApplicationSection(handle, 0, bytes);
    const Result write_second = hidWritePalmaApplicationSection(handle, 0, bytes, &second);
    const Result read_second = hidReadPalmaApplicationSection(handle, 0, bytes);
    HidPalmaApplicationSectionAccessBuffer overfull = {0};
    Result overflow = hidWritePalmaApplicationSection(handle, 0, bytes, &overfull);
    receipt("queue-overflow", overflow);
    HidPalmaOperationInfo info = {0};
    bool fifo = complete("queue-write-first", event, handle, write_first,
                         HidPalmaOperationType_WriteApplicationSection, &info);
    bool first_read = complete("queue-read-first", event, handle, read_first,
                                HidPalmaOperationType_ReadApplicationSection, &info);
    fifo = fifo && first_read && !memcmp(info.data, first->data, bytes);
    bool second_write = complete("queue-write-second", event, handle, write_second,
                                   HidPalmaOperationType_WriteApplicationSection, &info);
    bool second_read = complete("queue-read-second", event, handle, read_second,
                                  HidPalmaOperationType_ReadApplicationSection, &info);
    fifo = fifo && second_write && second_read && !memcmp(info.data, second.data, bytes);

    const HidPalmaConnectionHandle wrong = { .handle = UINT64_MAX };
    Result bad_handle = hidReadPalmaApplicationSection(wrong, 0, 1);
    Result bad_offset = hidReadPalmaApplicationSection(handle, -1, 1);
    Result bad_length = hidWritePalmaApplicationSection(handle, (int32_t)bytes - 1, 2, &overfull);
    Result extra_event = eventWait(event, 50000000ULL);
    receipt("queue-invalid-handle", bad_handle);
    receipt("queue-invalid-offset", bad_offset);
    receipt("queue-invalid-length", bad_length);
    receipt("queue-extra-event", extra_event);
    bool rejected = R_FAILED(overflow) && R_FAILED(bad_handle) && R_FAILED(bad_offset) &&
                    R_FAILED(bad_length) && extra_event == KERNELRESULT(TimedOut);

    const size_t offset = 37;
    const size_t length = 29;
    bool partial = complete("queue-subread", event, handle,
                            hidReadPalmaApplicationSection(handle, offset, length),
                            HidPalmaOperationType_ReadApplicationSection, &info);
    uint8_t expected[sizeof(info.data)] = {0};
    memcpy(expected, second.data + offset, length);
    partial = partial && !memcmp(info.data, expected, sizeof(expected));

    HidPalmaApplicationSectionAccessBuffer one_byte = { .data = { 0xfe } };
    bool wrote_edge = complete("queue-write-edge", event, handle,
                               hidWritePalmaApplicationSection(handle, (int32_t)bytes - 1, 1, &one_byte),
                               HidPalmaOperationType_WriteApplicationSection, &info);
    bool read_edge = complete("queue-read-edge", event, handle,
                              hidReadPalmaApplicationSection(handle, 0, bytes),
                              HidPalmaOperationType_ReadApplicationSection, &info);
    second.data[bytes - 1] = one_byte.data[0];
    bool edge = wrote_edge && read_edge && !memcmp(info.data, second.data, bytes);

    char summary[160];
    snprintf(summary, sizeof(summary), "HHS-PALMA end phase=queue fifo=%d rejected=%d partial=%d edge=%d verdict=%s\n",
             fifo, rejected, partial, edge, fifo && rejected && partial && edge ? "PASS" : "FAIL");
    report(summary);
    return fifo && rejected && partial && edge;
}

static int milli(float value)
{
    return isfinite(value) ? (int)(fmaxf(-2000, fminf(2000, value)) * 1000.0f) : 0;
}

static int monitor_controls(void)
{
    PrintConsole *console = consoleInit(NULL);
    bool visible = console && console->consoleInitialised;
    const HidNpadIdType id = HidNpadIdType_No1;
    padConfigureInput(1, HidNpadStyleTag_NpadPalma);
    HidSixAxisSensorHandle sensor = {0};
    bool sensor_active = false;
    Result sensor_result = UINT32_MAX;
    uint64_t last = 0;
    report("HHS-PALMA control ready\n");
    while (appletMainLoop()) {
        const uint32_t style = hidGetNpadStyleSet(id);
        HidNpadPalmaState pad = {0};
        const size_t count = hidGetNpadStatesPalma(id, &pad, 1);
        if (style & HidNpadStyleTag_NpadPalma) {
            if (!sensor_active) {
                sensor_result = hidGetSixAxisSensorHandles(&sensor, 1, id, HidNpadStyleTag_NpadPalma);
                if (R_SUCCEEDED(sensor_result))
                    sensor_result = hidStartSixAxisSensor(sensor);
                sensor_active = R_SUCCEEDED(sensor_result);
            }
        } else if (sensor_active) {
            (void)hidStopSixAxisSensor(sensor);
            sensor_active = false;
        }
        unsigned connected = (pad.attributes & HidNpadAttribute_IsConnected) != 0;
        HidSixAxisSensorState motion = {0};
        size_t samples = sensor_active ? hidGetSixAxisSensorStates(sensor, &motion, 1) : 0;
        int ax = milli(motion.acceleration.x);
        int ay = milli(motion.acceleration.y);
        int az = milli(motion.acceleration.z);
        int gx = milli(motion.angular_velocity.x);
        int gy = milli(motion.angular_velocity.y);
        int gz = milli(motion.angular_velocity.z);
        uint64_t now = armTicksToNs(armGetSystemTick());
        if (now - last >= 45000000ULL) {
            last = now;
            char line[250];
            snprintf(line, sizeof(line),
                     "HHS-PALMA control style=%08x count=%zu connected=%u buttons=%016llx stick=%d,%d "
                     "sensor_rc=%08x sensor_count=%zu motion_sample=%llu accel=%d,%d,%d gyro=%d,%d,%d\n",
                     style, count, connected, (unsigned long long)pad.buttons, pad.analog_stick_l.x,
                     pad.analog_stick_l.y, (unsigned)sensor_result, samples,
                     (unsigned long long)motion.sampling_number, ax, ay, az, gx, gy, gz);
            report(line);
            if (visible) {
                printf("\x1b[H\x1b[2JHandheld Studio / Palma controls\n\n"
                       "Style  %02x  %s\nStick  %+d %+d\nButtons %016llx\n"
                       "Acceleration %+d %+d %+d\nRotation     %+d %+d %+d\n",
                       style, connected ? "connected" : "waiting", pad.analog_stick_l.x, pad.analog_stick_l.y,
                       (unsigned long long)pad.buttons, ax, ay, az, gx, gy, gz);
            }
        }
        if (visible)
            consoleUpdate(NULL);
        else
            svcSleepThread(10000000ULL);
    }
    if (sensor_active)
        (void)hidStopSixAxisSensor(sensor);
    if (visible)
        consoleExit(NULL);
    return 0;
}

int main(void)
{
    char phase[16] = "roundtrip";
    choose_phase(phase, sizeof(phase));
    if (!strcmp(phase, "control"))
        return monitor_controls();
    HidPalmaApplicationSectionAccessBuffer expected;
    for (size_t i = 0; i < sizeof(expected.data); ++i)
        expected.data[i] = (uint8_t)((17 + 29 * i) ^ ((13 * i) >> 4));
    if (!strcmp(phase, "empty"))
        memset(&expected, 0, sizeof(expected));

    char line[160];
    snprintf(line, sizeof(line), "HHS-PALMA start phase=%s HOS=%08x expected=%08x\n",
             phase, (unsigned)hosversionGet(), (unsigned)digest(expected.data, sizeof(expected.data)));
    report(line);
    HidPalmaConnectionHandle handle = {0};
    Result connection = hidGetPalmaConnectionHandle(HidNpadIdType_No1, &handle);
    receipt("connection", connection);
    Result init = R_SUCCEEDED(connection) ? hidInitializePalma(handle) : connection;
    receipt("initialization", init);
    Event event = {0};
    Result acquired = R_SUCCEEDED(init) ? hidAcquirePalmaOperationCompleteEvent(handle, &event, true) : init;
    receipt("event-handle", acquired);
    bool writes = strcmp(phase, "roundtrip") != 0;
    bool read = false;
    bool matches = false;
    if (R_SUCCEEDED(acquired)) {
        (void)eventClear(&event);
        if (!strcmp(phase, "queue")) {
            bool ok = queue_checks(handle, &event, &expected);
            eventClose(&event);
            return ok ? 0 : 1;
        }
        if (!writes) {
            HidPalmaOperationInfo info = {0};
            writes = complete("write", &event, handle,
                              hidWritePalmaApplicationSection(handle, 0, sizeof(expected.data), &expected),
                              HidPalmaOperationType_WriteApplicationSection, &info);
        }
        HidPalmaOperationInfo info = {0};
        read = complete("read", &event, handle,
                        hidReadPalmaApplicationSection(handle, 0, sizeof(expected.data)),
                        HidPalmaOperationType_ReadApplicationSection, &info);
        matches = read && memcmp(info.data, expected.data, sizeof(expected.data)) == 0;
        eventClose(&event);
    }
    bool ok = writes && read && matches;
    snprintf(line, sizeof(line), "HHS-PALMA end phase=%s write=%d read=%d exact=%d verdict=%s\n",
             phase, writes, read, matches, ok ? "PASS" : "FAIL");
    report(line);

    PrintConsole *console = consoleInit(NULL);
    if (!console->consoleInitialised)
        return ok ? 0 : 1;
    puts("Handheld Studio / Palma application data");
    printf("Phase: %s\n", phase);
    printf("Write completion: %s\n", writes ? "OK" : "missing");
    printf("Read completion: %s\n", read ? "OK" : "missing");
    printf("Application data: %s\n", matches ? "256 bytes matched" : "no match");
    puts(ok ? "PASS" : "FAIL");
    puts("Press Plus to exit.");
    padConfigureInput(1, HidNpadStyleSet_NpadStandard);
    PadState pad;
    padInitializeDefault(&pad);
    while (appletMainLoop()) {
        padUpdate(&pad);
        if (padGetButtonsDown(&pad) & HidNpadButton_Plus)
            break;
        consoleUpdate(NULL);
    }
    consoleExit(NULL);
    return ok ? 0 : 1;
}
