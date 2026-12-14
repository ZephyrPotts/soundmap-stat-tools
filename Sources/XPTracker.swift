// Soundmap Stat Tools — XPTracker.swift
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

// MARK: - XP tracker


/// XP values from Soundmap's "How to gain XPs" list. Song XP only counts for songs collected from a map drop or loot box.
enum XP {
    static let quest = 20, newArtist = 20, newTrader = 20, shiny = 300
    static func song(_ rarity: String, shiny: Bool) -> Int {
        let r = rarity.lowercased()
        let base: Int
        switch true {
        case r == "common": base = 15
        case r == "uncommon": base = 30
        case r == "rare": base = 80
        case r.hasPrefix("edition"): base = 120
        case r.hasPrefix("shin"): base = 300
        case r.hasPrefix("moment"): base = 450
        case r.hasPrefix("lyric"): base = 600
        case r.hasPrefix("epic"): base = 800
        default: base = 0
        }
        return shiny ? max(base, XP.shiny) : base
    }
}

/// What the Level & Rank screen showed when you uploaded it.
struct XPSnapshot: Codable, Equatable {
    var level: Int
    var xpToLevel: Int           // "189495xp to level up"
    var progress: Double         // the green bar, 0…1
    var at: Date
    /// XP from one level to the next, worked out from what's left and how full the bar is.
    var levelSize: Int? { progress > 0.02 && progress < 0.98 ? Int((Double(xpToLevel) / (1 - progress)).rounded()) : nil }
}

struct XPPoint: Codable { var at: Date; var xp: Int }

struct XPGain: Codable, Identifiable, Equatable {
    var id = UUID()
    var at: Date
    var xp: Int
    var source: String           // Drops / Quests / Trades
    var detail: String
}

/// Keeps your level up to date between screenshots by adding the XP of everything the bot does (xp.json in the data folder).
@MainActor final class XPTracker: ObservableObject {
    static let shared = XPTracker()
    static var url: URL { Categories.dataFolder.appendingPathComponent("xp.json") }
    private struct Saved: Codable {
        var snapshot: XPSnapshot?; var gained: Int; var bySource: [String: Int]; var recent: [XPGain]; var lastCheck: String?
        var doubleUntil: Date?; var pro: Bool?
        var eventXP: Int?; var history: [XPPoint]?
    }

    @Published private(set) var snapshot: XPSnapshot?
    @Published private(set) var gained = 0                 // since the screenshot
    @Published private(set) var bySource: [String: Int] = [:]
    @Published private(set) var recent: [XPGain] = []
    @Published private(set) var lastGain: XPGain?
    /// How close the last estimate was when a new screenshot came in.
    @Published private(set) var lastCheck: String?
    /// A Double XP event is on until then (read from the map's "DOUBLE XP HOUR · 08:36:44 Left" banner).
    @Published private(set) var doubleUntil: Date?
    /// Soundmap Pro earns 1.3× the free-user XP normally (2.6× during Double XP).
    @Published var pro = false { didSet { save() } }
    /// XP gained during the current (or last) Double XP event.
    @Published private(set) var eventXP = 0
    /// Total XP gained over time (one point per gain, last 30 days) — for the forecast and the weekly recap.
    private(set) var history: [XPPoint] = []

    var doubleActive: Bool { (doubleUntil ?? .distantPast) > Date() }
    var multiplier: Double { (pro ? 1.3 : 1) * (doubleActive ? 2 : 1) }
    var multiplierText: String { let m = multiplier; return m == m.rounded() ? "\(Int(m))×" : String(format: "%.1f×", m) }

    /// The banner was seen; `left` is its countdown, if it could be read. Returns true when the event just started.
    @discardableResult func sawDoubleXP(left: TimeInterval?) -> Bool {
        let wasOn = doubleActive
        if !wasOn { eventXP = 0 }
        let until = Date().addingTimeInterval(left ?? 600)       // no countdown read: assume it runs 10 more minutes
        if left != nil || !wasOn || until > (doubleUntil ?? .distantPast) {
            if abs(until.timeIntervalSince(doubleUntil ?? .distantPast)) > 20 { doubleUntil = until; save() }
        }
        return !wasOn
    }

    /// "DOUBLE XP HOUR · 08:36:44 Left": nil when there's no banner, otherwise the time left (nil if unreadable).
    nonisolated static func doubleXPBanner(_ hits: [TextHit]) -> TimeInterval?? {
        guard let b = hits.first(where: { $0.low.contains("double xp") && !$0.low.contains("event") }) else { return nil }
        let row = hits.filter { abs($0.box.midY - b.box.midY) < 0.02 }.map(\.text).joined(separator: " ")
        guard let m = row.range(of: #"(\d{1,3}):(\d{2}):(\d{2})"#, options: .regularExpression) else { return .some(nil) }
        let p = row[m].split(separator: ":").compactMap { Double($0) }
        guard p.count == 3 else { return .some(nil) }
        return .some(p[0] * 3600 + p[1] * 60 + p[2])
    }

    init() {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: Self.url), let v = try? dec.decode(Saved.self, from: d) {
            snapshot = v.snapshot; gained = v.gained; bySource = v.bySource; recent = v.recent; lastCheck = v.lastCheck
            doubleUntil = v.doubleUntil; pro = v.pro ?? false; eventXP = v.eventXP ?? 0; history = v.history ?? []
        }
    }
    func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(Saved(snapshot: snapshot, gained: gained, bySource: bySource, recent: recent, lastCheck: lastCheck, doubleUntil: doubleUntil, pro: pro,
                                         eventXP: eventXP, history: history)) {
            try? d.write(to: Self.url, options: .atomic)
        }
    }

    var hasSnapshot: Bool { snapshot != nil }
    /// XP still needed for the next level (0 once the estimate says you've levelled up).
    var remaining: Int { max(0, (snapshot?.xpToLevel ?? 0) - gained) }
    var levelledUp: Bool { snapshot.map { gained >= $0.xpToLevel } ?? false }
    /// The bar as it should look now.
    var progress: Double {
        guard let s = snapshot else { return 0 }
        guard let size = s.levelSize, size > 0 else { return levelledUp ? 1 : s.progress }
        return min(1, max(0, 1 - Double(remaining) / Double(size)))
    }
    var level: Int? { snapshot.map { levelledUp ? $0.level + 1 : $0.level } }

    /// XP per hour lately: everything gained over the last 7 days (or since the screenshot), divided by the hours that
    /// passed — idle time included, so it's your real pace. Nil until there's at least an hour of data.
    var ratePerHour: Double? {
        guard let s = snapshot else { return nil }
        let since = max(s.at, Date().addingTimeInterval(-7 * 86400))
        let hours = Date().timeIntervalSince(since) / 3600
        let sum = history.filter { $0.at >= since }.reduce(0) { $0 + $1.xp }
        guard hours >= 1, sum > 0 else { return nil }
        return Double(sum) / hours
    }
    /// "about 3 days" until the next level at the current pace.
    var forecast: String? {
        guard !levelledUp, let r = ratePerHour, r > 0 else { return nil }
        let h = Double(remaining) / r
        if h < 1 { return "under an hour" }
        if h < 48 { return "about \(Int(h.rounded())) h" }
        if h < 24 * 60 { return "about \(Int((h / 24).rounded())) days" }
        return "over 2 months"
    }
    /// XP gained in the last n days (from the history).
    func gained(days: Int) -> Int { history.filter { $0.at > Date().addingTimeInterval(-Double(days) * 86400) }.reduce(0) { $0 + $1.xp } }

    func add(_ base: Int, _ source: String, _ detail: String) {
        guard base > 0 else { return }
        // Soundmap's table is the free-user base: Pro earns 1.3×, and a Double XP event doubles it.
        let m = multiplier
        let xp = Int((Double(base) * m).rounded())
        let g = XPGain(at: Date(), xp: xp, source: source, detail: m == 1 ? detail : "\(detail) · \(multiplierText)")
        gained += xp; bySource[source, default: 0] += xp
        if doubleActive { eventXP += xp }
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        history = history.filter { $0.at > cutoff } + [XPPoint(at: Date(), xp: xp)]
        recent.insert(g, at: 0); if recent.count > 40 { recent.removeLast(recent.count - 40) }
        lastGain = g
        save()
    }

    /// A new screenshot replaces the estimate; if it's the same level, says how far off the estimate was.
    func use(_ s: XPSnapshot) {
        if let old = snapshot, old.level == s.level {
            let predicted = max(0, old.xpToLevel - gained)
            let diff = s.xpToLevel - predicted
            lastCheck = diff == 0 ? "Last estimate was exact" :
                "Last estimate was \(abs(diff).formatted()) XP \(diff > 0 ? "too high" : "too low") (\(gained.formatted()) XP tracked)"
        } else { lastCheck = nil }
        snapshot = s; gained = 0; bySource = [:]; recent = []; lastGain = nil
        save()
    }
    func forget() { snapshot = nil; gained = 0; bySource = [:]; recent = []; lastGain = nil; lastCheck = nil; save() }

    /// Reads a Level & Rank screenshot: the level, XP to level up and the bar.
    nonisolated static func read(_ img: CGImage) -> XPSnapshot? {
        guard let hits = try? recognizeText(in: img) else { return nil }
        func num(_ t: String) -> Int? {
            let d = t.filter(\.isNumber); return d.isEmpty || d.count > 9 ? nil : Int(d)
        }
        /// The big number just above a label ("218" over "Personal Level").
        func numberAbove(_ key: String) -> Int? {
            guard let l = hits.first(where: { $0.low.contains(key) }) else { return nil }
            return hits.filter { $0.box.midY > l.box.midY && $0.box.midY < l.box.midY + 0.12 && num($0.text) != nil
                && $0.text.filter(\.isLetter).count <= 1 }
                .min { $0.box.midY < $1.box.midY }.flatMap { num($0.text) }
        }
        guard let level = numberAbove("personal level"),
              let toGo = hits.first(where: { $0.low.contains("to level up") }), let xp = num(toGo.text.components(separatedBy: "xp").first ?? "")
        else { return nil }
        // The bar sits between "Lv. 218" and "Lv. 219": count green against white along its middle row.
        var progress = 0.5
        let lv = hits.filter { $0.low.hasPrefix("lv") }.sorted { $0.box.midX < $1.box.midX }
        if lv.count >= 2, let a = lv.first, let b = lv.last {
            let W = img.width, H = img.height, px = rgba(img)
            let y = Int((1 - (a.box.midY + b.box.midY) / 2) * Double(H))
            let x0 = Int(a.box.maxX * Double(W)) + 4, x1 = Int(b.box.minX * Double(W)) - 4
            var green = 0, white = 0, lastGreen = x0
            if y >= 0 && y < H && x1 > x0 {
                for x in x0..<x1 {
                    let i = (y * W + x) * 4
                    let r = Int(px[i]), g = Int(px[i + 1]), bl = Int(px[i + 2])
                    if g > r + 40 && g > bl + 40 && g > 120 { green += 1; lastGreen = x }
                    else if r > 200 && g > 200 && bl > 200 { white += 1 }
                }
            }
            if green + white > 20 { progress = Double(green) / Double(green + white); _ = lastGreen }
        }
        return XPSnapshot(level: level, xpToLevel: xp, progress: progress, at: Date())
    }
}

/// What past quests say about each kind of merge quest ("Merge # uncommon K-Pop songs that start with letter _"):
/// how often you had the songs. Built from quests.jsonl and kept up to date as the bot plays. Hopeless kinds are
/// tried last (and, with Trader+, re-rolled straight away instead of being tried first).
@MainActor final class QuestStats {
    static let shared = QuestStats()
    private(set) var stats: [String: (tries: Int, fails: Int)] = [:]

    init() {
        guard let text = try? String(contentsOf: QuestLog.url, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let ev = o["event"] as? String, let q = (o["title"] as? String) ?? (o["quest"] as? String) else { continue }
            if ev == "done" { add(q, failed: false) }
            else if ev == "skipped", let why = o["why"] as? String, QuestStats.isNoSongs(why) { add(q, failed: true) }
        }
    }
    static func isNoSongs(_ why: String) -> Bool { why.contains("matching songs") || why.contains("not enough") }
    /// The quest with its numbers and letters blanked out, so "Merge 3 … letter "F"" and "Merge 5 … letter "T"" count as one kind.
    nonisolated static func pattern(_ req: String) -> String {
        var t = req.lowercased()
        t = t.replacingOccurrences(of: #""[^"]*""#, with: "\"_\"", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\d+"#, with: "#", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }
    func add(_ req: String, failed: Bool) {
        guard req.lowercased().hasPrefix("merge") else { return }
        let k = Self.pattern(req)
        var v = stats[k] ?? (0, 0); v.tries += 1; if failed { v.fails += 1 }; stats[k] = v
    }
    /// Share of past tries without enough songs (nil with fewer than 3 tries).
    func failRate(_ req: String) -> Double? {
        guard let v = stats[Self.pattern(req)], v.tries >= 3 else { return nil }
        return Double(v.fails) / Double(v.tries)
    }
    /// Never (or almost never) doable: 5+ tries, 90%+ without the songs.
    func hopeless(_ req: String) -> (Bool, Int) {
        guard let v = stats[Self.pattern(req)], v.tries >= 5 else { return (false, 0) }
        return (Double(v.fails) / Double(v.tries) >= 0.9, v.tries)
    }
}

extension XPTracker {
    /// Developer mode: ends a Double XP preview straight away.
    func endDoubleXPPreview() { doubleUntil = nil; save() }
}
