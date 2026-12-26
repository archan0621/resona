import AppKit
import SwiftUI

/// Stable project identifiers independent of display names, appearance and system accent.
enum TrackColor: String, Codable, CaseIterable, Sendable {
    case red, coral, orange, gold, lime, green, mint, teal, cyan, blue, indigo, violet, purple, pink

    var title: String { rawValue.capitalized }

    private var rgb: UInt32 {
        switch self {
        case .red:    0xFF6262
        case .coral:  0xFF866B
        case .orange: 0xFFA33B
        case .gold:   0xFFCD45
        case .lime:   0xA4D956
        case .green:  0x48D479
        case .mint:   0x52E4AC
        case .teal:   0x2BC3BD
        case .cyan:   0x63D6F4
        case .blue:   0x4B9EFF
        case .indigo: 0x8291FF
        case .violet: 0xAE86FA
        case .purple: 0xD77AF1
        case .pink:   0xFA77AD
        }
    }

    private var redValue: Double { Double(rgb >> 16) / 255 }
    private var greenValue: Double { Double((rgb >> 8) & 255) / 255 }
    private var blueValue: Double { Double(rgb & 255) / 255 }

    var color: Color { Color(.sRGB, red: redValue, green: greenValue, blue: blueValue) }

    // AppKit menu items can strip a SwiftUI label's foreground style. Supply
    // a non-template image so each choice keeps its color in a native menu.
    @MainActor private static let swatches: [Self: NSImage] = Dictionary(uniqueKeysWithValues: allCases.map { tag in
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            NSColor(srgbRed: tag.redValue, green: tag.greenValue, blue: tag.blueValue, alpha: 1).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return (tag, image)
    })

    @MainActor var swatch: Image { Image(nsImage: Self.swatches[self]!) }
}

struct TrackColorMenu: View {
    private let title: String
    private let selected: TrackColor?
    private let mixed: Bool
    private let apply: (TrackColor?) -> Void

    init(value: Binding<TrackColor?>) {
        self.init(title: "Track Color", selected: value.wrappedValue) { value.wrappedValue = $0 }
    }

    init(title: String, selected: TrackColor?, mixed: Bool = false, apply: @escaping (TrackColor?) -> Void) {
        self.title = title
        self.selected = selected
        self.mixed = mixed
        self.apply = apply
    }

    var body: some View {
        Menu {
            item(nil)
            Divider()
            ForEach(TrackColor.allCases, id: \.self) { item($0) }
        } label: {
            Label(title, systemImage: "paintpalette")
        }
        .accessibilityValue(mixed ? "Mixed" : selected?.title ?? "Default")
    }

    private func item(_ choice: TrackColor?) -> some View {
        Toggle(isOn: Binding(get: { !mixed && selected == choice }, set: { enabled in
            if enabled { apply(choice) }
        })) {
            Label {
                Text(choice?.title ?? "Default")
            } icon: {
                choice?.swatch ?? Image(systemName: "circle.dashed")
            }
        }
    }
}
