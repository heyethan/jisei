import SwiftUI

/// Dock icon styles (renders of Jisei.icon in each macOS 26 appearance, Apps/Jisei/IconStyles/*.png).
/// macOS picks the Finder/Launchpad style system-wide; an app can only set its own Dock icon while it runs.
enum IconStyle: String, CaseIterable, Identifiable {
    case automatic = "", Default, Dark, TintedLight, TintedDark, ClearLight, ClearDark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .Default: "Graphite"
        case .Dark: "Dark"
        case .TintedLight: "Tinted"
        case .TintedDark: "Tinted Dark"
        case .ClearLight: "Clear"
        case .ClearDark: "Clear Dark"
        }
    }
    /// The render for this style; Automatic previews as the graphite default.
    var preview: NSImage? { (self == .automatic ? IconStyle.Default : self).file.flatMap(NSImage.init(contentsOf:)) }
    private var file: URL? {
        Bundle.main.url(forResource: rawValue, withExtension: "png", subdirectory: "IconStyles")
            ?? Bundle.main.url(forResource: rawValue, withExtension: "png")
    }
    static let key = "dockIconStyle"
    /// Automatic sets nil, which restores the system icon (follows System Settings > Appearance > Icon & widget style).
    @MainActor static func apply(_ s: IconStyle) { NSApp.applicationIconImage = s == .automatic ? nil : s.file.flatMap(NSImage.init(contentsOf:)) }
    @MainActor static func applySaved() { apply(IconStyle(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .automatic) }
}

struct SettingsView: View {
    @AppStorage(IconStyle.key) private var style = IconStyle.automatic.rawValue
    @Environment(\.accessibilityReduceMotion) private var rm

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Dock icon").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 16), count: 4), alignment: .leading, spacing: 16) {
                ForEach(IconStyle.allCases) { s in
                    let on = style == s.rawValue
                    Button { style = s.rawValue } label: {
                        VStack(spacing: 8) {
                            Group {
                                if let img = s.preview { Image(nsImage: img).resizable().interpolation(.high) } else { Color.clear }
                            }
                            .frame(width: 72, height: 72)
                            .overlay(alignment: .bottomTrailing) {
                                if s == .automatic {
                                    Image(systemName: "circle.lefthalf.filled").font(.caption).padding(4).background(.thinMaterial, in: Circle())
                                }
                            }
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 20).strokeBorder(on ? Color(hex: 0xE11D48) : .clear, lineWidth: 2))
                            .scaleEffect(on && !rm ? 1.04 : 1)
                            .animation(rm ? nil : M.snappy, value: on)
                            Text(s.title).font(.callout).foregroundStyle(on ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(s.title) icon")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Text("Changes Jisei's icon in the Dock while it runs. Finder and Launchpad follow System Settings › Appearance › Icon & widget style.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 480)
        .onChange(of: style) { IconStyle.applySaved() }
    }
}
