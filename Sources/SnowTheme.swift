// Soundmap Stat Tools — SnowTheme.swift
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

// MARK: - Snow theme (until January 1, 2027)

/// The holiday look: pixel snow on top of cards and buttons, a string of lights under the header and light snow
/// falling behind everything. On by default; switches itself off at midnight on January 1, 2027.
enum SnowTheme {
    static let ends: Date = {
        var c = DateComponents(); c.year = 2027; c.month = 1; c.day = 1
        return Calendar.current.date(from: c) ?? .distantPast
    }()
    static var inSeason: Bool { Date() < ends }
    static func on(_ setting: Bool) -> Bool { setting && inSeason }
}

/// Pixel snow lying on a top edge: uneven blocks, rounded off at the ends, with a cold blue shadow underneath.
struct SnowCap: View {
    var body: some View {
        Canvas { ctx, size in
            let px: CGFloat = 3
            let cols = Int(size.width / px)
            guard cols > 4 else { return }
            let x0 = ((size.width - CGFloat(cols) * px) / 2).rounded()
            var seed = UInt64(cols) &* 2654435761 &+ 7
            func rnd() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % 1000) }
            // Soft drifts: the height wanders by at most one pixel between runs of 3–9 columns.
            var heights: [Int] = []
            var h = 1
            while heights.count < cols {
                h = min(3, max(1, h + (rnd() % 3) - 1))
                heights += Array(repeating: h, count: 3 + rnd() % 7)
            }
            for i in 0..<cols { let edge = min(i, cols - 1 - i); if edge < 3 { heights[i] = min(heights[i], 1) } else if edge < 6 { heights[i] = min(heights[i], 2) } }
            // One solid shape (no seams between columns): runs of equal height become one block.
            var snow = Path()
            var i = 0
            while i < cols {
                var j = i
                while j + 1 < cols && heights[j + 1] == heights[i] { j += 1 }
                let hh = CGFloat(heights[i]) * px
                snow.addRect(CGRect(x: x0 + CGFloat(i) * px, y: size.height - px - hh, width: CGFloat(j - i + 1) * px + 0.5, height: hh + 0.5))
                i = j + 1
            }
            ctx.fill(snow, with: .color(.white))
            ctx.fill(Path(CGRect(x: x0, y: size.height - px, width: CGFloat(cols) * px, height: px)), with: .color(Color(red: 0.78, green: 0.86, blue: 1.0)))
        }
        .frame(height: 15)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A string of pixel Christmas lights on a dark wire, twinkling slowly (still with Reduce Motion on).
struct LightString: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var vis = AppVisibility.shared
    static let colors: [Color] = [Color(hex: "#FF4D5E"), Color(hex: "#C98A2E"), Color(hex: "#6EE07A"), Color(hex: "#5AA8FF"),
                                  Color(hex: "#C2304A"), Color(hex: "#FFC93C")]
    var body: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion || !vis.visible ? 3600 : 0.9)) { tl in
            let tick = reduceMotion ? 0 : Int(tl.date.timeIntervalSinceReferenceDate / 0.9)
            Canvas { ctx, size in
                let gap: CGFloat = 44, px: CGFloat = 2.5
                let n = max(2, Int(size.width / gap))
                let step = size.width / CGFloat(n)
                // The wire: a gentle sag between bulbs.
                var wire = Path()
                wire.move(to: CGPoint(x: 0, y: 3))
                for i in 0..<n {
                    let x0 = CGFloat(i) * step, x1 = x0 + step
                    wire.addQuadCurve(to: CGPoint(x: x1, y: 3), control: CGPoint(x: (x0 + x1) / 2, y: 9))
                }
                ctx.stroke(wire, with: .color(Color(hex: "#1F3A2A")), lineWidth: 1.5)
                for i in 0..<n {
                    let cx = CGFloat(i) * step + step / 2
                    let c = LightString.colors[i % LightString.colors.count]
                    let lit = (i * 7 + tick) % 5 != 0
                    let top = 6.0
                    // glow
                    if lit {
                        var g = ctx; g.addFilter(.blur(radius: 5))
                        g.fill(Path(ellipseIn: CGRect(x: cx - 7, y: top, width: 14, height: 14)), with: .color(c.opacity(0.55)))
                    }
                    // socket
                    ctx.fill(Path(CGRect(x: cx - px, y: top - px, width: px * 2, height: px)), with: .color(Color(hex: "#2C2C2C")))
                    // bulb: a little pixel heart-ish drop, 3 wide then 2 then 1
                    let body = lit ? c : c.opacity(0.35)
                    ctx.fill(Path(CGRect(x: cx - px * 1.5, y: top, width: px * 3, height: px * 2)), with: .color(body))
                    ctx.fill(Path(CGRect(x: cx - px, y: top + px * 2, width: px * 2, height: px)), with: .color(body))
                    ctx.fill(Path(CGRect(x: cx - px * 0.5, y: top + px * 3, width: px, height: px)), with: .color(body))
                    if lit { ctx.fill(Path(CGRect(x: cx - px, y: top + px * 0.5, width: px * 0.8, height: px * 0.8)), with: .color(.white.opacity(0.7))) }
                }
            }
        }
        .frame(height: 22)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Light pixel snow drifting down behind the cards.
struct Snowfall: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct Flake { var x, speed, size, sway, phase, alpha: Double }
    private static let flakes: [Flake] = {
        var seed: UInt64 = 42
        func r() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double((seed >> 33) % 10_000) / 10_000 }
        return (0..<45).map { _ in Flake(x: r(), speed: 14 + r() * 22, size: r() < 0.7 ? 2 : 3, sway: 6 + r() * 14, phase: r() * 6.28, alpha: 0.25 + r() * 0.4) }
    }()
    @ObservedObject private var vis = AppVisibility.shared
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 8, paused: reduceMotion || !vis.visible)) { tl in
            let t = reduceMotion ? 0 : tl.date.timeIntervalSinceReferenceDate
            Canvas(rendersAsynchronously: true) { ctx, size in
                for (i, f) in Snowfall.flakes.enumerated() {
                    let h = size.height + 20
                    let y = (Double(i) * 37.0 + t * f.speed).truncatingRemainder(dividingBy: h) - 10
                    let x = f.x * size.width + sin(t * 0.6 + f.phase) * f.sway
                    let s = f.size
                    ctx.fill(Path(CGRect(x: (x / s).rounded() * s, y: (y / s).rounded() * s, width: s, height: s)), with: .color(.white.opacity(f.alpha)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Puts a snow cap on a rounded shape's top edge while the snow theme is on.
struct SnowCapModifier: ViewModifier {
    var radius: CGFloat
    @AppStorage("snowTheme") private var snowTheme = true
    @Environment(\.snowCapped) private var alreadyCapped
    func body(content: Content) -> some View {
        content
            .environment(\.snowCapped, true)        // a card inside this one doesn't get a second cap
            .overlay(alignment: .top) {
                if SnowTheme.on(snowTheme) && !alreadyCapped {
                    SnowCap().padding(.horizontal, max(6, radius * 0.6)).offset(y: -12)
                }
            }
    }
}
private struct SnowCappedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var snowCapped: Bool { get { self[SnowCappedKey.self] } set { self[SnowCappedKey.self] = newValue } }
}
extension View {
    func snowCap(_ radius: CGFloat = 18) -> some View { modifier(SnowCapModifier(radius: radius)) }
}
