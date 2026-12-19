#include "RetroInput.h"
#include "RetroSession.h"

#include <math.h>

void rb_input_initialize_motion(struct RBInput *input, bool supported) {
    input->motionSupported = supported;
    input->motion[RETRO_SENSOR_ACCELEROMETER_Y] = -9.80665f;
}

void rb_input_set_primary(struct RBInput *input, uint16_t buttons, int16_t pointerX, int16_t pointerY, bool pointerDown) {
    input->buttons = buttons;
    input->pointerX = pointerX;
    input->pointerY = pointerY;
    input->pointerDown = pointerDown;
}

void rb_input_set_second(struct RBInput *input, uint16_t buttons) {
    input->secondButtons = buttons;
}

void rb_input_set_analog(struct RBInput *input, int16_t leftX, int16_t leftY, int16_t rightX, int16_t rightY) {
    input->leftX = leftX;
    input->leftY = leftY;
    input->rightX = rightX;
    input->rightY = rightY;
}

int16_t rb_input_read(const struct RBInput *input, unsigned port, unsigned device, unsigned index,
                      unsigned id, bool linked, bool microphoneButton) {
    if (port > (linked ? 1U : 0U)) {
        return 0;
    }
    if (port && (device & RETRO_DEVICE_MASK) != RETRO_DEVICE_JOYPAD) {
        return 0;
    }
    switch (device & RETRO_DEVICE_MASK) {
        case RETRO_DEVICE_JOYPAD: {
            if (index) {
                return 0;
            }
            uint16_t buttons = port ? input->secondButtons : input->buttons;
            if (!port && microphoneButton) {
                buttons |= 1U << RETRO_DEVICE_ID_JOYPAD_L3;
            }
            if (id == RETRO_DEVICE_ID_JOYPAD_MASK) {
                return (int16_t)buttons;
            }
            return id < 16 ? (int16_t)((buttons >> id) & 1) : 0;
        }
        case RETRO_DEVICE_ANALOG:
            switch (index) {
                case RETRO_DEVICE_INDEX_ANALOG_LEFT:
                    return id == RETRO_DEVICE_ID_ANALOG_X ? input->leftX :
                        id == RETRO_DEVICE_ID_ANALOG_Y ? input->leftY : 0;
                case RETRO_DEVICE_INDEX_ANALOG_RIGHT:
                    return id == RETRO_DEVICE_ID_ANALOG_X ? input->rightX :
                        id == RETRO_DEVICE_ID_ANALOG_Y ? input->rightY : 0;
                default:
                    return 0;
            }
        case RETRO_DEVICE_POINTER:
            if (index) {
                return 0;
            }
            switch (id) {
                case RETRO_DEVICE_ID_POINTER_X:
                    return input->pointerX;
                case RETRO_DEVICE_ID_POINTER_Y:
                    return input->pointerY;
                case RETRO_DEVICE_ID_POINTER_COUNT:
                case RETRO_DEVICE_ID_POINTER_PRESSED:
                    return input->pointerDown;
                default:
                    return 0;
            }
        default:
            return 0;
    }
}

bool rb_input_set_sensor_state(struct RBInput *input, unsigned port, enum retro_sensor_action action) {
    if (!input->motionSupported || port != 0) return false;
    switch (action) {
        case RETRO_SENSOR_ACCELEROMETER_ENABLE:
        case RETRO_SENSOR_ACCELEROMETER_DISABLE:
            input->accelerometerEnabled = action == RETRO_SENSOR_ACCELEROMETER_ENABLE;
            return true;
        case RETRO_SENSOR_GYROSCOPE_ENABLE:
        case RETRO_SENSOR_GYROSCOPE_DISABLE:
            input->gyroscopeEnabled = action == RETRO_SENSOR_GYROSCOPE_ENABLE;
            return true;
        default:
            return false;
    }
}

float rb_input_read_sensor(const struct RBInput *input, unsigned port, unsigned id) {
    if (!input->motionSupported || port != 0 || id > RETRO_SENSOR_GYROSCOPE_Z) return 0;
    const bool enabled = id <= RETRO_SENSOR_ACCELEROMETER_Z ? input->accelerometerEnabled : input->gyroscopeEnabled;
    return enabled ? input->motion[id] : 0;
}

bool rb_input_set_motion(struct RBInput *input, RB3DSMotion motion) {
    if (!isfinite(motion.accelerationX) || !isfinite(motion.accelerationY) || !isfinite(motion.accelerationZ) ||
        !isfinite(motion.angularX) || !isfinite(motion.angularY) || !isfinite(motion.angularZ)) return false;
    input->motion[RETRO_SENSOR_ACCELEROMETER_X] = motion.accelerationX;
    input->motion[RETRO_SENSOR_ACCELEROMETER_Y] = motion.accelerationY;
    input->motion[RETRO_SENSOR_ACCELEROMETER_Z] = motion.accelerationZ;
    input->motion[RETRO_SENSOR_GYROSCOPE_X] = motion.angularX;
    input->motion[RETRO_SENSOR_GYROSCOPE_Y] = motion.angularY;
    input->motion[RETRO_SENSOR_GYROSCOPE_Z] = motion.angularZ;
    return true;
}

void RETRO_CALLCONV rb_input_poll(void) {}

int16_t RETRO_CALLCONV rb_input_state(unsigned port, unsigned device, unsigned index, unsigned id) {
    const RBSession *session = rb_session_calling();
    if (!session) return 0;
    return rb_input_read(&session->input, port, device, index, id, session->environment.link != RB_LINK_NONE,
                         rb_mic_input_active(&session->microphone));
}

void rb_set_input(RBSession *session, uint16_t buttons, int16_t pointerX, int16_t pointerY, bool pointerDown) {
    if (session) rb_input_set_primary(&session->input, buttons, pointerX, pointerY, pointerDown);
}

void rb_set_second_input(RBSession *session, uint16_t buttons) {
    if (session && session->environment.link != RB_LINK_NONE) rb_input_set_second(&session->input, buttons);
}

void rb_set_analog(RBSession *session, int16_t leftX, int16_t leftY, int16_t rightX, int16_t rightY) {
    if (session) rb_input_set_analog(&session->input, leftX, leftY, rightX, rightY);
}
