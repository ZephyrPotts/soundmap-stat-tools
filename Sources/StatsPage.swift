// Soundmap Stat Tools — StatsPage.swift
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

// MARK: - Stats page

/// A light tap on a Force Touch trackpad (a mouse feels nothing). At most one every 70 ms, so sweeping across
/// the page doesn't buzz.
enum Haptic {
    static var last = Date.distantPast
    static func tap() {
        guard Date().timeIntervalSince(last) > 0.07 else { return }
        last = Date()
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

/// Hover on a stats card: a slight lift, an edge in the card's colour and a trackpad tap.
struct HoverCard: ViewModifier {
    var color: Color
    var radius: CGFloat = 18
    var lift: CGFloat = 1.02
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(Theme.panel.opacity(hover ? 1 : 0.85)))
            .overlay(shape.strokeBorder(hover ? color.opacity(0.5) : Theme.hairline, lineWidth: 1))
            .shadow(color: color.opacity(hover ? 0.18 : 0), radius: 18, y: 6)
            .scaleEffect(hover && !reduceMotion ? lift : 1)
            .onHover { h in
                if h { Haptic.tap() }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.72)) { hover = h }
            }
    }
}
extension View {
    func hoverCard(_ color: Color, radius: CGFloat = 18, lift: CGFloat = 1.02) -> some View {
        modifier(HoverCard(color: color, radius: radius, lift: lift))
    }
}

/// A gold Soundmap coin: a shaded gold disc with a raised rim and a stamped music note.
struct CoinView: View {
    var size: CGFloat = 20
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(hex: "#FFE27A"), Color(hex: "#F4B526"), Color(hex: "#C98419")],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().strokeBorder(Color(hex: "#A8650E"), lineWidth: max(1, size * 0.06))
            Circle().strokeBorder(Color(hex: "#FFF1B0").opacity(0.85), lineWidth: max(0.8, size * 0.05)).padding(size * 0.14)
            Image(systemName: "music.note").font(.system(size: size * 0.4, weight: .heavy)).foregroundStyle(Color(hex: "#B06F10"))
            Ellipse().fill(.white.opacity(0.4)).frame(width: size * 0.32, height: size * 0.14)
                .rotationEffect(.degrees(-35)).offset(x: -size * 0.17, y: -size * 0.24)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.35), radius: size * 0.06, y: size * 0.04)
        .accessibilityHidden(true)
    }
}

/// A number that counts up to its value when it appears or changes.
struct CountingNumber: View, Animatable {
    var value: Double
    var font: Font
    var color: Color = Theme.ink
    var animatableData: Double { get { value } set { value = newValue } }
    var body: some View {
        Text(Int(value.rounded()).formatted()).font(font).foregroundStyle(color).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.5)
    }
}

/// One activity ring: a round-capped arc that fills with a spring.
struct StatRing: View {
    var progress: Double
    var color: Color
    var width: CGFloat
    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.16), lineWidth: width)
            Circle().trim(from: 0, to: max(0.001, min(progress, 1)))
                .stroke(AngularGradient(colors: [color.opacity(0.75), color], center: .center),
                        style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.55), radius: 6)
        }
    }
}

struct StatsPage: View {
    @ObservedObject var e: Engine
    @State private var shown = false
    @State private var filter = "All"
    @State private var focused: ShowcaseItem?
    @State private var hoverDay: Date?
    @State private var hoverRarity: String?
    @Namespace private var zoom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var spring: Animation? { reduceMotion ? nil : .spring(response: 0.9, dampingFraction: 0.82) }
    private func today(_ i: Int) -> Int { e.days[DayStats.key(Date())]?.value(i) ?? 0 }
    private func bestDay(_ i: Int) -> Int { max(1, e.days.values.map { $0.value(i) }.max() ?? 1) }
    private var hoursRun: Double { e.runs.reduce(0) { $0 + $1.duration } / 3600 }
    private var bestPace: Int { e.runs.filter { $0.duration > 600 }.map(\.perHour).max() ?? 0 }
    private var since: String {
        e.lifeSince > 0 ? "since " + Date(timeIntervalSince1970: e.lifeSince).formatted(date: .abbreviated, time: .omitted) : "so far"
    }
    private var filters: [String] {
        let order = e.cats.rarities.map(\.name)
        let rarities = Array(Set(e.showcase.map(\.rarity))).sorted { a, b in (order.firstIndex(of: a) ?? 99) > (order.firstIndex(of: b) ?? 99) }
        return ["All"] + rarities + (e.showcase.contains(where: \.shiny) ? ["Shiny"] : [])
    }
    private var items: [ShowcaseItem] {
        filter == "All" ? e.showcase : filter == "Shiny" ? e.showcase.filter(\.shiny) : e.showcase.filter { $0.rarity == filter }
    }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    hero
                    tiles
                    recap
                    HStack(alignment: .top, spacing: 18) { chart; rarityMix.frame(width: 300) }
                    PullTimeline(e: e)
                    events
                    showcase
                }
                .padding(28)
            }
            .scrollDisabled(focused != nil)
            if let f = focused { detail(f) }
        }
        .onAppear { withAnimation(spring) { shown = true } }
        .onDisappear { shown = false; focused = nil }
    }

    // A huge count-up number on the left; today's activity as rings on the right (like a fitness app's day).
    private var hero: some View {
        HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Quests finished").font(Theme.heading).foregroundStyle(Theme.muted)
                CountingNumber(value: shown ? Double(e.lifeQuests) : 0, font: .system(size: 76, weight: .heavy, design: .rounded))
                Text("\(e.lifeMerged.formatted()) songs merged \(since)").font(.title3.weight(.semibold)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 10)
            let rings: [(String, Int, Int, Color)] = [
                ("Quests", today(0), bestDay(0), Theme.accent),
                ("Merged", today(1), bestDay(1), Color(red: 0.62, green: 0.42, blue: 1)),
                ("Trades", today(2), bestDay(2), Color(red: 1, green: 0.62, blue: 0.25))]
            HStack(spacing: 20) {
                ZStack {
                    ForEach(Array(rings.enumerated()), id: \.offset) { i, r in
                        StatRing(progress: shown ? Double(r.1) / Double(r.2) : 0, color: r.3, width: 13)
                            .frame(width: 150 - CGFloat(i) * 34, height: 150 - CGFloat(i) * 34)
                            .animation(reduceMotion ? nil : .spring(response: 1.2, dampingFraction: 0.8).delay(0.15 * Double(i)), value: shown)
                    }
                }
                .frame(width: 150, height: 150)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Today vs. your best day").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                    ForEach(rings, id: \.0) { r in
                        HStack(spacing: 8) {
                            Circle().fill(r.3).frame(width: 9, height: 9)
                            Text(r.0).foregroundStyle(Theme.muted)
                            Spacer(minLength: 8)
                            Text("\(r.1)").font(Theme.figure).foregroundStyle(Theme.ink).monospacedDigit()
                            Text("/ \(r.2)").font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
                        }
                    }
                }
                .frame(width: 190)
            }
        }
        .padding(24)
        .hoverCard(Theme.accent, radius: 26, lift: 1.006)
    }

    private var tiles: some View {
        // Apple Health style: a small symbol and name in the tile's colour, then the number.
        let list: [(String, Double, String, Color, String)] = [
            ("Trades", Double(e.lifeTrades), "arrow.left.arrow.right", .orange, "trades done"),
            ("Offers", Double(e.lifeOffers), "tag.fill", .blue, "offers posted"),
            ("Coins", Double(e.lifeSoldCoins), "coin", .yellow, "from \(e.lifeSold.formatted()) sales"),
            ("Shinies", Double(e.shinySongs.count), "sparkles", .pink, "protected from selling"),
            ("Hours", hoursRun, "clock.fill", .teal, "over \(e.runs.count) runs"),
            ("Best pace", Double(bestPace), "bolt.fill", Theme.accent, "quests an hour")]
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 14)], spacing: 14) {
            ForEach(Array(list.enumerated()), id: \.offset) { i, t in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        if t.2 == "coin" { CoinView(size: 16) }
                        else { Image(systemName: t.2).font(.system(size: 13, weight: .semibold)).symbolRenderingMode(.hierarchical) }
                        Text(t.0).font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(t.3)
                    CountingNumber(value: shown ? t.1 : 0, font: .system(size: 30, weight: .bold, design: .rounded))
                    Text(t.4).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoverCard(t.3)
                .opacity(shown ? 1 : 0)
                .offset(y: shown || reduceMotion ? 0 : 18)
                .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.8).delay(0.2 + 0.06 * Double(i)), value: shown)
            }
        }
    }

    private var chart: some View {
        let cal = Calendar.current
        let daysBack: [(Date, Int)] = (0..<14).reversed().map { n in
            let d = cal.date(byAdding: .day, value: -n, to: Date())!
            return (d, e.days[DayStats.key(d)]?.value(0) ?? 0)
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Quests, last 14 days").font(Theme.heading).foregroundStyle(Theme.ink)
            Chart {
                ForEach(daysBack, id: \.0) { d in
                    let on = hoverDay.map { cal.isDate($0, inSameDayAs: d.0) } ?? true
                    BarMark(x: .value("Day", d.0, unit: .day), y: .value("Quests", shown ? d.1 : 0))
                        .foregroundStyle(LinearGradient(colors: [Theme.accent.opacity(0.55), Theme.accent], startPoint: .bottom, endPoint: .top))
                        .opacity(on ? 1 : 0.35)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                if let h = hoverDay, let d = daysBack.first(where: { cal.isDate($0.0, inSameDayAs: h) }) {
                    RuleMark(x: .value("Day", d.0, unit: .day))
                        .foregroundStyle(.white.opacity(0.12))
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            VStack(spacing: 1) {
                                Text("\(d.1)").font(Theme.figure).foregroundStyle(Theme.ink)
                                Text(d.0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))).font(.caption2).foregroundStyle(Theme.muted)
                            }
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.base.opacity(0.92)))
                        }
                }
            }
            .chartXSelection(value: $hoverDay)
            .onChange(of: hoverDay.map { cal.startOfDay(for: $0) }) { _, d in if d != nil { Haptic.tap() } }
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: 4)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
            .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(Theme.hairline); AxisValueLabel() } }
            .frame(height: 190)
            .animation(reduceMotion ? nil : .spring(response: 1, dampingFraction: 0.85).delay(0.3), value: shown)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .hoverCard(Theme.accent, radius: 22, lift: 1.01)
    }

    private var rarityMix: some View {
        let counts = e.rarityCounts.filter { $0.value > 0 && $0.key != "Unknown" }.sorted { $0.value > $1.value }
        let total = max(1, counts.reduce(0) { $0 + $1.value })
        return VStack(alignment: .leading, spacing: 14) {
            Text("Rarity mix").font(Theme.heading).foregroundStyle(Theme.ink)
            Text("\(total.formatted()) readable songs pulled or received").font(.caption).foregroundStyle(Theme.muted)
            GeometryReader { geo in
                HStack(spacing: 3) {
                    ForEach(counts, id: \.key) { c in
                        Capsule().fill(e.color(rarity: c.key))
                            .frame(width: max(4, (geo.size.width - CGFloat(counts.count) * 3) * CGFloat(c.value) / CGFloat(total) * (shown ? 1 : 0.02)))
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 1.1, dampingFraction: 0.8).delay(0.35), value: shown)
            }
            .frame(height: 16)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(counts.prefix(6), id: \.key) { c in
                    HStack(spacing: 8) {
                        Circle().fill(e.color(rarity: c.key)).frame(width: 8, height: 8)
                        Text(c.key).foregroundStyle(Theme.ink)
                        Spacer()
                        Text("\(c.value.formatted())").foregroundStyle(Theme.muted).monospacedDigit()
                        Text(String(format: "%.1f%%", Double(c.value) / Double(total) * 100)).font(.caption).foregroundStyle(Theme.muted)
                            .monospacedDigit().frame(width: 46, alignment: .trailing)
                    }
                    .font(.callout)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(e.color(rarity: c.key).opacity(hoverRarity == c.key ? 0.16 : 0)))
                    .padding(.horizontal, -8)
                    .onHover { h in
                        if h { Haptic.tap() }
                        withAnimation(.easeOut(duration: 0.15)) { hoverRarity = h ? c.key : (hoverRarity == c.key ? nil : hoverRarity) }
                    }
                }
            }
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .hoverCard(.purple, radius: 22, lift: 1.01)
    }

    // The last 7 days as a card you can save and share.
    private var recap: some View {
        let r = WeekRecap.make(e)
        return VStack(alignment: .trailing, spacing: 8) {
            WeekRecapCard(r: r)
            Button { WeekRecapCard.save(r) } label: { Label("Save as image…", systemImage: "square.and.arrow.down") }
                .buttonStyle(.borderless).foregroundStyle(Theme.muted)
        }
    }

    // Seasonal event prizes (Christmas ornaments and the like): totals by kind, then each prize with its picture.
    private var events: some View {
        let byKind = Dictionary(grouping: e.eventRewards, by: \.kind)
        let order = ["coins", "gems", "tickets", "song", "other"]
        let totals: [(String, Int, Int)] = order.compactMap { k in
            guard let list = byKind[k] else { return nil }
            return (k, list.compactMap(\.amount).reduce(0, +), list.count)
        }
        let eventNames = Array(Set(e.eventRewards.map(\.event))).sorted()
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Event rewards").font(Theme.display(28)).foregroundStyle(Theme.ink)
                    Text(e.eventRewards.isEmpty ? "Prizes from seasonal events, such as Christmas ornaments, are saved here when the bot collects them."
                         : "\(e.eventRewards.count) prize\(e.eventRewards.count == 1 ? "" : "s") from \(eventNames.joined(separator: ", "))")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
                Spacer()
                HStack(spacing: 10) {
                    ForEach(totals, id: \.0) { t in
                        HStack(spacing: 6) {
                            EventKindIcon(kind: t.0, size: 15)
                            Text(t.1 > 0 ? t.1.formatted() : "\(t.2)").font(Theme.figure).foregroundStyle(Theme.ink).monospacedDigit()
                            Text(t.1 > 0 ? t.0 : (t.2 == 1 ? "prize" : "prizes")).font(.caption).foregroundStyle(Theme.muted)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Capsule().fill(Theme.panel))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
                    }
                }
            }
            if !e.eventRewards.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(Array(e.eventRewards.prefix(60).enumerated()), id: \.element.id) { i, r in
                            EventRewardCard(reward: r)
                                .opacity(shown ? 1 : 0)
                                .offset(y: shown || reduceMotion ? 0 : 14)
                                .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.82).delay(0.35 + 0.04 * Double(min(i, 10))), value: shown)
                        }
                    }
                    .padding(.vertical, 22).padding(.horizontal, 6)
                }
                .padding(.horizontal, -6)
            }
        }
        .padding(20)
        .hoverCard(Color(red: 0.88, green: 0.27, blue: 0.23), radius: 22, lift: 1.004)
    }

    // The showpiece: every kept card's picture in a 3D carousel, lit by its own artwork colour.
    private var showcase: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Showcase").font(Theme.display(28)).foregroundStyle(Theme.ink)
                    Text(e.showcase.isEmpty ? "Epic and Lyrics cards the bot pulls or receives land here, with their artwork."
                         : "\(e.showcase.count) kept cards. Click one for a closer look.")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
                Spacer()
                if !e.showcase.isEmpty {
                    OptionPills(options: filters, selection: $filter) { $0 }
                    Button { NSWorkspace.shared.open(Showcase.folder) } label: { Image(systemName: "folder") }
                        .buttonStyle(.borderless).help("Show the pictures in Finder")
                }
            }
            if e.showcase.isEmpty {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 6])).foregroundStyle(Theme.hairline)
                    .frame(height: 180)
                    .overlay(Label("Nothing kept yet", systemImage: "sparkles").font(Theme.heading).foregroundStyle(Theme.muted))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 22) {
                        ForEach(items) { item in
                            ShowcaseCard(item: item, color: e.color(rarity: item.rarity), width: 210)
                                .matchedGeometryEffect(id: item.id, in: zoom, isSource: focused?.id != item.id)
                                .opacity(focused?.id == item.id ? 0 : 1)
                                .onTapGesture { withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.82)) { focused = item } }
                                .scrollTransition(.interactive, axis: .horizontal) { [still = reduceMotion] content, phase in
                                    content
                                        .rotation3DEffect(.degrees(still ? 0 : phase.value * -22), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                                        .scaleEffect(1 - abs(phase.value) * 0.1)
                                        .opacity(1 - abs(phase.value) * 0.35)
                                }
                        }
                    }
                    .padding(.horizontal, 6).padding(.vertical, 26)
                }
                .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.85), value: filter)
            }
        }
    }

    private func detail(_ item: ShowcaseItem) -> some View {
        let close = { withAnimation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.85)) { focused = nil } }
        return ZStack {
            Rectangle().fill(.black.opacity(0.55)).background(.ultraThinMaterial).ignoresSafeArea()
                .onTapGesture { close() }
                .transition(.opacity)
            HStack(alignment: .center, spacing: 30) {
                ShowcaseCard(item: item, color: e.color(rarity: item.rarity), width: 300, showText: false)
                    .matchedGeometryEffect(id: item.id, in: zoom)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text(item.rarity).font(.callout.weight(.bold)).padding(.horizontal, 11).padding(.vertical, 4)
                            .background(Capsule().fill(e.color(rarity: item.rarity))).foregroundStyle(.black)
                        if item.shiny { Label("Shiny", systemImage: "sparkles").font(.callout.weight(.bold)).foregroundStyle(.yellow) }
                    }
                    Text(item.title).font(Theme.display(34)).foregroundStyle(Theme.ink).lineLimit(3)
                    Text(item.artist).font(.title2.weight(.semibold)).foregroundStyle(Color(hex: item.tint))
                    VStack(alignment: .leading, spacing: 4) {
                        if !item.genre.isEmpty && item.genre != "Unknown" { Text(item.genre) }
                        Text("\(item.source) · \(item.date.formatted(date: .abbreviated, time: .shortened))")
                    }
                    .font(.callout).foregroundStyle(Theme.muted)
                    HStack(spacing: 10) {
                        Button("Open card picture") { NSWorkspace.shared.open(item.cardURL) }
                        Button("Remove", role: .destructive) { close(); e.removeFromShowcase(item) }
                        Button("Close") { close() }.keyboardShortcut(.cancelAction)
                    }
                    .padding(.top, 8)
                }
                .frame(width: 320, alignment: .leading)
                .transition(.opacity.combined(with: .offset(x: 20)))
            }
        }
    }
}
