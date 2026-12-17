import RetroBridge
import SwiftUI

enum ThreeDSStereoMode: String, CaseIterable, Identifiable {
    case off = "2D"
    case anaglyph = "红青 3D"
    case sideBySide = "左右双幅"

    var id: Self { self }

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

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Picker("立体显示方式", selection: Binding(
                get: { runtime.threeDSStereo.mode },
                set: { runtime.setThreeDSStereo(ThreeDSStereoSettings(mode: $0, depth: runtime.threeDSStereo.depth)) }
            )) {
                ForEach(ThreeDSStereoMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("立体深度")
                    Spacer()
                    Text("\(runtime.threeDSStereo.depth)%").monospacedDigit()
                }
                .font(.subheadline)
                Slider(value: Binding(
                    get: { Double(runtime.threeDSStereo.depth) },
                    set: { runtime.setThreeDSStereo(ThreeDSStereoSettings(mode: runtime.threeDSStereo.mode, depth: Int($0))) }
                ), in: 0...100, step: 10) {
                    Text("立体深度")
                }
                .labelsHidden()
            }
            .disabled(runtime.threeDSStereo.mode == .off)

            Text(note).font(.caption).foregroundStyle(.secondary)
            if runtime.paused {
                Text("继续游戏后应用设置。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 280)
    }

    private var note: String {
        switch runtime.threeDSStereo.mode {
        case .off: "在游戏支持立体显示的场景中生效。"
        case .anaglyph: "戴红青眼镜观看上屏，红色镜片在左眼。"
        case .sideBySide: "上屏并排显示左右眼画面，下屏仍可点击。"
        }
    }
}
