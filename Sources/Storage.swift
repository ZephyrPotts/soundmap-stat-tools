// Soundmap Stat Tools — Storage.swift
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

// MARK: - Saved settings

enum Store {
    static let d: UserDefaults = { let d = UserDefaults.standard; migrateSafeDefaults(d); return d }()

    /// v1.0: anything that sells, trades, posts or spends now starts OFF for new users. Installs from before
    /// keep the behaviour they had: their old defaults are written down once, before the new ones apply.
    private static func migrateSafeDefaults(_ d: UserDefaults) {
        guard d.object(forKey: "migratedSafeDefaults") == nil else { return }
        let existing = ["lifeQuests", "lifePulls", "mode", "targetApp"].contains { d.object(forKey: $0) != nil }
        if existing {
            let old: [String: Any] = ["sellDuringCooldown": true, "sellDuplicates": true, "openUnreadable": true,
                                      "sellFromCollection": true, "inboxOn": true, "listOn": true]
            for (k, v) in old where d.object(forKey: k) == nil { d.set(v, forKey: k) }
        }
        d.set(true, forKey: "migratedSafeDefaults")
    }

    static func int(_ k: String, _ def: Int) -> Int { d.object(forKey: k) as? Int ?? def }
    static func dbl(_ k: String, _ def: Double) -> Double { d.object(forKey: k) as? Double ?? def }
    static func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }
    static func str(_ k: String, _ def: String) -> String { d.string(forKey: k) ?? def }
    static func counts(_ k: String) -> [String: Int] { (d.dictionary(forKey: k) as? [String: Int]) ?? [:] }
    static func set(_ v: Any?, _ k: String) { d.set(v, forKey: k) }
}

// MARK: - Live screen feed (faster than taking a screenshot every scan)

final class FrameFeed: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "soundmaptools.feed")
    private let lock = NSLock()
    private var frame: CGImage?
    private var frameAt = Date.distantPast
    private var windowID: CGWindowID = 0
    private var size: CGSize = .zero

    var latest: CGImage? { lock.lock(); defer { lock.unlock() }; return frame }
    /// Seconds since the feed last delivered a frame (the stream only sends one when the window changes).
    var age: TimeInterval { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(frameAt) }

    func ensure(for win: SCWindow) async throws {
        if stream != nil, windowID == win.windowID, size == win.frame.size { return }
        await stop()
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(win.frame.width * scale)
        cfg.height = Int(win.frame.height * scale)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 12)   // the bot reads ~5×/s; 12 fps keeps every read fresh
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = false
        cfg.queueDepth = 6         // room for the frames the bot holds on to (the last read, the pixel cache)
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        lock.withLock { frame = nil }
        stream = s; windowID = win.windowID; size = win.frame.size
    }

    func stop() async {
        if let s = stream { try? await s.stopCapture() }
        stream = nil; windowID = 0
    }

    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid, let pb = sb.imageBuffer else { return }
        if let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
           let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) != .complete { return }
        var img: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &img)
        guard let img else { return }
        lock.lock(); frame = img; frameAt = Date(); lock.unlock()
    }

    func stream(_ s: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.stream = nil; self.windowID = 0 }
    }
}

// MARK: - Pull history (one line per pull, used for duplicates and coin economics)

struct Pull: Codable {
    var t: Double
    var cost: Int
    var rarity: String
    var genre: String
    var title: String
    var artist: String
    var sell: Int?
    var action: String      // "collected" or "sold"
}

/// One run, written when it stops (runs.jsonl next to the log).
struct RunSummary: Codable, Identifiable {
    var start: Date, end: Date
    var mode: String
    var quests = 0, merged = 0, trades = 0, offers = 0, rerolls = 0, sold = 0, soldCoins = 0, spent = 0
    var shinies = 0, popups = 0, tapFixes = 0
    var why = ""
    var pulls: Int? = nil          // drops pulled (older runs don't have it)
    /// Run health: misread screens, unknown screens, refused taps, times it recovered by itself (older runs: nil).
    var misreads: Int? = nil, unknown: Int? = nil, refused: Int? = nil, recovered: Int? = nil
    /// 100 = a clean run. Each problem costs points, scaled per hour so long runs aren't punished for being long.
    var health: Int? {
        guard let m = misreads, let u = unknown, let r = refused, let c = recovered else { return nil }
        let hours = max(1, duration / 3600)
        return max(0, min(100, 100 - Int((Double(m * 2 + u * 4 + r * 8 + c * 3) / hours).rounded())))
    }
    var healthText: String? {
        guard let h = health else { return nil }
        var bits: [String] = []
        if let m = misreads, m > 0 { bits.append("\(m) misread\(m == 1 ? "" : "s")") }
        if let u = unknown, u > 0 { bits.append("\(u) unknown screen\(u == 1 ? "" : "s")") }
        if let r = refused, r > 0 { bits.append("\(r) refused tap\(r == 1 ? "" : "s")") }
        if let c = recovered, c > 0 { bits.append("\(c) recover\(c == 1 ? "y" : "ies")") }
        return "Health \(h)" + (bits.isEmpty ? " · clean run" : " · " + bits.joined(separator: ", "))
    }
    var id: Date { start }
    var duration: TimeInterval { end.timeIntervalSince(start) }
    var durationText: String {
        let m = Int(duration / 60)
        return m >= 60 ? "\(m / 60) h \(m % 60) min" : m > 0 ? "\(m) min" : "\(Int(duration)) s"
    }
    var perHour: Int { duration > 60 ? Int(Double(quests) / duration * 3600) : 0 }
    /// The non-zero numbers, in a fixed order.
    var parts: [(String, Int)] {
        [("drops pulled", pulls ?? 0), ("coins spent", spent),
         ("quests", quests), ("songs merged", merged), ("trades", trades), ("offers posted", offers), ("re-rolls", rerolls),
         ("sold", sold), ("shinies", shinies), ("popups handled", popups), ("tap fixes", tapFixes)].filter { $0.1 > 0 }
    }
    var line: String {
        let p = parts.map { "\($0.1) \($0.0)" }
        return "\(durationText) · " + (p.isEmpty ? "nothing done" : p.joined(separator: " · ")) + (health.map { " · health \($0)" } ?? "")
    }
}

enum Runs {
    static var url: URL { Categories.fileURL.deletingLastPathComponent().appendingPathComponent("runs.jsonl") }
    static func load() -> [RunSummary] {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = JSONDecoder()
        return s.split(separator: "\n").compactMap { try? dec.decode(RunSummary.self, from: Data($0.utf8)) }.suffix(200)
    }
    static func append(_ r: RunSummary) {
        guard var line = try? JSONEncoder().encode(r) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: url) }
    }
}

/// Lifetime totals at the start and end of each day; a day's numbers are end − start.
struct DayStat: Codable {
    var start: [Int]
    var end: [Int]
    func value(_ i: Int) -> Int { i < end.count && i < start.count ? max(0, end[i] - start[i]) : 0 }
}

enum DayStats {
    static let metrics = ["Quests", "Songs merged", "Trades", "Offers", "Re-rolls", "Sold"]
    static func key(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d) }
    static func load() -> [String: DayStat] {
        guard let data = Store.d.data(forKey: "dayStats") else { return [:] }
        return (try? JSONDecoder().decode([String: DayStat].self, from: data)) ?? [:]
    }
    static func save(_ days: [String: DayStat]) {
        let keep = days.keys.sorted().suffix(90)
        let trimmed = days.filter { keep.contains($0.key) }
        if let data = try? JSONEncoder().encode(trimmed) { Store.set(data, "dayStats") }
    }
}

/// What the bot has learned about each artist's catalog (artists.json next to the log), so it remembers between runs
/// which artists are full or only a couple of songs from full — and keeps selling their rewards to stay that way.
struct ArtistNote: Codable {
    var name: String
    /// Songs of room the bot made by selling (the catalog is this many songs from full). nil = not known.
    var room: Int?
    var fullSeen: Date?
    var fullCount = 0
    var soldFromCollection = 0
    var rewardsSold = 0
    var rewardsKept = 0
    var questsDone = 0
    var noSellableAt: Date?
    var updated = Date()
}

@MainActor final class ArtistBook {
    static let shared = ArtistBook()
    static var url: URL { Categories.fileURL.deletingLastPathComponent().appendingPathComponent("artists.json") }
    private(set) var notes: [String: ArtistNote] = [:]
    init() {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: Self.url), let n = try? dec.decode([String: ArtistNote].self, from: d) { notes = n }
    }
    func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(notes) { try? d.write(to: Self.url, options: .atomic) }
    }
    private func edit(_ artist: String, _ f: (inout ArtistNote) -> Void) {
        let k = squash(artist); guard !k.isEmpty, artist != "Current quest" else { return }
        var n = notes[k] ?? ArtistNote(name: artist)
        f(&n); n.updated = Date(); notes[k] = n; save()
    }
    func note(_ artist: String) -> ArtistNote? { notes[squash(artist)] }
    /// "No track found": every song of theirs is collected.
    func catalogFull(_ a: String) { edit(a) { $0.fullSeen = Date(); $0.fullCount += 1; $0.room = 0 } }
    /// Sold n songs from their collection: they're n songs from full again.
    func madeRoom(_ a: String, _ n: Int) { edit(a) { $0.room = n; $0.soldFromCollection += n; $0.noSellableAt = nil } }
    /// A reward sold straight away keeps the room as it was.
    func rewardSold(_ a: String) { edit(a) { $0.rewardsSold += 1 } }
    /// A reward kept fills one of the free spots. Returns the room left (nil = not tracked).
    @discardableResult func rewardKept(_ a: String) -> Int? {
        guard note(a) != nil else { return nil }
        var left: Int?
        edit(a) { $0.rewardsKept += 1; if let r = $0.room { $0.room = max(0, r - 1); left = $0.room } }
        return left
    }
    func questDone(_ a: String) { guard note(a) != nil else { return }; edit(a) { $0.questsDone += 1 } }
    func noSellable(_ a: String) { edit(a) { $0.noSellableAt = Date() } }
    /// Full, or two songs or fewer from full: their quest rewards should be sold to keep the quests going.
    func nearFull(_ a: String) -> Bool {
        guard let n = note(a) else { return false }
        return n.fullSeen != nil || (n.room ?? 99) <= 2
    }
    var nearFullCount: Int { notes.values.filter { $0.fullSeen != nil || ($0.room ?? 99) <= 2 }.count }
    func forget() { notes = [:]; save() }
}

/// One line per quest event (quests.jsonl next to the log): what was tried, what happened and why — data the bot
/// (and you) can look back on.
enum QuestLog {
    static var url: URL { Categories.fileURL.deletingLastPathComponent().appendingPathComponent("quests.jsonl") }
    static func add(_ fields: [String: Any]) {
        var f = fields; f["t"] = Int(Date().timeIntervalSince1970)
        guard JSONSerialization.isValidJSONObject(f), var line = try? JSONSerialization.data(withJSONObject: f, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: url) }
    }
}

enum History {
    static var url: URL { Categories.fileURL.deletingLastPathComponent().appendingPathComponent("pulls.jsonl") }
    static func load() -> [Pull] {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = JSONDecoder()
        return s.split(separator: "\n").compactMap { try? dec.decode(Pull.self, from: Data($0.utf8)) }
    }
    static func append(_ p: Pull) {
        guard var line = try? JSONEncoder().encode(p) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: url) }
    }
    static func clear() { try? FileManager.default.removeItem(at: url) }
}

func songKey(_ title: String?, _ artist: String?) -> String? {
    guard let t = title, !squash(t).isEmpty else { return nil }
    return squash(t) + "|" + squash(artist ?? "")
}

struct Economics: Identifiable {
    let rarity: String
    let pulls: Int
    let avgCost: Int?
    let avgSell: Int?
    var id: String { rarity }
    var net: Int? { avgSell.flatMap { s in avgCost.map { s - $0 } } }
}
