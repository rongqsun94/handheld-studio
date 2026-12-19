import ROMCatalog
import StudioCoreSupport
import SwiftUI
import UIKit

@MainActor
struct IPadTouchControls: View {
    let platform: ROMPlatform
    var compact = false
    let setButton: (RetroButton, Bool) -> Void

    var body: some View {
        HStack(alignment: compact ? .center : .bottom, spacing: 8) {
            directions
            Spacer(minLength: 4)
            VStack(spacing: 5) {
                gameKey("SELECT", .select, width: 65, height: 36)
                gameKey("START", .start, width: 65, height: 36)
            }
            Spacer(minLength: 4)
            actions
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("touchControls")
    }

    @ViewBuilder
    private var directions: some View {
        if compact {
            HStack(spacing: 8) {
                DirectionPad(setButton: setButton)
                if hasShoulders { shoulder("L", .l) }
            }
        } else {
            VStack(spacing: 8) {
                if hasShoulders { shoulder("L", .l) }
                DirectionPad(setButton: setButton)
            }
        }
    }

    private var actions: some View {
        let layout = compact ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
        return layout {
            if hasShoulders { shoulder("R", .r) }
            VStack(spacing: 8) {
                if platform == .nds {
                    HStack(spacing: 4) {
                        gameKey("Y", .y)
                        gameKey("X", .x)
                    }
                }
                HStack(spacing: 4) {
                    gameKey("B", .b)
                    gameKey("A", .a)
                }
            }
        }
    }

    private var hasShoulders: Bool { platform == .gba || platform == .nds }

    private func shoulder(_ title: String, _ button: RetroButton) -> some View {
        gameKey(title, button, width: compact ? 52 : 96, height: compact ? 44 : 36)
    }

    private func gameKey(_ title: String, _ button: RetroButton, width: CGFloat = 48, height: CGFloat = 48) -> some View {
        GameKey(title: title, width: width, height: height) { setButton(button, $0) }
    }
}

@MainActor
private struct GameKey: View {
    let title: String
    let width: CGFloat
    let height: CGFloat
    let onPress: (Bool) -> Void
    @State private var pressed = false

    var body: some View {
        Text(title)
            .font(.system(size: title.count > 1 ? 11 : 18, weight: .semibold, design: .monospaced))
            .foregroundStyle(pressed ? .black : .primary)
            .frame(width: width, height: height)
            .background(pressed ? IPadTheme.accent : IPadTheme.panel, in: Capsule())
            .overlay { Capsule().strokeBorder(IPadTheme.line) }
            .overlay {
                IPadTouchSurface { point in
                    let down = point != nil
                    guard pressed != down else { return }
                    pressed = down
                    onPress(down)
                }
                .accessibilityHidden(true)
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                onPress(true)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(100))
                    onPress(false)
                }
            }
            .onDisappear {
                if pressed { onPress(false) }
            }
    }
}

private struct Directions: OptionSet {
    let rawValue: UInt8
    static let up = Self(rawValue: 1 << 0)
    static let down = Self(rawValue: 1 << 1)
    static let left = Self(rawValue: 1 << 2)
    static let right = Self(rawValue: 1 << 3)

    init(rawValue: UInt8) { self.rawValue = rawValue }

    init(point: CGPoint?) {
        self = []
        guard let point else { return }
        let x = point.x - 0.5
        let y = point.y - 0.5
        let distance = hypot(x, y)
        guard distance > 0.12 else { return }
        if abs(x) / distance >= 0.46 { insert(x < 0 ? .left : .right) }
        if abs(y) / distance >= 0.46 { insert(y < 0 ? .up : .down) }
    }
}

@MainActor
private struct DirectionPad: View {
    let setButton: (RetroButton, Bool) -> Void
    @State private var pressed: Directions = []

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24).fill(IPadTheme.panel)
            RoundedRectangle(cornerRadius: 24).strokeBorder(IPadTheme.line)
            direction("chevron.up", .up).offset(y: -32)
            direction("chevron.down", .down).offset(y: 32)
            direction("chevron.left", .left).offset(x: -32)
            direction("chevron.right", .right).offset(x: 32)
            Circle().fill(IPadTheme.line).frame(width: 14, height: 14)
            IPadTouchSurface { point in
                update(Directions(point: point))
            }
        }
        .frame(width: 112, height: 112)
        .accessibilityElement()
        .accessibilityLabel(String(localized: "ipad.controls.directionPad", defaultValue: "方向键", table: "RuntimeAlerts"))
        .accessibilityAction(named: Text(String(localized: "ipad.controls.up", defaultValue: "上", table: "RuntimeAlerts"))) { tap(.up) }
        .accessibilityAction(named: Text(String(localized: "ipad.controls.down", defaultValue: "下", table: "RuntimeAlerts"))) { tap(.down) }
        .accessibilityAction(named: Text(String(localized: "ipad.controls.left", defaultValue: "左", table: "RuntimeAlerts"))) { tap(.left) }
        .accessibilityAction(named: Text(String(localized: "ipad.controls.right", defaultValue: "右", table: "RuntimeAlerts"))) { tap(.right) }
        .onDisappear { update([]) }
    }

    private func direction(_ icon: String, _ direction: Directions) -> some View {
        Image(systemName: icon)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(pressed.contains(direction) ? IPadTheme.accent : .secondary)
    }

    private func update(_ next: Directions) {
        guard pressed != next else { return }
        let buttons: [(Directions, RetroButton)] = [(.up, .up), (.down, .down), (.left, .left), (.right, .right)]
        for (direction, button) in buttons where pressed.contains(direction) != next.contains(direction) {
            setButton(button, next.contains(direction))
        }
        pressed = next
    }

    private func tap(_ direction: Directions) {
        update(direction)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            update([])
        }
    }
}

@MainActor
struct IPadTouchSurface: UIViewRepresentable {
    let track: (CGPoint?) -> Void

    func makeUIView(context: Context) -> TouchView {
        TouchView(track: track)
    }

    func updateUIView(_ view: TouchView, context: Context) {
        view.track = track
    }

    final class TouchView: UIView {
        var track: (CGPoint?) -> Void
        private weak var activeTouch: UITouch?

        init(track: @escaping (CGPoint?) -> Void) {
            self.track = track
            super.init(frame: .zero)
            backgroundColor = .clear
            isMultipleTouchEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is unavailable")
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard activeTouch == nil, let touch = touches.first else { return }
            activeTouch = touch
            update(touch)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = activeTouch, touches.contains(touch) else { return }
            update(touch)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            end(touches)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            end(touches)
        }

        private func update(_ touch: UITouch) {
            guard bounds.width > 0, bounds.height > 0 else { return }
            let point = touch.location(in: self)
            track(CGPoint(x: min(1, max(0, point.x / bounds.width)),
                          y: min(1, max(0, point.y / bounds.height))))
        }

        private func end(_ touches: Set<UITouch>) {
            guard let touch = activeTouch, touches.contains(touch) else { return }
            activeTouch = nil
            track(nil)
        }
    }
}
