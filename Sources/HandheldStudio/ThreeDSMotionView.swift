import SwiftUI

@MainActor
struct ThreeDSMotionView: View {
    @ObservedObject var runtime: Runtime
    @GestureState private var drag = CGPoint.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("3DS 体感").font(.headline)
            Text("拖动以瞄准，松开后停止转动。")
                .foregroundStyle(StudioTheme.secondary)
            pad
                .frame(height: 132)
            HStack {
                Toggle("倒置主机", isOn: Binding(get: { runtime.threeDSInverted }, set: { runtime.setThreeDSInverted($0) }))
                    .toggleStyle(.checkbox)
                Spacer()
                Button("回正") {
                    runtime.setThreeDSAim(.zero)
                    runtime.setThreeDSInverted(false)
                }
            }
        }
        .font(.callout)
        .padding(16)
        .frame(width: 282)
        .onDisappear { runtime.setThreeDSAim(.zero) }
    }

    private var pad: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let travel = CGSize(width: center.x - 16, height: center.y - 16)
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(StudioTheme.panel)
                RoundedRectangle(cornerRadius: 9).strokeBorder(StudioTheme.line)
                Path { axes in
                    axes.move(to: CGPoint(x: 16, y: center.y))
                    axes.addLine(to: CGPoint(x: size.width - 16, y: center.y))
                    axes.move(to: CGPoint(x: center.x, y: 16))
                    axes.addLine(to: CGPoint(x: center.x, y: size.height - 16))
                }
                .stroke(StudioTheme.line, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                Image(systemName: "scope")
                    .foregroundStyle(StudioTheme.orange)
                    .font(.title3)
                    .position(x: center.x + runtime.threeDSAim.x * travel.width,
                              y: center.y + runtime.threeDSAim.y * travel.height)
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($drag) { event, position, _ in
                    position = CGPoint(x: (event.location.x - center.x) / travel.width,
                                       y: (event.location.y - center.y) / travel.height)
                })
            .onChange(of: drag) { _, position in runtime.setThreeDSAim(position) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("3DS 体感瞄准区")
            .accessibilityHint("在区域内拖动以调整方向，松开后停止转动")
        }
    }
}
