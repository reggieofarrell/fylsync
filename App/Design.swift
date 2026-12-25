import SwiftUI
import AppKit

extension Color {
    init(fylsyncLight light: Int, dark: Int) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
    static let canvas = Color(fylsyncLight: 0xF7F8FB, dark: 0x1C1D20)
    static let panel = Color(fylsyncLight: 0xFFFFFF, dark: 0x27282D)
    static let inkBlue = Color(fylsyncLight: 0x265AD6, dark: 0x8DAFFF)
    static let iris = Color(fylsyncLight: 0x7441C3, dark: 0xC0A0FF)
    static let pine = Color(fylsyncLight: 0x077861, dark: 0x61D8B2)
    static let ochre = Color(fylsyncLight: 0xA95400, dark: 0xFFB866)
    static let danger = Color(fylsyncLight: 0xC9313B, dark: 0xFF8387)
    static let hairline = Color.primary.opacity(0.105)
    static let fylsyncBlue = Color(red: 0.195, green: 0.37, blue: 0.877)
}

struct FylSyncMark: View {
    var size: CGFloat = 32
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.245, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.357, green: 0.553, blue: 1),
                                          Color(red: 0.204, green: 0.286, blue: 0.835)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: size * 0.55, weight: .bold, design: .rounded))
                .foregroundStyle(.white))
            .frame(width: size, height: size)
            .shadow(color: Color.fylsyncBlue.opacity(0.17), radius: 3, y: 2)
            .accessibilityHidden(true)
    }
}

struct FylSyncButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 15)
            .frame(height: 34)
            .background(shape.fill(prominent ? Color.fylsyncBlue : Color.panel)
                .shadow(color: Color.black.opacity(0.055), radius: 2, y: 1))
            .overlay(shape.strokeBorder(Color.hairline, lineWidth: 1))
            .overlay(shape.fill(.black.opacity(configuration.isPressed ? 0.1 : 0)))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(shape)
    }
}

extension View {
    func fylsyncPanel(radius: CGFloat = 13) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(shape.fill(Color.panel)
            .shadow(color: .black.opacity(0.028), radius: 4, y: 2))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.hairline, lineWidth: 1))
    }
}

struct FileGlyph: View {
    let name: String
    private var style: (String, Color) {
        switch (name as NSString).pathExtension.lowercased() {
        case "als", "alc", "adg", "adv", "amxd": return ("slider.vertical.3", .iris)
        case "wav", "aiff", "aif", "mp3", "flac", "m4a", "ogg", "caf": return ("waveform", .inkBlue)
        case "mid", "midi": return ("pianokeys", .pine)
        case "jpg", "jpeg", "bmp", "png", "tif", "tiff", "heic": return ("photo", .ochre)
        default: return ("doc", .secondary)
        }
    }
    var body: some View {
        Image(systemName: style.0).font(.system(size: 14, weight: .medium))
            .foregroundStyle(style.1)
            .frame(width: 30, height: 32)
            .background(style.1.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}

struct SetupIllustration: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Color.iris.opacity(0.12))
                .overlay(Image(systemName: "cloud.fill").foregroundStyle(Color.iris))
                .frame(width: 64, height: 64).rotationEffect(.degrees(9)).offset(x: 43)
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Color.inkBlue.opacity(0.12))
                .overlay(Image(systemName: "folder.fill").foregroundStyle(Color.inkBlue))
                .frame(width: 64, height: 64).rotationEffect(.degrees(-9)).offset(x: -43)
            FylSyncMark(size: 42)
        }
        .font(.system(size: 29, weight: .medium))
        .frame(width: 175, height: 82).accessibilityHidden(true)
    }
}
