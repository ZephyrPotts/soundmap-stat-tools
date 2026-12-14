// Soundmap Stat Tools — WeeklyRecap.swift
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

// MARK: - Weekly recap, pull timeline, artist meters

/// The last 7 days in numbers, for the recap card.
struct WeekRecap {
    var from = Date().addingTimeInterval(-6 * 86400), to = Date()
    var quests = 0, merged = 0, trades = 0, offers = 0, rerolls = 0, sold = 0
    var xp = 0, drops = 0, coinsSpent = 0, coinsFromSales = 0, prizes = 0, prizeCoins = 0
    /// The collage: up to 6 of the week's pulls, rarest first — kept cards with their picture, then the rarest other
    /// pulls as coloured tiles.
    var collage: [CollageTile] = []

    @MainActor static func make(_ e: Engine) -> WeekRecap {
        var r = WeekRecap()
        let cal = Calendar.current
        for n in 0..<7 {
            guard let d = cal.date(byAdding: .day, value: -n, to: Date()), let day = e.days[DayStats.key(d)] else { continue }
            r.quests += day.value(0); r.merged += day.value(1); r.trades += day.value(2)
            r.offers += day.value(3); r.rerolls += day.value(4); r.sold += day.value(5)
        }
        r.from = cal.startOfDay(for: cal.date(byAdding: .day, value: -6, to: Date()) ?? Date())
        let since = r.from.timeIntervalSince1970
        let pulls = e.history.filter { $0.t >= since && $0.action != "received" }
        r.drops = pulls.count
        r.coinsSpent = pulls.reduce(0) { $0 + $1.cost }
        r.coinsFromSales = pulls.filter { $0.action == "sold" }.reduce(0) { $0 + ($1.sell ?? 0) }
        let rank = { (x: String) in e.cats.rarities.firstIndex { $0.name == x } ?? -1 }
        let hex = { (x: String) in e.cats.rarities.first { $0.name == x }?.color ?? "#8B8FA3" }
        let kept = e.showcase.filter { $0.date >= r.from }
            .sorted { (rank($0.rarity) + ($0.shiny ? 3 : 0)) > (rank($1.rarity) + ($1.shiny ? 3 : 0)) }
        r.collage = kept.prefix(6).map { CollageTile(title: $0.title, artist: $0.artist, rarity: $0.rarity, hex: hex($0.rarity), url: $0.displayURL, shiny: $0.shiny) }
        if r.collage.count < 6 {
            let have = Set(r.collage.map { squash($0.title) + "|" + squash($0.artist) })
            var seen = have
            let rest = e.history.filter { $0.t >= since }.sorted { rank($0.rarity) > rank($1.rarity) }
                .filter { seen.insert(squash($0.title) + "|" + squash($0.artist)).inserted }
            r.collage += rest.prefix(6 - r.collage.count).map { CollageTile(title: $0.title, artist: $0.artist, rarity: $0.rarity, hex: hex($0.rarity), url: nil, shiny: false) }
        }
        let prizes = e.eventRewards.filter { $0.date >= r.from }
        r.prizes = prizes.count
        r.prizeCoins = prizes.filter { $0.kind == "coins" }.compactMap(\.amount).reduce(0, +)
        r.xp = XPTracker.shared.gained(days: 7)
        return r
    }
}

/// One piece of the weekly collage.
struct CollageTile {
    var title: String, artist: String, rarity: String, hex: String
    var url: URL?
    var shiny: Bool
}

/// Up to 6 pulls scattered like photos on a table: slightly turned, overlapping, the rarest biggest and on top.
struct PullCollage: View {
    let tiles: [CollageTile]
    // (x, y, size, turn) — biggest first; the first tile (rarest) takes the biggest spot and is drawn last.
    private let slots: [(CGFloat, CGFloat, CGFloat, Double)] = [
        (128, 118, 104, -3), (60, 62, 88, -8), (196, 56, 84, 6), (54, 166, 80, 5), (204, 170, 80, -6), (132, 30, 70, 2)]
    var body: some View {
        ZStack {
            ForEach(Array(tiles.prefix(6).enumerated()).reversed(), id: \.offset) { i, t in
                let s = slots[i]
                tile(t, size: s.2)
                    .rotationEffect(.degrees(s.3))
                    .position(x: s.0, y: s.1)
            }
        }
        .frame(width: 256, height: 220)
    }
    private func tile(_ t: CollageTile, size: CGFloat) -> some View {
        let c = Color(hex: t.hex)
        let shape = RoundedRectangle(cornerRadius: size * 0.12, style: .continuous)
        return ZStack(alignment: .bottomLeading) {
            if let u = t.url, let img = ThumbCache.image(u) {
                // Tall cards (Epic, Moment): show the top of the art, not the title printed lower down.
                Image(nsImage: img).resizable().scaledToFill().frame(width: size, height: size, alignment: .top).clipped()
            } else {
                LinearGradient(colors: [c.opacity(0.85), c.mix(.black, 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.rarity.uppercased()).font(.system(size: 8, weight: .heavy, design: .rounded)).foregroundStyle(.white.opacity(0.8))
                    Text(t.title).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white).lineLimit(2)
                    Text(t.artist).font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                .padding(7)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(t.shiny ? Color(hex: "#FFD25A") : .white.opacity(0.85), lineWidth: t.shiny ? 2.5 : 2))
        .shadow(color: .black.opacity(0.5), radius: 8, y: 4)
        .shadow(color: c.opacity(0.35), radius: 10)
    }
}

/// "Your week" as a card that can be saved as a picture and shared.
struct WeekRecapCard: View {
    let r: WeekRecap
    var body: some View {
        let range = "\(r.from.formatted(.dateTime.day().month(.abbreviated))) – \(r.to.formatted(.dateTime.day().month(.abbreviated)))"
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your week").font(Theme.display(30)).foregroundStyle(Theme.ink)
                    Text("Soundmap · \(range)").font(.callout.weight(.semibold)).foregroundStyle(Theme.muted)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(r.quests.formatted()).font(.system(size: 54, weight: .heavy, design: .rounded)).foregroundStyle(Theme.accent)
                    Text("quests").font(.title3.weight(.bold)).foregroundStyle(Theme.ink)
                }
                let stats: [(String, String)] = [
                    (r.merged.formatted(), "songs merged"), (r.xp > 0 ? "+\(r.xp.formatted())" : "—", "XP"),
                    (r.drops.formatted(), "drops pulled"), (r.trades.formatted(), "trades"),
                    (r.coinsSpent.formatted(), "coins spent"), (r.coinsFromSales.formatted(), "coins from sales"),
                    (r.offers.formatted(), "offers posted"), (r.prizes > 0 ? "\(r.prizes)" : "—", "event prizes")]
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 130), alignment: .leading)], alignment: .leading, spacing: 12) {
                    ForEach(stats, id: \.1) { s in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.0).font(.system(size: 19, weight: .bold, design: .rounded)).foregroundStyle(Theme.ink).monospacedDigit()
                            Text(LocalizedStringKey(s.1)).font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                }
                // Where the app comes from: a link here, plain text on a saved picture.
                Link(destination: URL(string: "https://github.com/ZephyrPotts/soundmap-stat-tools")!) {
                    HStack(spacing: 4) {
                        Image(systemName: "link").font(.system(size: 9, weight: .semibold))
                        Text("github.com/ZephyrPotts/soundmap-stat-tools").lineLimit(1)
                    }
                    .fixedSize()
                    .font(.caption2).foregroundStyle(Theme.muted.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help("Open the Soundmap Stat Tools page on GitHub")
            }
            Spacer(minLength: 0)
            if !r.collage.isEmpty {
                VStack(spacing: 6) {
                    PullCollage(tiles: r.collage)
                    Text("This week's pulls").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(24)
        .background(
            ZStack {
                Theme.base
                RadialGradient(colors: [Theme.accent.opacity(0.22), .clear], center: .topLeading, startRadius: 10, endRadius: 420)
                RadialGradient(colors: [Color(hex: "#7B4DFF").opacity(0.16), .clear], center: .bottomTrailing, startRadius: 10, endRadius: 380)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }

    /// Renders the card to a PNG and asks where to save it.
    @MainActor static func save(_ r: WeekRecap) {
        let v = WeekRecapCard(r: r).frame(width: 720).padding(20).background(Theme.base).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: v); renderer.scale = 2
        guard let img = renderer.cgImage else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Soundmap week \(DayStats.key(Date())).png"
        guard panel.runModal() == .OK, let url = panel.url,
              let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
}

/// Every recent drop as a bar coloured by rarity (rarer = taller); kept cards show their picture above their bar.
struct PullTimeline: View {
    @ObservedObject var e: Engine
    @State private var hovered: Int?
    var body: some View {
        let pulls = Array(e.history.filter { $0.action != "received" }.suffix(160))
        let rank = { (x: String) in e.cats.rarities.firstIndex { $0.name == x } ?? 0 }
        let pics = Dictionary(e.showcase.map { (squash($0.title) + "|" + squash($0.artist), $0) }, uniquingKeysWith: { a, _ in a })
        let lastEpic = pulls.lastIndex { ShowcaseItem.isTallRarity($0.rarity) || $0.rarity.lowercased().hasPrefix("lyric") }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Pull timeline").font(Theme.heading).foregroundStyle(Theme.ink)
                Text(pulls.isEmpty ? "Your drops will line up here." : "Last \(pulls.count) drops · \(lastEpic.map { "\(pulls.count - 1 - $0) since the last Epic, Moment or Lyrics" } ?? "no Epic, Moment or Lyrics yet")")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
                if let i = hovered, i < pulls.count {
                    let p = pulls[i]
                    Text("\(p.title) — \(p.artist) · \(p.rarity)\(p.action == "sold" ? " · sold" : "")")
                        .font(.callout.weight(.semibold)).foregroundStyle(e.color(rarity: p.rarity)).lineLimit(1)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(Array(pulls.enumerated()), id: \.offset) { i, p in
                            let k = squash(p.title) + "|" + squash(p.artist)
                            VStack(spacing: 4) {
                                if let pic = pics[k], let img = ThumbCache.image(pic.displayURL) {
                                    Image(nsImage: img).resizable().scaledToFill().frame(width: 30, height: 30)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(e.color(rarity: p.rarity), lineWidth: 1.5))
                                        .shadow(color: e.color(rarity: p.rarity).opacity(0.7), radius: 5)
                                }
                                Capsule().fill(e.color(rarity: p.rarity).opacity(p.action == "sold" ? 0.45 : 1))
                                    .frame(width: 6, height: 12 + 48 * CGFloat(min(rank(p.rarity), 4)) / 4)
                                    .scaleEffect(hovered == i ? 1.25 : 1, anchor: .bottom)
                            }
                            .id(i)
                            .onHover { h in
                                if h { hovered = i; Haptic.tap() } else if hovered == i { hovered = nil }
                            }
                        }
                    }
                    .frame(height: 104, alignment: .bottom)
                    .padding(.horizontal, 4)
                    .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovered)
                }
                .onAppear { proxy.scrollTo(pulls.count - 1, anchor: .trailing) }
            }
        }
        .padding(20)
        .hoverCard(.purple, radius: 22, lift: 1.004)
    }
}

/// Artists the bot knows are full, or a spot or two from full: how close, and what it has done about it.
struct ArtistMetersCard: View {
    var body: some View {
        let notes = ArtistBook.shared.notes.values.sorted { a, b in
            (a.room ?? 0, a.name.lowercased()) < (b.room ?? 0, b.name.lowercased())
        }
        Card(title: "Artists near a full catalog", icon: "person.crop.circle.badge.checkmark", tint: .orange) {
            if notes.isEmpty {
                Text("When an artist's catalog fills up, the bot remembers them here and keeps room by selling.").font(.callout).subtle()
            } else {
                VStack(spacing: 8) {
                    ForEach(notes, id: \.name) { n in
                        let free = min(2, max(0, n.room ?? 0))
                        HStack(spacing: 12) {
                            Text(n.name).font(.callout.weight(.semibold)).lineLimit(1).frame(width: 150, alignment: .leading)
                            HStack(spacing: 3) {
                                ForEach(0..<3, id: \.self) { i in
                                    Capsule().fill(i < 3 - free ? (free == 0 ? Color.orange : Theme.accent) : Color.white.opacity(0.1))
                                        .frame(width: 22, height: 7)
                                }
                            }
                            Text(free == 0 ? "Full" : "\(free) spot\(free == 1 ? "" : "s") free")
                                .font(.caption.weight(.bold)).foregroundStyle(free == 0 ? .orange : Theme.accent).frame(width: 80, alignment: .leading)
                            if n.noSellableAt != nil {
                                Text("nothing to sell").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.red.opacity(0.18))).foregroundStyle(.red)
                            }
                            Spacer()
                            Text("\(n.soldFromCollection) sold · \(n.rewardsSold) rewards sold · \(n.rewardsKept) kept · \(n.questsDone) quests")
                                .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                    }
                }
            }
        }
    }
}
