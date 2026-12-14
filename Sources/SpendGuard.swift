// Soundmap Stat Tools — SpendGuard.swift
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

// MARK: - Spend guard (nothing that costs gems, diamonds or money is ever tapped)

enum SpendGuard {
    /// Words that mean a button or screen costs something. Matched as whole words.
    static let spendWords = ["buy", "purchase", "purchases", "spend", "pay", "gems", "diamonds", "diamond", "shop", "store",
                             "upgrade", "premium", "subscribe", "subscription", "unlock for", "get for", "price", "bundle",
                             "boost for", "best value", "most popular", "free trial", "loot box", "lootbox", "loot", "chest for"]
    /// Apple's payment sheet and shop screens: everything on screen is off limits.
    static let shopScreen = ["double click to pay", "double-click to pay", "confirm with side button", "in-app purchase",
                             "app store", "apple account", "restore purchases", "not enough gems", "not enough diamonds",
                             "get more gems", "get more diamonds", "buy gems", "buy diamonds"]
    /// Always safe: these only back out of something.
    static let cancelWords = ["x", "close", "cancel", "not now", "no thanks", "maybe later", "<"]
    /// Safe only when the popup they belong to isn't asking you to pay ("Buy … for 💎40?" → OK would buy it).
    static let okWords = ["ok", "okay", "done", "continue", "yes", "confirm"]

    static func hasWord(_ text: String, _ w: String) -> Bool {
        let t = " " + text.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined() + " "
        return t.contains(" " + w + " ")
    }
    /// A real price has cents ("$4.99", "£7.99", "4,99 EUR"): song titles like "$100 Bill" don't count, and neither do
    /// coin amounts with a thousands comma ("$2,000" is the market's coin floor price with its coin read as "$").
    static func price(_ text: String) -> Bool {
        text.range(of: #"[$€£¥₹]\s?\d+[.,]\d\d(?!\d)|\d+[.,]\d\d\s?(usd|eur|gbp)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// A number with a gem/diamond icon (or a coin icon, when coins aren't allowed) on its left.
    static func costIcon(_ h: TextHit, _ img: CGImage, allowCoins: Bool) -> String? {
        guard h.text.range(of: #"^\D{0,3}\d[\d,\.]*[kK]?$"#, options: .regularExpression) != nil, h.box.midY < 0.85,
              h.text.prefix(while: { !$0.isNumber }).filter(\.isLetter).count <= 1 else { return nil }   // "BIG30" is an artist, not 🪙30
        switch icon(leftOf: h, in: img) {
        case .diamond?: return "“\(h.text)” has a gem/diamond icon"
        case .coin? where !allowCoins: return "“\(h.text)” has a coin icon (coins are only spent in Drops mode)"
        default: return nil
        }
    }

    /// nil = safe to tap. Otherwise a short reason (starting with "shop" when the whole screen is a shop/payment screen).
    static func blockReason(tap: TextHit, hits: [TextHit], image: CGImage?, allowCoins: Bool) -> String? {
        let y = tap.box.midY
        let tapText = tap.text.lowercased().trimmingCharacters(in: .whitespaces)
        let lucky = hits.contains { $0.low.contains("lucky quest") || $0.low.contains("gem for you") }
        // "Are you sure to quicksell this song for coins?" — selling earns coins, so its coin amount isn't a cost.
        // Gems or a price on it still block.
        let quicksell = hits.contains { $0.low.contains("quicksell") || $0.low.contains("quick sell") }
            && hits.contains { $0.low.contains("for coins") }
        let coinsOK = allowCoins || quicksell
        // Whole-screen: payment sheet / shop. Only closing it is allowed, and the bot leaves even that to you.
        if isHomeScreen(hits) { return tapText == "app store" ? "that's the App Store" : nil }   // reopening Soundmap
        // The market's "Floor price 🪙2,000" is coins, and it's only shown, never paid from that screen.
        let floor = hits.filter { $0.low.contains("floor price") }
        let isFloor: (TextHit) -> Bool = { h in floor.contains { abs($0.box.midY - h.box.midY) < 0.02 } }
        if let s = hits.first(where: { h in shopScreen.contains { h.low.contains($0) } || (price(h.text) && !isFloor(h)) }) {
            return "shop or payment screen (“\(s.text)”)"
        }
        if cancelWords.contains(tapText) || tapText == "soundmap" { return nil }   // backing out / reopening the game
        // Screens full of names (song lists, the quest list): titles and artists such as "Diamonds", "Pay Phone" or
        // "Shop Boyz" are not buttons, so only prices and gem/coin icons count there.
        let nameScreen = hits.contains { $0.low == "filters" || $0.low.contains("sell selected") || $0.low.contains("more songs to")
            || $0.low.contains("add a new quest") }
        // The button being tapped plus everything on its row: a row like "Shiny Loot Box … 💎 40" is one button.
        let near = hits.filter { abs($0.box.midY - y) < max(0.022, $0.box.height) } + (tap.text.isEmpty ? [] : [tap])
        for h in near {
            if lucky && (h.low.contains("gem") || h.low == "continue") { continue }   // claiming a free lucky gem
            if h.low.hasPrefix("sell") { continue }                                     // selling is its own setting
            if !nameScreen, let w = spendWords.first(where: { hasWord(h.text, $0) }) { return "“\(h.text)” looks like it costs something (\(w))" }
            if price(h.text) { return "“\(h.text)” is a price" }
        }
        let freeRow = near.contains { $0.low.hasPrefix("sell") || $0.low.hasPrefix("open drop") }
        if let img = image, !freeRow {
            for h in near { if let why = costIcon(h, img, allowCoins: coinsOK) { return why } }
        }
        // A popup asking to confirm a cost: its message sits just above the buttons ("Buy Shiny Loot Box for 💎 40?").
        // Only the question's own lines are read (not song titles listed on the screen behind it).
        let above = hits.filter { $0.box.midY > y + 0.01 && $0.box.midY < y + 0.3 && $0.box.midX > 0.15 && $0.box.midX < 0.85 }
        let questions = above.filter { h in ["are you sure", "confirm", "do you want", "would you like"].contains { h.low.contains($0) } }
        let message: [TextHit] = !questions.isEmpty
            ? above.filter { h in questions.contains { abs($0.box.midY - h.box.midY) < 0.06 } }
            : okWords.contains(tapText) ? above.filter { $0.box.midY < y + 0.15 } : []
        do {
            for h in message where !(lucky && h.low.contains("gem")) {
                if h.low.contains("sell") { continue }
                if let w = ["buy", "purchase", "spend", "pay", "gems", "diamonds", "loot box", "unlock for", "upgrade", "subscribe"]
                    .first(where: { hasWord(h.text, $0) }) { return "the popup asks to \(w) (“\(h.text)”)" }
                if price(h.text) { return "the popup shows a price (“\(h.text)”)" }
                if let img = image, !freeRow, let why = costIcon(h, img, allowCoins: coinsOK) { return "the popup: \(why)" }
            }
        }
        return nil
    }
}

/// The last few game frames, kept in memory and written to debug/ when something goes wrong
/// (a refused purchase tap, the game closing, the bot getting lost), so you can see what led up to it.
enum Blackbox {
    private static let lock = NSLock()
    private static var frames: [(Date, CGImage, [TextHit])] = []
    private static var savedAt: [String: Date] = [:]
    /// Keeps its own half-size copy: the captured frame belongs to the screen feed, which has only a few
    /// buffers. Holding 10 of them starved the feed and froze the bot on an old picture.
    static func add(_ img: CGImage, _ hits: [TextHit]) {
        lock.lock()
        let same = frames.last.map { $0.2.map(\.text) == hits.map(\.text) } ?? false
        lock.unlock()
        guard !same, let copy = halfSizeCopy(img) else { return }
        lock.lock(); defer { lock.unlock() }
        frames.append((Date(), copy, hits)); if frames.count > 10 { frames.removeFirst() }
    }
    static func halfSizeCopy(_ img: CGImage) -> CGImage? {
        let w = max(1, img.width / 2), h = max(1, img.height / 2)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
    static func save(label: String) {
        lock.lock()
        let fs = frames
        let recent = savedAt[label].map { Date().timeIntervalSince($0) < 60 } ?? false
        if !recent { savedAt[label] = Date() }
        lock.unlock()
        guard !fs.isEmpty, !recent else { return }
        Task.detached(priority: .utility) { write(fs, label: label) }
    }
    private static func write(_ fs: [(Date, CGImage, [TextHit])], label: String) {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let dir = Debug.folder.appendingPathComponent("\(f.string(from: Date()))-\(label)-lead-up")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, fr) in fs.enumerated() {
            let t = DateFormatter(); t.dateFormat = "HHmmss"
            _ = Debug.snapshot(fr.1, hits: fr.2, label: String(format: "%02d-%@", i, t.string(from: fr.0)), in: dir)
        }
    }
}
