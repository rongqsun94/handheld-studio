import AppKit
import ModernPlatforms
import SwiftUI

enum SwitchMotionMode: Hashable {
    case controller(EdenMotionSettings.Controller)
    case supportPlay

    static let choices = EdenMotionSettings.Controller.allCases.map(Self.controller) + [.supportPlay]

    var controller: EdenMotionSettings.Controller? {
        if case .controller(let controller) = self { return controller }
        return nil
    }

    var title: String {
        switch self {
        case .controller(.joyConLeft): "左 Joy-Con（电视模式）"
        case .controller(.joyConRight): "右 Joy-Con（电视模式）"
        case .controller(.handheld): "掌机模式"
        case .controller(.pokeBallPlus): "虚拟 Poké Ball Plus（电视模式）"
        case .supportPlay: "双 Joy-Con（同屏双人）"
        }
    }
}

@MainActor
final class SwitchMotionSession: NSObject, ObservableObject, NSWindowDelegate {
    typealias Pad = SwitchMotionServer.Pad

    @Published private(set) var activeMode: SwitchMotionMode?
    @Published private var connectedPads: Set<Pad> = []
    @Published private var aimPositions: [Pad: CGPoint] = [:]

    private var server: SwitchMotionServer?
    private var monitor: Task<Void, Never>?
    private var panel: NSPanel?

    var isActive: Bool { activeMode != nil }
    var supportsSecondPlayer: Bool { activeMode == .supportPlay }

    func start(mode: SwitchMotionMode, launch: (EdenMotionSettings) async throws -> Void) async throws {
        guard server == nil else { throw ModernLaunchError.emulatorAlreadyRunning(.eden) }
        let server = try SwitchMotionServer(supportPlay: mode == .supportPlay)
        self.server = server
        let settings = if let controller = mode.controller {
            EdenMotionSettings(port: server.port, controller: controller)
        } else {
            EdenMotionSettings.supportPlay(port: server.port)
        }
        do {
            try await launch(settings)
        } catch {
            if self.server === server { close() }
            throw error
        }
        guard self.server === server else { return }
        activeMode = mode
        refreshConnections(server)
        showPanel()
        monitor = Task { [weak self, weak server] in
            while true {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, let server else { return }
                guard ModernLauncher.edenMotionIsRunning else {
                    self.close()
                    return
                }
                self.refreshConnections(server)
            }
        }
    }

    func showPanel() {
        guard isActive else { return }
        if let panel {
            panel.orderFrontRegardless()
            return
        }
        let size = panelSize
        let newPanel = SwitchMotionPanelWindow(contentRect: NSRect(origin: .zero, size: size),
                                               styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                                               backing: .buffered, defer: false)
        newPanel.title = "Switch 体感控制"
        newPanel.isFloatingPanel = true
        newPanel.hidesOnDeactivate = false
        newPanel.isReleasedWhenClosed = false
        newPanel.delegate = self
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.appearance = NSAppearance(named: .darkAqua)
        newPanel.contentView = NSHostingView(rootView: SwitchMotionPanel(session: self))
        if let screen = NSScreen.main?.visibleFrame {
            let size = newPanel.frame.size
            newPanel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 24, y: screen.minY + 34))
        }
        panel = newPanel
        newPanel.orderFrontRegardless()
    }

    var panelSize: NSSize {
        supportsSecondPlayer ? NSSize(width: 528, height: 318) : NSSize(width: 278, height: 262)
    }

    func isConnected(_ pad: Pad) -> Bool { connectedPads.contains(pad) }

    func aimPosition(_ pad: Pad) -> CGPoint { aimPositions[pad, default: .zero] }

    func aim(at normalized: CGPoint, pad: Pad) {
        aimPositions[pad] = normalized
        server?.aim(horizontal: normalized.x, vertical: normalized.y, pad: pad)
    }

    func swing(_ pad: Pad) { server?.swing(pad: pad) }

    func swingTogether() { server?.swingTogether() }

    func reset(_ pad: Pad) {
        aimPositions[pad] = .zero
        server?.reset(pad: pad)
    }

    func windowWillClose(_ notification: Notification) {
        for pad in pads { reset(pad) }
    }

    func close() {
        monitor?.cancel()
        monitor = nil
        server?.stop()
        server = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        aimPositions.removeAll()
        activeMode = nil
        connectedPads.removeAll()
    }

    private var pads: [Pad] { supportsSecondPlayer ? [.primary, .support] : [.primary] }

    private func refreshConnections(_ server: SwitchMotionServer) {
        let current = Set(pads.filter { server.isConnected(for: $0) })
        if current != connectedPads { connectedPads = current }
    }
}

private final class SwitchMotionPanelWindow: NSPanel {
    // The mouse panel and the emulator's keyboard must remain usable at the same time.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct SwitchMotionPanel: View {
    @ObservedObject var session: SwitchMotionSession

    var body: some View {
        Group {
            if session.supportsSecondPlayer {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 20) {
                        SwitchMotionControls(session: session, pad: .primary, heading: "玩家 1 · 左 Joy-Con",
                                             keys: "WASD 移动 · Q / E 肩键 · 1 / 2 SL / SR", tint: StudioTheme.orange)
                        SwitchMotionControls(session: session, pad: .support, heading: "玩家 2 · 右 Joy-Con",
                                             keys: "方向键移动 · L / K / I / J 动作键", tint: .teal)
                    }
                    HStack {
                        Spacer()
                        Button(action: session.swingTogether) { Label("一起挥动", systemImage: "arrow.up.forward") }
                            .buttonStyle(.bordered)
                            .disabled(!session.isConnected(.primary) || !session.isConnected(.support))
                    }
                }
            } else if session.activeMode == .controller(.pokeBallPlus) {
                SwitchMotionControls(session: session, pad: .primary, heading: "虚拟 Poké Ball Plus",
                                     keys: "WASD 摇杆 · X 摇杆按下 · Z 顶部键", tint: StudioTheme.orange)
            } else {
                SwitchMotionControls(session: session, pad: .primary, tint: StudioTheme.orange)
            }
        }
        .padding(16)
        .background(StudioTheme.background)
        .tint(StudioTheme.orange)
        .frame(width: session.panelSize.width, height: session.panelSize.height)
    }
}

private struct SwitchMotionControls: View {
    @ObservedObject var session: SwitchMotionSession
    let pad: SwitchMotionSession.Pad
    var heading: String?
    var keys: String?
    let tint: Color

    var body: some View {
        let connected = session.isConnected(pad)
        let status = connected ? "已连接 Eden" : "等待 Eden 连接"
        VStack(alignment: .leading, spacing: heading == nil ? 14 : 9) {
            if let heading {
                HStack {
                    Text(heading).font(.subheadline.weight(.semibold))
                    Spacer()
                    connectionIcon(connected).accessibilityLabel(status)
                }
            } else {
                Label { Text(status) } icon: { connectionIcon(connected) }
                    .font(.system(.subheadline, weight: .medium))
                    .foregroundStyle(connected ? Color.green : StudioTheme.secondary)
            }
            aimingPad
            HStack(spacing: 8) {
                Button { session.swing(pad) } label: { Label("向前挥动", systemImage: "arrow.up.right") }
                    .buttonStyle(.borderedProminent)
                    .disabled(!connected)
                    .accessibilityLabel(accessible("向前挥动"))
                Button("回正") { session.reset(pad) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(accessible("回正"))
                Spacer(minLength: 0)
            }
            .controlSize(.large)
            if let keys { Text(keys).font(.caption).foregroundStyle(StudioTheme.secondary).lineLimit(1) }
        }
        .tint(tint)
    }

    private func connectionIcon(_ connected: Bool) -> some View {
        Image(systemName: connected ? "checkmark.circle.fill" : "circle.dotted")
            .foregroundStyle(connected ? Color.green : StudioTheme.secondary)
    }

    private func accessible(_ action: String) -> String {
        heading.map { "\($0) \(action)" } ?? action
    }

    private var aimingPad: some View {
        let aim = session.aimPosition(pad)
        return GeometryReader { geometry in
            let size = geometry.size
            let radius = CGSize(width: size.width / 2 - 16, height: size.height / 2 - 15)
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(StudioTheme.panel)
                RoundedRectangle(cornerRadius: 12).strokeBorder(StudioTheme.line)
                Path { grid in
                    grid.move(to: CGPoint(x: 15, y: size.height / 2))
                    grid.addLine(to: CGPoint(x: size.width - 15, y: size.height / 2))
                    grid.move(to: CGPoint(x: size.width / 2, y: 15))
                    grid.addLine(to: CGPoint(x: size.width / 2, y: size.height - 15))
                }
                .stroke(StudioTheme.line, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                Image(systemName: "scope")
                    .foregroundStyle(tint)
                    .font(.system(size: 22, weight: .medium))
                    .position(x: size.width / 2 + radius.width * aim.x,
                              y: size.height / 2 + radius.height * aim.y)
                Text("拖动瞄准")
                    .font(.caption)
                    .foregroundStyle(StudioTheme.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard radius.width > 0, radius.height > 0 else { return }
                let horizontal = (value.location.x - size.width / 2) / radius.width
                let vertical = (value.location.y - size.height / 2) / radius.height
                session.aim(at: CGPoint(x: max(-1, min(1, horizontal)), y: max(-1, min(1, vertical))), pad: pad)
            })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessible("拖动瞄准"))
        .accessibilityValue("水平 \(Int(aim.x * 100))%，垂直 \(Int(aim.y * 100))%")
        .accessibilityAction(named: "向上") { adjust(x: 0, y: -0.25) }
        .accessibilityAction(named: "向下") { adjust(x: 0, y: 0.25) }
        .accessibilityAction(named: "向左") { adjust(x: -0.25, y: 0) }
        .accessibilityAction(named: "向右") { adjust(x: 0.25, y: 0) }
    }

    private func adjust(x: CGFloat, y: CGFloat) {
        let aim = session.aimPosition(pad)
        session.aim(at: CGPoint(x: max(-1, min(1, aim.x + x)), y: max(-1, min(1, aim.y + y))), pad: pad)
    }
}
