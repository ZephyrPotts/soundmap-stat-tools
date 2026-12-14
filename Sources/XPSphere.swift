// Soundmap Stat Tools — XPSphere.swift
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

// MARK: - XP sphere

/// A small glowing sphere in the dashboard header: your level in the middle, the ring fills toward the next level.
/// Shows "!" until a Level & Rank screenshot has been uploaded. Click for the full card.
struct XPSphere: View {
    @ObservedObject var xp = XPTracker.shared
    @State private var hover = false
    @State private var showCard = false
    @State private var floatGain: XPGain?
    @State private var breathe = false
    @State private var dropTarget = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let size: CGFloat = 42

    static let green = Color(hex: "#5BD16E")
    static let gold = Color(hex: "#FFB020")
    static let amber = Color(hex: "#FF9F2E")
    /// The ring's colour: Soundmap green, gold during Double XP, amber while there's no level yet.
    private var tint: Color { !xp.hasSnapshot ? Self.amber : xp.doubleActive ? Self.gold : Self.green }
    @ObservedObject private var engine = Engine.shared
    @ObservedObject private var vis = AppVisibility.shared
    private var breathes: Bool { !reduceMotion && engine.running && vis.visible }

    var body: some View {
        HStack(spacing: 8) {
            sphere
                .contentShape(Circle())
                .onHover { h in
                    if h && !hover { Haptic.tap() }
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { hover = h }
                }
                .onTapGesture { hover = false; showCard.toggle() }
                .popover(isPresented: $showCard, arrowEdge: .bottom) { XPCard(xp: xp) }
                .onDrop(of: [.fileURL], isTargeted: $dropTarget) { items in
                    guard let item = items.first else { return false }
                    _ = item.loadObject(ofClass: URL.self) { url, _ in
                        if let url { Task { @MainActor in _ = await XPCard.importScreenshot(url) } }
                    }
                    return true
                }
                // A brief overview while hovering; the full card is a click away.
                .overlay(alignment: .topTrailing) {
                    if hover && !showCard {
                        XPOverview(xp: xp).offset(y: size + 10)
                            .transition(.opacity.combined(with: .offset(y: -4)))
                            .allowsHitTesting(false)
                    }
                }
            if xp.doubleActive { DoubleXPPill(xp: xp).transition(.scale.combined(with: .opacity)) }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: xp.doubleActive)
        .onAppear {
            breathe = true
            if !xp.hasSnapshot && !XPSphere.askedThisLaunch { XPSphere.askedThisLaunch = true; showCard = true }
        }
        .onChange(of: xp.lastGain) { _, g in
            guard let g else { return }
            Haptic.tap()
            withAnimation(.spring(response: 0.5, dampingFraction: 0.75)) { floatGain = g }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { withAnimation(.easeOut(duration: 0.4)) { if floatGain == g { floatGain = nil } } }
        }
    }
    @MainActor static var askedThisLaunch = false

    /// Flat and quiet: a dark disc, a coloured progress ring with a soft glow, the level in the middle.
    private var sphere: some View {
        ZStack {
            // A slow breathing glow while the bot runs (15 frames a second, and only while the window is on screen).
            TimelineView(.animation(minimumInterval: 1 / 15, paused: !breathes)) { tl in
                let k = breathes ? 0.5 + 0.5 * sin(tl.date.timeIntervalSinceReferenceDate * .pi / 2.4) : 0
                Circle().fill(Theme.panel)
                    .shadow(color: tint.opacity(0.25 + 0.2 * k), radius: hover || dropTarget ? 12 : 8)
            }
            Circle().strokeBorder(.white.opacity(0.07), lineWidth: 1)
            Circle().stroke(tint.opacity(0.16), lineWidth: 3.5).padding(3)
            if xp.hasSnapshot {
                Circle().trim(from: 0, to: max(0.02, xp.progress))
                    .stroke(tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(3)
                    .shadow(color: tint.opacity(0.6), radius: 3)
                    .animation(reduceMotion ? nil : .spring(response: 1, dampingFraction: 0.85), value: xp.progress)
            } else {
                Circle().stroke(tint.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [3, 4])).padding(4)
            }
            if let lv = xp.level {
                Text("\(lv)").font(.system(size: lv >= 1000 ? 11 : 13, weight: .heavy, design: .rounded)).foregroundStyle(Theme.ink)
                    .minimumScaleFactor(0.6).contentTransition(.numericText())
            } else {
                Text("!").font(.system(size: 19, weight: .black, design: .rounded)).foregroundStyle(tint)
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(hover && !reduceMotion ? 1.08 : 1)
        .overlay(alignment: .top) {
            if let g = floatGain {
                Text("+\(g.xp) XP").font(.system(size: 11, weight: .heavy, design: .rounded)).foregroundStyle(tint)
                    .fixedSize().shadow(color: .black.opacity(0.5), radius: 2)
                    .offset(y: -18).transition(.asymmetric(insertion: .offset(y: 10).combined(with: .opacity), removal: .opacity))
            }
        }
    }
}

/// "2× XP · 8:36:44" next to the sphere while a Double XP event is on.
struct DoubleXPPill: View {
    @ObservedObject var xp: XPTracker
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = max(0, Int((xp.doubleUntil ?? ctx.date).timeIntervalSince(ctx.date)))
            HStack(spacing: 5) {
                Image(systemName: "sparkle").font(.system(size: 10, weight: .bold))
                Text("\(xp.multiplierText) XP").font(.system(size: 11, weight: .heavy, design: .rounded))
                Text(String(format: "%d:%02d:%02d", left / 3600, left % 3600 / 60, left % 60))
                    .font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit().opacity(0.75)
            }
            .foregroundStyle(XPSphere.gold)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Capsule().fill(XPSphere.gold.opacity(0.12)))
            .overlay(Capsule().strokeBorder(XPSphere.gold.opacity(0.35)))
            .fixedSize()
            .help("Double XP is on: everything the bot does counts \(xp.multiplierText) until the timer runs out")
        }
    }
}

/// The hover overview: level, bar, XP to go, what's been tracked, Double XP — or what's missing.
struct XPOverview: View {
    @ObservedObject var xp: XPTracker
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let lv = xp.level {
                HStack(alignment: .firstTextBaseline) {
                    Text("Level \(lv)").font(.system(size: 15, weight: .heavy, design: .rounded)).foregroundStyle(Theme.ink)
                    Spacer()
                    Text("\(Int((xp.progress * 100).rounded()))%").font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(xp.doubleActive ? XPSphere.gold : XPSphere.green).monospacedDigit()
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.1))
                        Capsule().fill(xp.doubleActive ? XPSphere.gold : XPSphere.green).frame(width: max(5, g.size.width * xp.progress))
                    }
                }
                .frame(height: 5)
                Text(xp.levelledUp ? "Level up reached — upload a new screenshot" : "\(xp.remaining.formatted()) XP to level \(lv + 1)")
                    .font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
                Text("+\(xp.gained.formatted()) XP tracked since your screenshot").font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
                if let f = xp.forecast { Text("Level \(lv + 1) in \(f) at your pace").font(.caption.weight(.semibold)).foregroundStyle(Theme.ink.opacity(0.85)) }
                if xp.doubleActive {
                    Text("Double XP on — counting \(xp.multiplierText)").font(.caption.weight(.semibold)).foregroundStyle(XPSphere.gold)
                }
                Text("Click for details").font(.caption2).foregroundStyle(Theme.muted.opacity(0.7))
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(XPSphere.amber)
                    Text("Unable to read your level").font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(Theme.ink)
                }
                Text("Please upload an image of Soundmap's Level & Rank screen: click here, or drop the image on this circle.")
                    .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(width: 230, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.base.opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
    }
}

func compact(_ n: Int) -> String {
    n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 10_000 ? "\(n / 1000)k" : n.formatted()
}

/// Test helper: the "!" sphere, as shown before a screenshot is uploaded.
struct XPSphereEmptyPreview: View {
    var body: some View { XPOverview(xp: XPTracker.shared) }
}


extension Color {
    /// This colour blended toward another (0 = self, 1 = other).
    func mix(_ other: Color, _ t: Double) -> Color {
        let a = NSColor(self).usingColorSpace(.sRGB) ?? .gray, b = NSColor(other).usingColorSpace(.sRGB) ?? .gray
        return Color(red: a.redComponent + (b.redComponent - a.redComponent) * t,
                     green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                     blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t)
    }
}

/// The full card, laid out like Soundmap's Level & Rank screen: level and XP bar,
/// then what the bot has added since your screenshot.
struct XPCard: View {
    @ObservedObject var xp: XPTracker
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let s = xp.snapshot { filled(s) } else { empty }
            if let e = error { Text(e).font(.caption).foregroundStyle(.orange) }
            HStack {
                Button(xp.hasSnapshot ? "Update from screenshot…" : "Upload screenshot…") { pick() }
                    .buttonStyle(PillButtonStyle(fill: xp.hasSnapshot ? Color.white.opacity(0.12) : Theme.accent, ink: xp.hasSnapshot ? Theme.ink : .black))
                    .disabled(busy)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
            }
        }
        .padding(18)
        .frame(width: 330)
        .background(Theme.base)
    }

    private func panel<C: View>(_ color: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(spacing: 6) { c() }
            .frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(hex: color)))
    }

    private var doubleBanner: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = max(0, Int((xp.doubleUntil ?? ctx.date).timeIntervalSince(ctx.date)))
            HStack(spacing: 8) {
                Image(systemName: "sparkle").font(.system(size: 13, weight: .bold)).foregroundStyle(Color(hex: "#FFB020"))
                Text("Double XP").font(.system(size: 13, weight: .heavy, design: .rounded)).foregroundStyle(Color(hex: "#FFC94D"))
                Text("· XP counts \(xp.multiplierText)").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                Spacer()
                Text(String(format: "%d:%02d:%02d left", left / 3600, left % 3600 / 60, left % 60))
                    .font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(.white.opacity(0.8))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: "#3A2508")))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(hex: "#FFB020").opacity(0.45)))
        }
    }

    private func filled(_ s: XPSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if xp.doubleActive { doubleBanner }
            panel("#3A3310") {
                Text("\(xp.level ?? s.level)").font(.system(size: 34, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                    .contentTransition(.numericText())
                Text("Personal Level").font(.callout.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
            }
            panel("#2A1550") {
                Text(xp.levelledUp ? "Level up! Upload a new screenshot" : "\(xp.remaining.formatted())xp to level up")
                    .font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(.white).monospacedDigit()
                    .contentTransition(.numericText())
                HStack(spacing: 8) {
                    Text("Lv. \(s.level)").font(.caption.weight(.bold)).foregroundStyle(.white)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white)
                            Capsule().fill(Color(hex: "#5FD16E")).frame(width: max(8, g.size.width * xp.progress))
                                .animation(.spring(response: 0.9, dampingFraction: 0.85), value: xp.progress)
                        }
                    }
                    .frame(height: 14)
                    Text("Lv. \(s.level + 1)").font(.caption.weight(.bold)).foregroundStyle(.white)
                }
                .padding(.horizontal, 14)
                Text("⏳ XP Progression").font(.callout.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
            }
            // What the bot added since the screenshot.
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("+\(xp.gained.formatted()) XP tracked").font(Theme.figure).foregroundStyle(Color(hex: "#9BF5A8"))
                    Spacer()
                    Text("since \(s.at.formatted(.dateTime.day().month(.abbreviated).hour().minute()))").font(.caption).foregroundStyle(Theme.muted)
                }
                HStack(spacing: 8) {
                    ForEach(["Drops", "Quests", "Trades"], id: \.self) { k in
                        VStack(alignment: .leading, spacing: 1) {
                            Text((xp.bySource[k] ?? 0).formatted()).font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(Theme.ink).monospacedDigit()
                            Text(k).font(.caption2).foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.panel))
                    }
                }
                ForEach(xp.recent.prefix(4)) { g in
                    HStack {
                        Text(g.detail).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                        Spacer()
                        Text("+\(g.xp)").font(.caption.weight(.bold)).foregroundStyle(Theme.ink).monospacedDigit()
                    }
                }
                if let f = xp.forecast, let r = xp.ratePerHour {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar.badge.clock").foregroundStyle(XPSphere.green)
                        Text("Level \(s.level + 1) in \(f)").font(.caption.weight(.bold)).foregroundStyle(Theme.ink)
                        Text("· \(Int(r.rounded()).formatted()) XP an hour lately").font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                if let c = xp.lastCheck { Text(c).font(.caption2).foregroundStyle(Theme.muted) }
                Toggle("Soundmap Pro (1.3× XP, 2.6× in Double XP)", isOn: $xp.pro).toggleStyle(.switch).controlSize(.mini)
                    .font(.caption).foregroundStyle(Theme.muted)
                Text("Counts songs collected from drops (by rarity, shinies 300), quests (20), new artists and new traders (20), times any Double XP event the bot sees on the map. Upload a new screenshot any time to correct it.")
                    .font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack { Circle().fill(XPSphere.amber.opacity(0.15)); Circle().strokeBorder(XPSphere.amber.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    Text("!").font(.system(size: 17, weight: .black, design: .rounded)).foregroundStyle(XPSphere.amber) }
                    .frame(width: 30, height: 30)
                Text("Unable to read your level").font(Theme.heading).foregroundStyle(Theme.ink)
            }
            Text("Please upload an image. In Soundmap, open your profile's **Level & Rank** screen and take a screenshot of the top part, laid out like the example below. Then upload it here or drop it on the circle. The bot reads your level, XP to level up and the bar, then keeps it up to date as it plays.")
                .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            // An example of the part of the screen that's read.
            VStack(spacing: 6) {
                panel("#3A3310") { Text("218").font(.system(size: 22, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                    Text("Personal Level").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.6)) }
                panel("#2A1550") { Text("189495xp to level up").font(.caption.weight(.bold)).foregroundStyle(.white)
                    Text("Lv. 218  ▬▬▬▬▬▬▭▭▭▭  Lv. 219").font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.8)) }
            }
            .scaleEffect(0.92).opacity(0.85)
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a screenshot of Soundmap's Level & Rank screen"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true; error = nil
        Task { @MainActor in
            error = await XPCard.importScreenshot(url)
            busy = false
        }
    }

    /// Reads the screenshot and starts tracking from it. Returns an error to show, or nil.
    @MainActor static func importScreenshot(_ url: URL) async -> String? {
        let snap: XPSnapshot? = await Task.detached(priority: .userInitiated) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
            return XPTracker.read(img)
        }.value
        guard let snap else { return "Unable to read that image. Please upload a screenshot of the Level & Rank screen with “Personal Level” and “xp to level up” in view." }
        XPTracker.shared.use(snap)
        Engine.shared.note("⭐ Level \(snap.level) loaded from a screenshot: \(snap.xpToLevel.formatted()) XP to level up (\(Int((snap.progress * 100).rounded()))% of the way)")
        Haptic.tap()
        return nil
    }
}

/// The symbol for an event prize kind; coins get the drawn coin.
struct EventKindIcon: View {
    let kind: String
    var size: CGFloat = 14
    var body: some View {
        switch kind {
        case "coins": CoinView(size: size)
        case "gems": Image(systemName: "diamond.fill").font(.system(size: size * 0.85, weight: .semibold)).foregroundStyle(.cyan)
        case "tickets": Image(systemName: "ticket.fill").font(.system(size: size * 0.85, weight: .semibold)).foregroundStyle(.orange)
        case "song": Image(systemName: "music.note").font(.system(size: size * 0.9, weight: .bold)).foregroundStyle(.purple)
        default: Image(systemName: "gift.fill").font(.system(size: size * 0.85, weight: .semibold)).foregroundStyle(.pink)
        }
    }
}

/// One event prize: its picture lit by its own colour, then what was won, from what, and when.
struct EventRewardCard: View {
    let reward: EventReward
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let tint = Color(hex: reward.tint)
        let width: CGFloat = 168
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0.12), .clear], center: .center, startRadius: 4, endRadius: width * 0.7)
                if let u = reward.url, let img = ThumbCache.image(u) {
                    Image(nsImage: img).resizable().scaledToFill()
                        .frame(width: width, height: width * 0.86).clipped()
                } else {
                    EventKindIcon(kind: reward.kind, size: 44)
                }
            }
            .frame(width: width, height: width * 0.86)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    EventKindIcon(kind: reward.kind, size: 15)
                    Text(reward.prize.capitalizedFirst).font(.system(size: 17, weight: .bold, design: .rounded)).foregroundStyle(.white).lineLimit(1)
                }
                Text(reward.found.map { "From the \($0)" } ?? "\(reward.event) event")
                    .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                Text((reward.found != nil ? "\(reward.event) · " : "") + reward.date.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                    .font(.caption2).foregroundStyle(.white.opacity(0.5))
            }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .frame(width: width, alignment: .leading)
            .background(LinearGradient(colors: [tint.opacity(0.3), Theme.panel], startPoint: .top, endPoint: .bottom))
        }
        .frame(width: width)
        .background(Theme.panel)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(hover ? 0.35 : 0.12), lineWidth: 1))
        .shadow(color: tint.opacity(hover ? 0.7 : 0.4), radius: hover ? 22 : 14, y: 7)
        .scaleEffect(hover && !reduceMotion ? 1.04 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.7), value: hover)
        .onHover { h in hover = h; if h { Haptic.tap() } }
        .help("\(reward.event): \(reward.prize)")
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// How a kept card is dressed, by rarity: Epic is holographic, Moment pulses red, Lyrics glows warm,
/// Editions get a silver sweep, and a shiny (any rarity) gets a gold edge, a passing glint and twinkles.
struct CardFX {
    enum Theme { case plain, epic, moment, lyrics, edition }
    var theme: Theme
    var shiny: Bool
    init(_ item: ShowcaseItem) {
        let r = item.rarity.lowercased()
        theme = r.hasPrefix("epic") ? .epic : r.hasPrefix("moment") ? .moment : r.hasPrefix("lyric") ? .lyrics : r.hasPrefix("edition") ? .edition : .plain
        shiny = item.shiny
    }
    var animated: Bool { shiny || theme != .plain }
    static let holo = [Color(hex: "#F7A8D8"), Color(hex: "#B9A6FF"), Color(hex: "#8FD3FF"), Color(hex: "#8EF0D0"), Color(hex: "#FFE3A8"), Color(hex: "#F7A8D8")]
    static let gold = [Color(hex: "#FFE9A8"), Color(hex: "#FFB020"), Color(hex: "#FFF6DC"), Color(hex: "#E8961A"), Color(hex: "#FFE9A8")]
    static let silver = [Color(hex: "#F2F4F8"), Color(hex: "#9AA3B2"), Color(hex: "#FFFFFF"), Color(hex: "#7E8796"), Color(hex: "#F2F4F8")]
    var accent: Color? {
        switch theme {
        case .moment: return Color(hex: "#FF4A4A")
        case .lyrics: return Color(hex: "#E0913A")
        default: return nil
        }
    }
}

/// One kept card. Square artwork with a name strip, or — for Epic and Moment — the tall full-art card as the game shows it.
/// Each rarity has its own look (see CardFX), and the card tilts toward the pointer with a soft light following it.
struct ShowcaseCard: View {
    let item: ShowcaseItem
    let color: Color
    var width: CGFloat
    var showText = true
    @State private var hover = false
    @State private var pointer = CGPoint(x: 0.5, y: 0.5)     // 0…1 across the card
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var artHeight: CGFloat { item.isTall ? width * 1.56 : width }
    private var stripHeight: CGFloat { showText && !item.isTall ? 78 : 0 }

    var body: some View {
        let fx = CardFX(item)
        let tint = Color(hex: item.tint)
        let shape = RoundedRectangle(cornerRadius: width * 0.09, style: .continuous)
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || !AppVisibility.shared.visible || (!fx.animated && !hover))) { t in
            let time = reduceMotion ? 0 : t.date.timeIntervalSinceReferenceDate
            face(tint)
                .overlay { surface(fx, time) }
                .clipShape(shape)
                .overlay { edge(fx, time, shape) }
                .background { glow(fx, time, shape, tint) }
        }
        .rotation3DEffect(.degrees(hover && !reduceMotion ? Double(0.5 - pointer.y) * 12 : 0), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
        .rotation3DEffect(.degrees(hover && !reduceMotion ? Double(pointer.x - 0.5) * 14 : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
        .scaleEffect(hover && !reduceMotion ? 1.04 : 1)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: hover)
        .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.8), value: pointer)
        .onContinuousHover { phase in
            switch phase {
            case .active(let p):
                if !hover { Haptic.tap() }
                hover = true
                pointer = CGPoint(x: min(1, max(0, p.x / width)), y: min(1, max(0, p.y / (artHeight + stripHeight))))
            case .ended:
                hover = false; pointer = CGPoint(x: 0.5, y: 0.5)
            }
        }
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.rarity)\(item.shiny ? ", shiny" : ""): \(item.title) by \(item.artist)")
        .accessibilityAddTraits(.isButton)
    }

    private func face(_ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let img = ThumbCache.image(item.displayURL) { Image(nsImage: img).resizable().scaledToFill() } else { Theme.panel }
            }
            .frame(width: width, height: artHeight)
            .clipped()
            if stripHeight > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(item.rarity.uppercased()).font(.system(size: 10, weight: .heavy, design: .rounded)).kerning(1)
                            .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(color)).foregroundStyle(.black)
                        if item.shiny { Image(systemName: "sparkles").font(.system(size: 12, weight: .bold)).foregroundStyle(Color(hex: "#FFD25A")) }
                    }
                    Text(item.title).font(.system(size: 16, weight: .bold, design: .rounded)).foregroundStyle(.white).lineLimit(1)
                    Text(item.artist).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(width: width, height: stripHeight, alignment: .leading)
                .background(LinearGradient(colors: [tint.opacity(0.35), Theme.panel], startPoint: .top, endPoint: .bottom))
            }
        }
        .frame(width: width)
        .background(Theme.panel)
    }

    /// Light on the card's surface: holographic foil (Epic), a silver sweep (Editions), a gold glint and twinkles (shiny),
    /// and a soft spot of light under the pointer.
    @ViewBuilder private func surface(_ fx: CardFX, _ time: Double) -> some View {
        ZStack {
            if fx.theme == .epic {
                let drift = hover ? Double(pointer.x - 0.5) : sin(time * 0.5) * 0.5
                LinearGradient(colors: CardFX.holo.map { $0.opacity(0.42) },
                               startPoint: UnitPoint(x: -0.4 + drift, y: -0.2 + drift * 0.6), endPoint: UnitPoint(x: 1.4 + drift, y: 1.2 + drift * 0.6))
                    .blendMode(.overlay)
            }
            if fx.theme == .edition { sweep(time, period: 5.5, colors: [.clear, .white.opacity(0.28), .clear], width: 0.35) }
            if fx.shiny {
                sweep(time, period: 3.6, colors: [.clear, Color(hex: "#FFF6DC").opacity(0.55), .clear], width: 0.22)
                twinkles(time)
            }
            if hover && !reduceMotion {
                RadialGradient(colors: [.white.opacity(0.22), .clear], center: UnitPoint(x: pointer.x, y: pointer.y),
                               startRadius: 2, endRadius: width * 0.75)
                    .blendMode(.plusLighter)
            }
        }
        .allowsHitTesting(false)
    }

    /// A diagonal band of light that crosses the card once per period, then rests.
    private func sweep(_ time: Double, period: Double, colors: [Color], width w: Double) -> some View {
        let phase = (time.truncatingRemainder(dividingBy: period)) / (period * 0.45)     // crosses in the first 45%
        let x = -0.5 + phase * 2.0
        return LinearGradient(colors: colors, startPoint: UnitPoint(x: x - w, y: x - w - 0.3), endPoint: UnitPoint(x: x + w, y: x + w - 0.3))
            .blendMode(.plusLighter)
            .opacity(phase <= 1.05 ? 1 : 0)
    }

    private func twinkles(_ time: Double) -> some View {
        let spots: [(CGFloat, CGFloat, CGFloat)] = [(0.18, 0.16, 13), (0.82, 0.28, 10), (0.7, 0.72, 12), (0.28, 0.6, 8)]
        let h = artHeight
        return ZStack {
            ForEach(0..<spots.count, id: \.self) { i in
                let a = max(0, sin(time * 1.6 + Double(i) * 1.9))
                Image(systemName: "sparkle").font(.system(size: spots[i].2, weight: .bold))
                    .foregroundStyle(Color(hex: "#FFF3C4"))
                    .shadow(color: Color(hex: "#FFB020"), radius: 4)
                    .scaleEffect(0.5 + a * 0.7).opacity(a)
                    .position(x: width * spots[i].0, y: h * spots[i].1)
            }
        }
        .frame(width: width, height: artHeight + stripHeight, alignment: .topLeading)
    }

    @ViewBuilder private func edge(_ fx: CardFX, _ time: Double, _ shape: RoundedRectangle) -> some View {
        let turn = Angle.degrees(time.truncatingRemainder(dividingBy: 8) / 8 * 360)
        if fx.shiny {
            shape.strokeBorder(AngularGradient(colors: CardFX.gold, center: .center, angle: turn), lineWidth: 3)
        } else if fx.theme == .epic {
            shape.strokeBorder(AngularGradient(colors: CardFX.holo, center: .center, angle: turn), lineWidth: 2.5)
        } else if fx.theme == .edition {
            shape.strokeBorder(AngularGradient(colors: CardFX.silver, center: .center, angle: turn), lineWidth: 2)
        } else if let c = fx.accent {
            shape.strokeBorder(c.opacity(0.75), lineWidth: 1.5)
        } else {
            shape.strokeBorder(.white.opacity(hover ? 0.35 : 0.12), lineWidth: 1)
        }
    }

    /// The light the card throws behind it.
    @ViewBuilder private func glow(_ fx: CardFX, _ time: Double, _ shape: RoundedRectangle, _ tint: Color) -> some View {
        let lift: Double = hover ? 1 : 0.7
        if fx.theme == .epic {
            shape.fill(AngularGradient(colors: CardFX.holo, center: .center, angle: .degrees(time.truncatingRemainder(dividingBy: 10) / 10 * 360)))
                .blur(radius: hover ? 24 : 18).opacity(0.75 * lift).offset(y: 6)
        } else if fx.shiny {
            shape.fill(Color(hex: "#FFB020")).blur(radius: hover ? 22 : 16).opacity((0.45 + 0.15 * sin(time * 1.4)) * lift).offset(y: 6)
        } else if let c = fx.accent {
            shape.fill(c).blur(radius: hover ? 22 : 16).opacity((0.4 + 0.2 * sin(time * 1.8)) * lift).offset(y: 6)
        } else {
            shape.fill(tint).blur(radius: hover ? 24 : 16).opacity(0.5 * lift).offset(y: 8)
        }
    }
}

struct RewardsPage: View {
    @ObservedObject var e: Engine
    let columns = [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 18)]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Quest rewards").font(Theme.display(28)).foregroundStyle(Theme.ink)
                        Text(e.rewardShots.isEmpty ? "Kept while the app is open."
                             : "\(e.rewardShots.count) pictures, kept until the app quits.")
                            .font(.callout).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if !e.rewardShots.isEmpty {
                        Button("Show in Finder") { NSWorkspace.shared.open(RewardShot.folder) }
                        Button("Delete all", role: .destructive) { e.deleteAllRewards() }
                    }
                }
                if e.rewardShots.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.on.rectangle.angled").font(.system(size: 34)).foregroundStyle(Theme.muted)
                        Text("No rewards yet").font(Theme.display(22)).foregroundStyle(Theme.ink)
                        Text("Each song a quest gives you appears here. Epic and Lyrics cards are also kept on the Stats page.")
                            .foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 120)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                    ForEach(e.rewardShots) { shot in
                        RewardThumb(shot: shot, color: e.color(rarity: shot.rarity), size: 150) { e.deleteReward(shot) }
                    }
                }
            }
            .padding(28)
        }
    }
}
