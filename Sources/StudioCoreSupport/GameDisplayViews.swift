import CoreGraphics
import SwiftUI

/// Uses the running app's catalog while the filter's raw value remains a settings identifier.
public struct DisplayFilterPicker: View {
    public static var title: LocalizedStringResource {
        .init("player.displayFilter.title", defaultValue: "画面", table: "RuntimeAlerts", bundle: .main)
    }

    @Binding private var selection: DisplayFilter

    public init(selection: Binding<DisplayFilter>) {
        _selection = selection
    }

    public var body: some View {
        Picker(selection: $selection) {
            ForEach(DisplayFilter.allCases) { filter in
                Text(filter.title)
                    .tag(filter)
                    .accessibilityIdentifier(filter.title.key)
            }
        } label: {
            Text(Self.title)
        }
    }
}

private extension DisplayFilter {
    var title: LocalizedStringResource {
        switch self {
        case .sharp: .init("player.displayFilter.sharp", defaultValue: "原像素", table: "RuntimeAlerts", bundle: .main)
        case .smooth: .init("player.displayFilter.smooth", defaultValue: "平滑", table: "RuntimeAlerts", bundle: .main)
        case .lcd: .init("player.displayFilter.lcd", defaultValue: "LCD", table: "RuntimeAlerts", bundle: .main)
        }
    }
}

/// Applies the selected filter when a screen is presented as a CPU raster.
public struct FilteredGameImage: View {
    private let image: CGImage
    private let filter: DisplayFilter
    private let label: Text?

    public init(_ image: CGImage, filter: DisplayFilter, label: Text? = nil) {
        self.image = image
        self.filter = filter
        self.label = label
    }

    public var body: some View {
        let picture = label.map { Image(image, scale: 1, label: $0) } ?? Image(decorative: image, scale: 1)
        picture
            .interpolation(filter == .smooth ? .high : .none)
            .resizable()
            .overlay {
                if filter == .lcd {
                    Canvas { context, bounds in
                        let step = bounds.height / CGFloat(image.height)
                        guard step >= 2 else { return }
                        var scanlines = Path()
                        for line in 0..<image.height {
                            scanlines.addRect(CGRect(x: 0, y: CGFloat(line) * step, width: bounds.width, height: 0.65))
                        }
                        context.fill(scanlines, with: .color(.black.opacity(0.26)))
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}
