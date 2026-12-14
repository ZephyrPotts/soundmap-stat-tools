// Soundmap Stat Tools — Activity.swift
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

// MARK: - Activity events and reward pictures

enum EventKind: String, CaseIterable {
    case claim = "Claim", merge = "Merge", trade = "Trade", offer = "Offer", sell = "Sell", reroll = "Re-roll", skip = "Skip", problem = "Problem", other = "Other"
    static func of(_ s: String) -> EventKind {
        let l = s.lowercased()
        if s.contains("⚠︎") || l.hasPrefix("recovering") || l.hasPrefix("error") { return .problem }
        if l.contains("re-rolling") { return .reroll }
        if l.hasPrefix("selling") || l.contains("sold ") { return .sell }
        if l.contains("offer posted") || l.hasPrefix("posting offer") { return .offer }
        if s.contains("🤝") || l.contains("trade completed") || l.hasPrefix("accepting") || l.hasPrefix("declining") { return .trade }
        if l.hasPrefix("merging") || l.contains("merged") { return .merge }
        if l.contains("claim") || l.contains("collecting") || l.contains("unlocking") { return .claim }
        if l.hasPrefix("skipping") { return .skip }
        return .other
    }
    var color: Color {
        switch self {
        case .claim: return Color(red: 0.30, green: 0.76, blue: 0.54)
        case .merge: return Color(red: 0.62, green: 0.45, blue: 0.95)
        case .trade: return Color(red: 0.33, green: 0.60, blue: 0.98)
        case .offer: return Color(red: 0.96, green: 0.64, blue: 0.26)
        case .sell: return Color(red: 0.93, green: 0.80, blue: 0.30)
        case .reroll: return Color(red: 0.85, green: 0.45, blue: 0.80)
        case .skip: return Color(red: 0.55, green: 0.60, blue: 0.68)
        case .problem: return Color(red: 0.94, green: 0.36, blue: 0.36)
        case .other: return Color(red: 0.40, green: 0.45, blue: 0.52)
        }
    }
}

struct BotEvent: Identifiable { let id = UUID(); let date: Date; let kind: EventKind; let text: String }

/// A kept card (Epic, Lyrics, any rarity on the keep list, or a shiny) with its picture, saved for good.
struct ShowcaseItem: Codable, Identifiable, Hashable {
    var id: String
    var file: String
    var title: String
    var artist: String
    var rarity: String
    var genre: String
    var date: Date
    var source: String
    var shiny: Bool
    var tint: String          // the artwork's main colour, "#RRGGBB"
    var cardFile: String? = nil   // the whole card as the game showed it
    var tall: Bool? = nil         // Epic and Moment cards are tall full-art cards, not square art plus a strip
    /// The artwork square.
    var url: URL { file.hasPrefix("/") ? URL(fileURLWithPath: file) : Showcase.folder.appendingPathComponent(file) }
    var cardURL: URL { cardFile.map { Showcase.folder.appendingPathComponent($0) } ?? url }
    /// Epic and Moment cards fill the whole card with art (title, artist and chips sit on it), about 1 : 1.56.
    static func isTallRarity(_ r: String) -> Bool { let l = r.lowercased(); return l.hasPrefix("epic") || l.hasPrefix("moment") }
    var isTall: Bool { tall ?? ShowcaseItem.isTallRarity(rarity) }
    /// What the showcase shows: the whole tall card, or the artwork square.
    var displayURL: URL { isTall ? cardURL : url }
}

/// Showcase pictures live in the data folder (showcase/ + showcase.json), unlike quest-reward pictures,
/// which are temporary. Newest 400 kept.
enum Showcase {
    static var folder: URL { Categories.dataFolder.appendingPathComponent("showcase", isDirectory: true) }
    static var index: URL { Categories.dataFolder.appendingPathComponent("showcase.json") }
    static func load() -> [ShowcaseItem] {
        guard let d = try? Data(contentsOf: index) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return ((try? dec.decode([ShowcaseItem].self, from: d)) ?? []).filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }
    static func write(_ items: [ShowcaseItem]) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        if let d = try? enc.encode(items) { try? d.write(to: index, options: .atomic) }
    }
    /// Saves the artwork square (shown in the showcase) and the whole card as the game showed it, both shrunk.
    /// Returns the artwork file, the card file and the artwork's main colour.
    static func savePicture(_ img: CGImage, tall: Bool = false) -> (art: String, card: String, tint: String)? {
        let W = Double(img.width), H = Double(img.height)
        if tall {
            // The full-art card (Epic, Moment) spans most of the screen: keep all of it, title and chips included.
            guard let card = img.cropping(to: CGRect(x: W * 0.046, y: H * 0.171, width: W * 0.916, height: H * 0.654).integral) else { return nil }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let base = "\(f.string(from: Date()))-\(UUID().uuidString.prefix(6))"
            guard let c = write(card, maxWidth: 600, name: base + "-card.png") else { return nil }
            let mid = card.cropping(to: CGRect(x: 0, y: Double(card.height) * 0.1, width: Double(card.width), height: Double(card.height) * 0.55).integral) ?? card
            return (c, c, artworkTint(mid))
        }
        guard let card = img.cropping(to: CGRect(x: W * 0.07, y: H * 0.255, width: W * 0.86, height: H * 0.53).integral),
              let art = img.cropping(to: CGRect(x: W * 0.158, y: H * 0.308, width: W * 0.684, height: W * 0.684).integral) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let base = "\(f.string(from: Date()))-\(UUID().uuidString.prefix(6))"
        guard let a = write(art, maxWidth: 480, name: base + ".png"), let c = write(card, maxWidth: 560, name: base + "-card.png") else { return nil }
        return (a, c, artworkTint(art))
    }
    private static func write(_ img: CGImage, maxWidth: Int, name: String) -> String? {
        let w = min(maxWidth, img.width), h = Int(Double(img.height) * Double(w) / Double(img.width))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, small, nil)
        return CGImageDestinationFinalize(dest) ? name : nil
    }
    /// The artwork's main colour: the average of its colourful pixels (the art sits in the card's upper middle).
    static func artworkTint(_ img: CGImage) -> String {
        let W = Double(img.width), H = Double(img.height)
        guard let art = img.cropping(to: CGRect(x: W * 0.05, y: H * 0.05, width: W * 0.9, height: H * 0.9).integral) else { return "#5BD16E" }
        let px = rgba(art)
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for i in stride(from: 0, to: px.count, by: 16) {
            guard let (_, sat, v) = hsv(px[i], px[i + 1], px[i + 2]), sat > 0.3, v > 0.25 else { continue }
            r += Double(px[i]); g += Double(px[i + 1]); b += Double(px[i + 2]); n += 1
        }
        guard n > 20 else { return "#8B8FA3" }
        return String(format: "#%02X%02X%02X", Int(r / n), Int(g / n), Int(b / n))
    }
}

/// A prize from a seasonal event screen ("Christmas Reward Info": found an Ornament → won 100 coins), kept for good
/// in the data folder (events/ + event-rewards.json) and shown on the Stats page.
struct EventReward: Codable, Identifiable, Hashable {
    var id: String
    var date: Date
    var event: String          // "Christmas"
    var found: String?         // "Ornament"
    var prize: String          // "100 coins"
    var amount: Int?
    var kind: String           // coins / gems / tickets / song / other
    var file: String?
    var tint: String = "#E0453A"
    var url: URL? { file.map { EventRewards.folder.appendingPathComponent($0) } }
}

enum EventRewards {
    static var folder: URL { Categories.dataFolder.appendingPathComponent("events", isDirectory: true) }
    static var index: URL { Categories.dataFolder.appendingPathComponent("event-rewards.json") }
    static func load() -> [EventReward] {
        guard let d = try? Data(contentsOf: index) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([EventReward].self, from: d)) ?? []
    }
    static func write(_ items: [EventReward]) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted]
        if let d = try? enc.encode(items) { try? d.write(to: index, options: .atomic) }
    }
    /// The prize picture (the ornament / box in the middle of the screen), as a square. Returns the file and its colour.
    static func savePicture(_ img: CGImage) -> (file: String, tint: String)? {
        let W = Double(img.width), H = Double(img.height), side = W * 0.62
        guard let sq = img.cropping(to: CGRect(x: W * 0.19, y: H * 0.43 - side / 2, width: side, height: side).integral) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let w = min(360, sq.width), h = w
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(sq, in: CGRect(x: 0, y: 0, width: w, height: h))
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(f.string(from: Date()))-\(UUID().uuidString.prefix(6)).png"
        guard let small = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, small, nil)
        return CGImageDestinationFinalize(dest) ? (name, Showcase.artworkTint(small)) : nil
    }
}

/// An event reward screen, read from its text. Two pages: "You found an Ornament" (Continue), then
/// "Congratulations! You won 100 coins!" (Collect). Other events of the same shape ("… Reward Info") are read the same way.
/// "Re-roll with 🎟" on the prize page is never tapped.
struct EventScreen {
    enum Page: Equatable { case found(String), won(String), unknown }
    var event: String
    var page: Page
    var button: TextHit?

    static func read(_ hits: [TextHit]) -> EventScreen? {
        let title = hits.first { $0.box.midY > 0.82 && $0.low.contains("reward info") }
        let foundHit = hits.first { $0.low.hasPrefix("you found") }
        let wonHit = hits.first { $0.low.contains("you won") || $0.low.hasPrefix("you got ") || $0.low.hasPrefix("you received") }
        let congrats = hits.contains { $0.low.hasPrefix("congratulations") }
        guard title != nil || foundHit != nil || (wonHit != nil && congrats) else { return nil }
        // A song card ("Collect" under a title, artist and rarity chip) is handled elsewhere.
        if title == nil && hits.contains(where: { $0.low.hasPrefix("sell for") || $0.low == "trade" && $0.box.midY < 0.15 }) { return nil }
        var event = "Event"
        if let t = title {
            let name = t.text.replacingOccurrences(of: "reward info", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { event = name }
        }
        // The message can wrap: read the lines from the anchor down to just above the button.
        func message(from a: TextHit, after key: String) -> String {
            // Only centred text: the message is centred, while background art and animations sit off to the sides.
            let lines = hits.filter { $0.box.midY <= a.box.midY + 0.005 && $0.box.midY > a.box.midY - 0.06 && abs($0.box.midX - 0.5) < 0.2 }
                .sorted { $0.box.midY > $1.box.midY }.map(\.text).joined(separator: " ")
            var rest = lines
            if let r = rest.range(of: key, options: .caseInsensitive) { rest = String(rest[r.upperBound...]) }
            rest = rest.trimmingCharacters(in: CharacterSet.letters.union(.decimalDigits).inverted)
            for art in ["an ", "a "] where rest.lowercased().hasPrefix(art) { rest = String(rest.dropFirst(art.count)) }
            return rest.trimmingCharacters(in: .whitespaces)
        }
        let low = { (h: TextHit) in h.box.midY < 0.25 && h.box.midY > 0.065 }
        let page: Page
        var button: TextHit?
        let congratsHit = hits.first { $0.low.hasPrefix("congratulations") }
        if let w = wonHit ?? congratsHit.flatMap({ c in hits.contains { ["collect", "claim"].contains($0.low) } ? c : nil }) {
            // "You won 100 coins!" (or just "Congratulations!" with the prize on the next line).
            let key = ["you won", "you got", "you received"].first { w.low.contains($0) } ?? "congratulations"
            var prize = message(from: w, after: key)
            if let r = prize.range(of: "you won", options: .caseInsensitive) { prize = String(prize[r.upperBound...]).trimmingCharacters(in: .whitespaces) }
            page = .won(prize)
            button = hits.first { low($0) && ["collect", "claim", "continue", "ok"].contains($0.low) }
        } else if let f = foundHit {
            page = .found(message(from: f, after: "you found"))
            button = hits.first { low($0) && ["continue", "next", "open", "ok"].contains($0.low) }
        } else {
            page = .unknown
            button = hits.first { low($0) && ["continue", "collect", "claim"].contains($0.low) }
        }
        return EventScreen(event: event, page: page, button: button)
    }

    static func kind(of prize: String) -> String {
        let l = prize.lowercased()
        if l.contains("coin") { return "coins" }
        if l.contains("gem") || l.contains("diamond") { return "gems" }
        if l.contains("ticket") || l.contains("re-roll") || l.contains("reroll") { return "tickets" }
        if l.contains("song") || l.contains("card") || l.contains("drop") { return "song" }
        return "other"
    }
}

struct RewardShot: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let artist: String
    let rarity: String
    let date: Date
    let sold: Bool
    /// Temporary folder, emptied every time the app starts.
    static let folder: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("SoundMapTools-rewards", isDirectory: true)
        try? FileManager.default.removeItem(at: d)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
}
