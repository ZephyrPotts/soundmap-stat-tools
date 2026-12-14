// Soundmap Stat Tools — UIBlocks.swift
import SwiftUI
import AppKit
import ScreenCaptureKit
import Vision
import ApplicationServices
import CoreMedia
import VideoToolbox
import UniformTypeIdentifiers
import WidgetKit
import UserNotifications
import Carbon
import Charts
import CryptoKit

// MARK: - UI building blocks (contrast-aware)

extension View {
    /// Secondary text that becomes full-strength when "Increase contrast" is on.
    func subtle() -> some View { modifier(Subtle()) }
}

struct Subtle: ViewModifier {
    @Environment(\.colorSchemeContrast) var contrast
    func body(content: Content) -> some View {
        content.foregroundStyle(contrast == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
    }
}

extension Color {
    /// Keeps game colours legible: darkens light colours on light backgrounds, brightens dark ones with high contrast.
    func readable(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> Color {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return self }
        let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        if scheme == .light {
            let k: CGFloat = contrast == .increased ? 0.6 : (lum > 0.55 ? 0.45 : 0.15)
            return Color(red: r * (1 - k), green: g * (1 - k), blue: b * (1 - k))
        }
        if contrast == .increased && lum < 0.6 {
            return Color(red: r + (1 - r) * 0.4, green: g + (1 - g) * 0.4, blue: b + (1 - b) * 0.4)
        }
        return self
    }
}

struct Card<Content: View>: View {
    var title: String? = nil
    var icon: String? = nil
    var tint: Color = .accentColor
    @ViewBuilder var content: Content
    @Environment(\.colorSchemeContrast) var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 8) {
                    IconTile(icon: icon ?? "circle", color: tint, size: 22)
                    Text(LocalizedStringKey(title)).font(.headline)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(tint: tint)
    }
}

/// Small rounded icon square — the one place a gradient is used.
/// A round glass button with just a symbol (its name shows on hover and to VoiceOver), like a toolbar button.
struct RoundIconButton: View {
    let icon: String
    let label: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(hover ? 0.16 : 0.09)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct IconTile: View {
    let icon: String
    let color: Color
    var size: CGFloat = 28
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        let c = color.readable(scheme, contrast)
        if icon == "coin" { CoinView(size: size) } else {
        Image(systemName: icon).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [c, c.opacity(0.72)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
        }
    }
}

/// Flat surface used by every card.
struct Surface: ViewModifier {
    var radius: CGFloat = 20
    var tint: Color? = nil
    @Environment(\.colorSchemeContrast) var contrast
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: max(radius, 18), style: .continuous)
        content
            .glassEffect(.regular.tint((tint ?? .black).opacity(tint == nil ? 0.18 : 0.12)), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(contrast == .increased ? 0.5 : 0.06), lineWidth: contrast == .increased ? 1.5 : 1))
    }
}
extension View {
    func surface(_ radius: CGFloat = 12, tint: Color? = nil) -> some View { modifier(Surface(radius: radius, tint: tint)) }
}

/// Game-style chip: tinted capsule with coloured text.
struct Chip: View {
    let text: String
    let color: Color
    var count: Int? = nil
    var icon = "music.note"
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        let fg = color.readable(scheme, contrast)
        HStack(spacing: 5) {
            Image(systemName: icon).font(.caption)
            Text(text).fontWeight(.semibold)
            if let count { Text("\(count)").monospacedDigit().foregroundStyle(.primary) }
        }
        .font(.callout)
        .foregroundStyle(fg)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(color.opacity(contrast == .increased ? 0.3 : 0.16), in: Capsule())
        .overlay(Capsule().strokeBorder(fg.opacity(contrast == .increased ? 0.9 : 0.35), lineWidth: contrast == .increased ? 1.5 : 1))
        .accessibilityElement(children: .combine)
    }
}

struct StatTile: View {
    let label: String
    let value: String
    let icon: String
    let color: Color
    var sub: String? = nil
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                IconTile(icon: icon, color: color)
                Text(LocalizedStringKey(label)).font(.subheadline.weight(.medium)).subtle()
            }
            Text(value).font(.system(.title, design: .rounded).weight(.bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(sub ?? " ").font(.caption).subtle().lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(tint: color)
        .accessibilityElement(children: .combine)
    }
}

/// Pulsing dot for "running".
struct StatusDot: View {
    let on: Bool
    var paused = false
    @ObservedObject private var vis = AppVisibility.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            if on && !paused {
                // A ring that grows and fades every 1.2 s — 15 frames a second, only while the window is on screen.
                TimelineView(.animation(minimumInterval: 1 / 15, paused: !vis.visible || reduceMotion)) { tl in
                    let k = reduceMotion ? 0.5 : tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
                    Circle().fill(Color.green.opacity(0.35)).frame(width: 16, height: 16)
                        .scaleEffect(0.8 + 0.6 * k).opacity(1 - k)
                }
            }
            Circle().fill(paused ? Theme.pause : on ? Color.green : Color.secondary).frame(width: 9, height: 9)
        }
        .frame(width: 16, height: 16)
    }
}
