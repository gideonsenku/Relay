//
//  AppIconView.swift
//  RelayMac
//
//  App and subscription icons at iOS proportions: a continuous rounded square
//  with a 22.5% corner radius, at the sizes the design uses (18 sidebar, 32
//  list, 64 header). Apps without a usable icon get a coloured tile with their
//  first character, coloured by id so it stays the same between launches.
//

import SDWebImageSwiftUI
import SwiftUI

struct AppIconView: View {
    let iconURL: URL?
    let title: String
    let seed: String
    var size: CGFloat = 32

    @State private var failed = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        Group {
            if let iconURL, !failed {
                // Icons stay still: an animated GIF would redraw the whole page every frame.
                WebImage(url: iconURL, options: [.decodeFirstFrameOnly], isAnimating: .constant(false)) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    tile
                }
                .onFailure { _ in failed = true }
            } else {
                tile
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    private var tile: some View {
        ZStack {
            Self.color(for: seed)
            LinearGradient(colors: [.white.opacity(0.2), .clear], startPoint: .top, endPoint: .center)
            Text(String(title.trimmingCharacters(in: .whitespaces).first ?? "?"))
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    /// Stable, mid-lightness colours that keep white text readable.
    static func color(for seed: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.85, green: 0.28, blue: 0.23), Color(red: 0.76, green: 0.25, blue: 0.05),
            Color(red: 0.79, green: 0.54, blue: 0.02), Color(red: 0.08, green: 0.50, blue: 0.24),
            Color(red: 0.06, green: 0.46, blue: 0.43), Color(red: 0.11, green: 0.44, blue: 0.88),
            Color(red: 0.23, green: 0.44, blue: 0.85), Color(red: 0.49, green: 0.23, blue: 0.93),
            Color(red: 0.86, green: 0.15, blue: 0.47), Color(red: 0.28, green: 0.33, blue: 0.41)
        ]
        var hash: UInt64 = 1469598103934665603
        for byte in seed.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

extension AppIconView {
    /// Icon for an app, following the light/dark icon preference in Settings.
    init(app: AppModel, size: CGFloat = 32, isDark: Bool) {
        self.init(iconURL: app.adaptiveIconURL(isDark: isDark), title: app.name, seed: app.id, size: size)
    }
}

/// Reads the icon appearance preference once for a subtree.
struct IconDarkness {
    static func isDark(colorScheme: ColorScheme) -> Bool {
        let raw = UserDefaults.standard.string(forKey: MacIconAppearance.userDefaultsKey) ?? MacIconAppearance.auto.rawValue
        return (MacIconAppearance(rawValue: raw) ?? .auto).isDark(systemIsDark: colorScheme == .dark)
    }
}
