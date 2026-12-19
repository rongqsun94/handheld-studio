import RetroBridge
import SwiftUI

enum ThreeDSStereoMode: String, CaseIterable, Identifiable {
    case off = "2D"
    case anaglyph = "红青 3D"
    case sideBySide = "左右双幅"

    var id: Self { self }

    static var controlTitle: LocalizedStringResource {
        .init("player.stereo.title", defaultValue: "立体 3D", table: "RuntimeAlerts", bundle: .main)
    }

    var title: LocalizedStringResource {
        switch self {
        case .off: .init("player.stereo.mode.off", defaultValue: "2D", table: "RuntimeAlerts", bundle: .main)
        case .anaglyph: .init("player.stereo.mode.anaglyph", defaultValue: "红青 3D", table: "RuntimeAlerts", bundle: .main)
        case .sideBySide: .init("player.stereo.mode.sideBySide", defaultValue: "左右双幅", table: "RuntimeAlerts", bundle: .main)
        }
    }

    var tooltip: LocalizedStringResource {
        .init("player.stereo.tooltip", defaultValue: "切换立体显示 · \(String(localized: title))",
              table: "RuntimeAlerts", bundle: .main)
    }

    var coreMode: RB3DSStereoMode {
        switch self {
        case .off: RB_3DS_STEREO_OFF
        case .anaglyph: RB_3DS_STEREO_ANAGLYPH
        case .sideBySide: RB_3DS_STEREO_SIDE_BY_SIDE
        }
    }
}

struct ThreeDSStereoSettings: Equatable {
    var mode: ThreeDSStereoMode = .off
    var depth = 50
}

@MainActor
struct ThreeDSStereoView: View {
    @ObservedObject var runtime: Runtime
    private static let depthTitle = LocalizedStringResource(
        "player.stereo.depth", defaultValue: "立体深度", table: "RuntimeAlerts", bundle: .main)

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Picker(selection: Binding(
                get: { runtime.threeDSStereo.mode },
                set: { runtime.setThreeDSStereo(ThreeDSStereoSettings(mode: $0, depth: runtime.threeDSStereo.depth)) }
            )) {
                ForEach(ThreeDSStereoMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            } label: {
                Text(LocalizedStringResource("player.stereo.mode", defaultValue: "立体显示方式",
                                             table: "RuntimeAlerts", bundle: .main))
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(Self.depthTitle)
                    Spacer()
                    Text("\(runtime.threeDSStereo.depth)%").monospacedDigit()
                }
                .font(.subheadline)
                Slider(value: Binding(
                    get: { Double(runtime.threeDSStereo.depth) },
                    set: { runtime.setThreeDSStereo(ThreeDSStereoSettings(mode: runtime.threeDSStereo.mode, depth: Int($0))) }
                ), in: 0...100, step: 10) {
                    Text(Self.depthTitle)
                }
                .labelsHidden()
            }
            .disabled(runtime.threeDSStereo.mode == .off)

            Text(note).font(.caption).foregroundStyle(.secondary)
            if runtime.paused {
                Text(LocalizedStringResource("player.stereo.resume", defaultValue: "继续游戏后应用设置。",
                                             table: "RuntimeAlerts", bundle: .main))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 280)
    }

    private var note: LocalizedStringResource {
        switch runtime.threeDSStereo.mode {
        case .off:
            .init("player.stereo.note.off", defaultValue: "在游戏支持立体显示的场景中生效。",
                  table: "RuntimeAlerts", bundle: .main)
        case .anaglyph:
            .init("player.stereo.note.anaglyph", defaultValue: "戴红青眼镜观看上屏，红色镜片在左眼。",
                  table: "RuntimeAlerts", bundle: .main)
        case .sideBySide:
            .init("player.stereo.note.sideBySide", defaultValue: "上屏并排显示左右眼画面，下屏仍可点击。",
                  table: "RuntimeAlerts", bundle: .main)
        }
    }
}
