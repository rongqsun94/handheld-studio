#ifndef RETRO_INPUT_H
#define RETRO_INPUT_H

#include "RetroBridge.h"
#include "vendor/libretro.h"

struct RBInput {
    uint16_t buttons;
    uint16_t secondButtons;
    int16_t leftX;
    int16_t leftY;
    int16_t rightX;
    int16_t rightY;
    int16_t pointerX;
    int16_t pointerY;
    bool pointerDown;
    bool motionSupported;
    bool accelerometerEnabled;
    bool gyroscopeEnabled;
    float motion[RETRO_SENSOR_GYROSCOPE_Z + 1];
};

void rb_input_initialize_motion(struct RBInput *input, bool supported);
int16_t rb_input_read(const struct RBInput *input, unsigned port, unsigned device, unsigned index,
                      unsigned id, bool linked, bool microphoneButton);
void rb_input_set_primary(struct RBInput *input, uint16_t buttons, int16_t pointerX, int16_t pointerY, bool pointerDown);
void rb_input_set_second(struct RBInput *input, uint16_t buttons);
void rb_input_set_analog(struct RBInput *input, int16_t leftX, int16_t leftY, int16_t rightX, int16_t rightY);
bool rb_input_set_sensor_state(struct RBInput *input, unsigned port, enum retro_sensor_action action);
float rb_input_read_sensor(const struct RBInput *input, unsigned port, unsigned id);
bool rb_input_set_motion(struct RBInput *input, RB3DSMotion motion);

__attribute__((visibility("hidden"))) void RETRO_CALLCONV rb_input_poll(void);
__attribute__((visibility("hidden"))) int16_t RETRO_CALLCONV rb_input_state(unsigned port, unsigned device,
    unsigned index, unsigned id);

#endif
