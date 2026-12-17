#include <cstdio>
#include <initializer_list>

#include "input_common/drivers/touch_screen.h"

namespace {

constexpr PadIdentifier touchscreen_pad{};

struct Point {
    std::size_t id;
    float x;
    float y;
};

void touch_update(InputCommon::TouchScreen& screen, std::initializer_list<Point> points) {
    // Match GRenderWindow::TouchUpdateEvent after Qt maps the positions.
    screen.ClearActiveFlag();
    for (const auto& point : points) {
        screen.TouchMoved(point.x, point.y, point.id);
    }
    screen.ReleaseInactiveTouch();
}

bool has_contact(const InputCommon::TouchScreen& screen, int slot, float x, float y) {
    return screen.GetButton(touchscreen_pad, slot) &&
           screen.GetAxis(touchscreen_pad, slot * 2) == x &&
           screen.GetAxis(touchscreen_pad, slot * 2 + 1) == y;
}

bool has_released(const InputCommon::TouchScreen& screen, int slot) {
    return !screen.GetButton(touchscreen_pad, slot) &&
           screen.GetAxis(touchscreen_pad, slot * 2) == 0 &&
           screen.GetAxis(touchscreen_pad, slot * 2 + 1) == 0;
}

} // namespace

int main() {
    unsigned failures = 0;
    const auto verify = [&failures](const char* message, bool passed) {
        std::printf("%s %s\n", passed ? "PASS" : "FAIL", message);
        failures += !passed;
    };

    InputCommon::TouchScreen screen{"touch"};
    screen.TouchPressed(0.25f, 0.25f, 0);
    verify("finger 0 activates and writes both axes", has_contact(screen, 0, 0.25f, 0.25f));
    touch_update(screen, {{0, 0.375f, 0.625f}});
    verify("finger 0 stays active after a drag update", has_contact(screen, 0, 0.375f, 0.625f));
    touch_update(screen, {{0, 0.375f, 0.625f}});
    verify("finger 0 stays active during a stationary update",
           has_contact(screen, 0, 0.375f, 0.625f));

    touch_update(screen, {{0, 0.5f, 0.75f}, {7, 0.125f, 0.875f}});
    verify("both fingers stay active during a two-finger update",
           has_contact(screen, 0, 0.5f, 0.75f) && has_contact(screen, 1, 0.125f, 0.875f));
    touch_update(screen, {{0, 0.625f, 0.875f}});
    verify("missing finger 7 releases while finger 0 stays active",
           has_contact(screen, 0, 0.625f, 0.875f) && has_released(screen, 1));
    touch_update(screen, {});
    verify("finger 0 releases when absent from an update", has_released(screen, 0));

    screen.TouchPressed(0.5f, 0.5f, 4);
    touch_update(screen, {{4, 0.75f, 0.25f}});
    verify("nonzero finger tracks normally", has_contact(screen, 0, 0.75f, 0.25f));
    screen.ReleaseAllTouch();
    verify("touch end resets the contact and both axes", has_released(screen, 0));
    return failures == 0 ? 0 : 1;
}
