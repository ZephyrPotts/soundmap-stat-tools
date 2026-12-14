// Soundmap Stat Tools — watches the Soundmap window (native app or iPhone Mirroring),
// reads the screen with on-device OCR, and runs: open drop → collect (or sell) → repeat.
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

// MARK: - Categories (rarities + genres), editable as JSON

struct Category: Codable, Hashable {
    var name: String
    var color: String          // hex, e.g. "#4CD964"
    var aliases: [String]? = nil
    /// Never sold automatically (rarities only).
    var keep: Bool? = nil
}

struct Categories: Codable {
    var rarities: [Category]
    var genres: [Category]

    static let defaults = Categories(
        rarities: [
            .init(name: "Common", color: "#4CD964"),
            .init(name: "Uncommon", color: "#B05CFF"),
            .init(name: "Rare", color: "#FF8A3D"),
            .init(name: "Shiny", color: "#E4E4E4"),
            .init(name: "Epic", color: "#F2A7D3", keep: true),
            .init(name: "Radiant", color: "#8E7BFF", keep: true),
            .init(name: "Moment", color: "#FF4D5E", keep: true),
            .init(name: "Lyrics", color: "#C9A27A", aliases: ["Lyric", "Lyrical"], keep: true),
            .init(name: "Exclusive", color: "#F2C94C", keep: true),
        ],
        genres: [
            .init(name: "Pop", color: "#3D8BFF"),
            .init(name: "Hiphop", color: "#F08A3C", aliases: ["Hip Hop", "Hip-Hop"]),
            .init(name: "Indie", color: "#5FD08A"),
            .init(name: "K-Pop", color: "#E6E04A"),
            .init(name: "Rock", color: "#D24DE0"),
            .init(name: "R&B", color: "#4FD1D9", aliases: ["ROB", "R8B", "RAB", "RB"]),
            .init(name: "Latin", color: "#FF5A1F"),
            .init(name: "Country", color: "#8BD45A"),
            .init(name: "Metal", color: "#F5F5F5"),
            .init(name: "Electronic", color: "#FF3B3B"),
            .init(name: "Classical & Jazz", color: "#BDBDBD", aliases: ["Classical", "Jazz"]),
        ])

    /// ~/Library/Application Support/Soundmap Stat Tools — moved once from the old "SoundMap Tools" folder.
    static let dataFolder: URL = {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Soundmap Stat Tools", isDirectory: true)
        let old = support.appendingPathComponent("SoundMap Tools", isDirectory: true)
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: old.path) { try? fm.moveItem(at: old, to: dir) }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var fileURL: URL { dataFolder.appendingPathComponent("categories.json") }

    static func load() -> Categories {
        if let d = try? Data(contentsOf: fileURL), let c = try? JSONDecoder().decode(Categories.self, from: d) { return c }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(defaults).write(to: fileURL)
        return defaults
    }
}

/// Match chip text ("💎 Epic", "б Рор", "ROB") against a category list. Longer names win ("Uncommon" over "Common").
func match(_ text: String, in cats: [Category]) -> String? {
    let t = squash(text)
    guard !t.isEmpty else { return nil }
    let options = cats.flatMap { c in ([c.name] + (c.aliases ?? [])).map { (squash($0), c.name) } }
        .sorted { $0.0.count > $1.0.count }
    // Allow one junk character in front from the chip icon.
    return options.first { t == $0.0 || (t.hasSuffix($0.0) && t.count - $0.0.count <= 2) }?.1
}

func squash(_ s: String) -> String { latin(s).lowercased().filter { $0.isLetter || $0.isNumber } }

/// OCR sometimes returns Cyrillic/Greek lookalike letters ("Еpіc", "Рор"); map them to Latin.
func latin(_ s: String) -> String {
    let map: [Character: Character] = [
        "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O", "Р": "P", "С": "C", "Т": "T", "Х": "X", "І": "I",
        "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "у": "y", "х": "x", "і": "i", "ј": "j", "ѕ": "s", "к": "k", "м": "m", "т": "t", "н": "h",
        "Α": "A", "Β": "B", "Ε": "E", "Κ": "K", "Μ": "M", "Ν": "N", "Ο": "O", "Ρ": "P", "Τ": "T", "Χ": "X", "ο": "o", "ι": "i",
    ]
    return String(s.map { map[$0] ?? $0 }).folding(options: .diacriticInsensitive, locale: nil)
}

// MARK: - OCR + screen reading

struct TextHit {
    let text: String
    let box: CGRect   // Vision normalized rect, origin bottom-left
    var low: String { latin(text).lowercased().trimmingCharacters(in: .whitespaces) }
}

/// Accurate read of just part of the screen (Vision coords, origin bottom-left) — much quicker than the whole frame.
func recognizeText(in image: CGImage, region roi: CGRect) throws -> [TextHit] {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = false
    req.regionOfInterest = roi
    try VNImageRequestHandler(cgImage: image).perform([req])
    return (req.results ?? []).compactMap { obs in
        guard let s = obs.topCandidates(1).first?.string else { return nil }
        let b = obs.boundingBox
        return TextHit(text: s, box: CGRect(x: roi.minX + b.minX * roi.width, y: roi.minY + b.minY * roi.height,
                                            width: b.width * roi.width, height: b.height * roi.height))
    }
}

func recognizeText(in image: CGImage, fast: Bool = false) throws -> [TextHit] {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = fast ? .fast : .accurate
    req.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([req])
    return (req.results ?? []).compactMap { obs in
        guard let s = obs.topCandidates(1).first?.string else { return nil }
        return TextHit(text: s, box: obs.boundingBox)
    }
}

/// Last number in a string ("Open for 🪙90" → 90, "2,471,824" → 2471824).
func number(in text: String) -> Int? {
    text.replacingOccurrences(of: ",", with: "")
        .split(whereSeparator: { !$0.isNumber }).last.flatMap { Int($0) }
}

/// Number in the same text, or the nearest number on the same row to the right.
func numberNear(_ h: TextHit, in hits: [TextHit]) -> Int? {
    if let n = number(in: h.text) { return n }
    return hits
        .filter { abs($0.box.midY - h.box.midY) < h.box.height && $0.box.minX >= h.box.midX }
        .sorted { $0.box.minX < $1.box.minX }
        .compactMap { number(in: $0.text) }.first
}

enum Icon { case coin, diamond, hourglass }

/// Looks at the icon just left of a number in the top bar and classifies it by colour:
/// gold = coins, light blue = diamonds, purple = cooldown hourglass.
func icon(leftOf h: TextHit, in img: CGImage) -> Icon? {
    let W = CGFloat(img.width), H = CGFloat(img.height)
    let th = h.box.height * H
    let r = CGRect(x: h.box.minX * W - 2.2 * th, y: (1 - h.box.maxY) * H - 0.3 * th,
                   width: 2.1 * th, height: 1.6 * th).integral
        .intersection(CGRect(x: 0, y: 0, width: W, height: H))
    guard r.width > 2, r.height > 2, let crop = img.cropping(to: r) else { return nil }
    let w = crop.width, hgt = crop.height
    var px = [UInt8](repeating: 0, count: w * hgt * 4)
    guard let ctx = CGContext(data: &px, width: w, height: hgt, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: hgt))
    var gold = 0, blue = 0, purple = 0
    for i in stride(from: 0, to: px.count, by: 4) {
        let c = NSColor(srgbRed: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
        guard c.saturationComponent > 0.35, c.brightnessComponent > 0.45 else { continue }
        let hue = c.hueComponent * 360
        if (30...62).contains(hue) { gold += 1 }
        else if (180...235).contains(hue) { blue += 1 }
        else if (250...315).contains(hue) { purple += 1 }
    }
    let minimum = max(4, w * hgt / 40)
    let best = [(gold, Icon.coin), (blue, Icon.diamond), (purple, Icon.hourglass)].max { $0.0 < $1.0 }!
    return best.0 >= minimum ? best.1 : nil
}

struct Screen {
    let hits: [TextHit]
    var openButton: TextHit?
    var openCost: Int?
    var collectButton: TextHit?
    var sellButton: TextHit?
    var sellValue: Int?
    var balance: Int?
    var diamonds: Int?
    var cooldown: Int?        // number next to the purple hourglass
    var rarity: String?
    var rarityHit: TextHit?
    var genre: String?
    var title: String?
    var artist: String?

    init(hits: [TextHit], image: CGImage?, cats: Categories, openLabel: String, collectLabel: String, wholeImageIsTopBar: Bool = false) {
        self.hits = hits
        // Tolerate OCR dropping the last letters ("Open fo:") but require the start to match,
        // so "Be here or open with coins" never triggers it.
        let label = openLabel.lowercased()
        let prefix = String(label.prefix(max(4, label.count - 2)))
        if let o = hits.first(where: { $0.low.hasPrefix(prefix) }) {
            openButton = o
            openCost = numberNear(o, in: hits)
        }
        collectButton = hits.first { $0.low == collectLabel.lowercased() }
        if let s = hits.first(where: { $0.low.hasPrefix("sell fo") }) {
            sellButton = s
            sellValue = numberNear(s, in: hits)
        }

        // Top bar: numbers in the top 15%, ignoring the phone status bar (clock row).
        // The new-card screen hides the bar, so don't read it there.
        if collectButton == nil {
            let clocks = hits.filter { $0.text.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression) != nil }
            let top = hits.filter { h in
                (wholeImageIsTopBar || h.box.midY > 0.85) && !clocks.contains { abs($0.box.midY - h.box.midY) < $0.box.height }
            }
            var unknown: [Int] = []
            for h in top {
                guard let n = number(in: h.text) else { continue }
                switch image.flatMap({ icon(leftOf: h, in: $0) }) {
                case .coin?: balance = n
                case .diamond?: diamonds = n
                case .hourglass?: cooldown = n
                case nil: unknown.append(n)
                }
            }
            if balance == nil, !wholeImageIsTopBar { balance = unknown.max() }
        }

        // Card info: rarity chip, genre chip on the same row; artist and title just above.
        let chips = hits.filter { $0.box.midY < 0.85 && $0.text.count <= 22 }
        if let r = chips.first(where: { match($0.text, in: cats.rarities) != nil }) {
            rarity = match(r.text, in: cats.rarities)
            rarityHit = r
            genre = chips
                .filter { abs($0.box.midY - r.box.midY) < r.box.height * 1.2 }
                .compactMap { match($0.text, in: cats.genres) }.first
            let above = hits
                .filter { $0.box.midY > r.box.maxY && $0.box.midY < r.box.maxY + 0.15 }
                .sorted { $0.box.midY < $1.box.midY }
            if above.count >= 1 { artist = above[0].text }
            if above.count >= 2 { title = above[1].text }
        }
        // No readable rarity chip: still pick up a genre chip on its own.
        if genre == nil {
            genre = chips.filter { $0.text.count <= 20 }.compactMap { match($0.text, in: cats.genres) }.first
        }
    }
}

// MARK: - Quest screens

/// Bright green ✓ to the right of a quest row (finished quest waiting to be claimed).
func hasGreenCheck(row: TextHit, in img: CGImage) -> Bool {
    let W = CGFloat(img.width), H = CGFloat(img.height)
    let h = max(row.box.height, 0.012)
    let r = CGRect(x: 0.78 * W, y: (1 - (row.box.midY + 2.2 * h)) * H, width: 0.15 * W, height: 4.4 * h * H).integral
        .intersection(CGRect(x: 0, y: 0, width: W, height: H))
    guard r.width > 4, r.height > 4, let crop = img.cropping(to: r) else { return false }
    let w = crop.width, hh = crop.height
    var px = [UInt8](repeating: 0, count: w * hh * 4)
    guard let ctx = CGContext(data: &px, width: w, height: hh, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
    ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: hh))
    var green = 0
    for i in stride(from: 0, to: px.count, by: 4) {
        let c = NSColor(srgbRed: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
        if c.saturationComponent > 0.4, c.brightnessComponent > 0.55, (105...160).contains(c.hueComponent * 360) { green += 1 }
    }
    return green >= max(12, w * hh / 60)
}

func firstNumber(_ text: String) -> Int? {
    text.replacingOccurrences(of: ",", with: "")
        .split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) }
}

struct QuestRow {
    let artist: String
    let requirement: String
    let hit: TextHit
    var ready = false          // green ✓ on the row: finished, waiting to be claimed
    var moreToTier: Int?       // "2 more songs to platinum" → 2
    var artistHit: TextHit?    // tapping the artist name opens the artist page
    var claimButton: TextHit?  // a green "Claim" button on the card itself: tapping it claims without opening the quest
    var kind: String {
        let r = requirement.lowercased()
        if r.hasPrefix("merge") { return "merge" }
        if r.hasPrefix("trade") { return "trade" }
        if r.hasPrefix("acquire") || r.hasPrefix("collect") || r.hasPrefix("get ") || r.hasPrefix("pull") { return "acquire" }
        return "other"
    }
    var openable = true        // has the › arrow (Acquire cards don't open until finished)
    var key: String { QuestKeyBook.canonical(artist: artist, requirement: requirement) }
}

/// Quest memory keys that survive small OCR differences between reads
/// ("Ken Carson" / "nen carson", a stray "Aca" after the closing quote, "EBiDAN (*7฿").
enum QuestKeyBook {
    private static var seen: [String] = []
    private static let lock = NSLock()

    static func core(_ requirement: String) -> String {
        var r = requirement
        // Everything after the quoted letter is noise from the next line.
        if let open = r.firstIndex(where: { $0 == "\"" || $0 == "“" }),
           let close = r[r.index(after: open)...].firstIndex(where: { $0 == "\"" || $0 == "”" }) {
            r = String(r[...close])
        } else if let songs = r.range(of: "songs", options: .backwards) {
            r = String(r[..<songs.upperBound])
        }
        return squash(r)
    }
    static func artistCore(_ artist: String) -> String {
        let a = artist.components(separatedBy: "(").first ?? artist
        return squash(a)
    }
    static func canonical(artist: String, requirement: String) -> String {
        let a = artistCore(artist), r = core(requirement)
        let raw = a + "|" + r
        lock.lock(); defer { lock.unlock() }
        if seen.contains(raw) { return raw }
        for k in seen {
            let parts = k.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[1] == r else { continue }
            let other = parts[0]
            if similar(a, other) { return k }
        }
        seen.append(raw); if seen.count > 800 { seen.removeFirst(200) }
        return raw
    }
    static func similar(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        if min(a.count, b.count) >= 4, a.hasPrefix(b) || b.hasPrefix(a) { return true }
        return editDistance(a, b) <= max(1, min(a.count, b.count) / 5)
    }
    static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }; if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)) }
            prev = cur
        }
        return prev[y.count]
    }
}

struct SongRow {
    let title: String
    let artist: String
    let rarity: String
    let tapY: CGFloat        // Vision y of the row's "+" button
    var shiny: ShinyCheck = .normal   // glowing chip = shiny; .unsure = leave it alone
}

/// Reads the quest-related screens: map buttons, quest list, quest detail, merge confirmation.
struct QuestView {
    enum Kind { case map, list, detail, confirm, unknown }
    var kind: Kind = .unknown
    var questButton: TextHit?
    var quests: [QuestRow] = []
    var title: String?
    var required: Int?
    var headerRarity: String?
    var noSongs = false
    var openButton: TextHit?
    var filters: TextHit?
    var back: TextHit?
    var trade: TextHit?
    var rows: [SongRow] = []
    var confirmCount: Int?
    var letsGo: TextHit?
    /// "2 more songs to unlock" in the bottom bar: the game's own count of what's still missing.
    var toUnlock: Int? {
        guard let h = hits.first(where: { $0.low.contains("more song") && $0.low.contains("unlock") }) else { return nil }
        return firstNumber(h.text)
    }
    let hits: [TextHit]

    static func isRequirement(_ h: TextHit) -> Bool {
        ["merge ", "trade ", "evolve ", "collect ", "open ", "claim "].contains { h.low.hasPrefix($0) }
    }

    init(hits: [TextHit], cats: Categories, image: CGImage? = nil) {
        self.hits = hits

        // Merge confirmation popup
        if let c = hits.first(where: { $0.low.contains("are you sure") }) {
            kind = .confirm
            let near = hits.filter { $0.box.midY <= c.box.midY + 0.01 && $0.box.midY > c.box.midY - 0.07 }
            confirmCount = firstNumber(near.map(\.text).joined(separator: " "))
            letsGo = hits.first { squash($0.text).hasPrefix("letsgo") }
            return
        }

        let isList = hits.contains { $0.low.contains("add a new quest") }
        let topTitle = hits.contains { ($0.low.hasPrefix("merge ") || $0.low.hasPrefix("trade with")) && $0.box.midY > 0.75 }
        let topTrade = hits.contains { squash($0.text).hasSuffix("trade") && $0.box.midY > 0.8 && $0.box.minX > 0.6 }
        let detailMarker = hits.contains {
            $0.low == "filters" || $0.low.contains("no songs to merge") || $0.low.contains("can unlock now") || squash($0.text).hasSuffix("reroll")
                || $0.low.hasPrefix("traded with")
        } || (topTitle && topTrade)

        if detailMarker && !isList {
            kind = .detail
            back = hits.first { $0.low == "<" && $0.box.midY > 0.8 }
            trade = hits.first { squash($0.text).hasSuffix("trade") && $0.box.midY > 0.8 }
            noSongs = hits.contains { $0.low.contains("no songs to merge") }
            filters = hits.first { $0.low == "filters" }
            if hits.contains(where: { $0.low.contains("can unlock now") }) { openButton = hits.first { $0.low == "open" } }

            // Title (may wrap onto several lines) and the header chips under it
            if let t = hits.filter({ $0.low.hasPrefix("merge ") || $0.low.hasPrefix("trade ") }).max(by: { $0.box.midY < $1.box.midY }),
               t.box.midY > 0.7 {
                var lines = [t]
                for h in hits.sorted(by: { $0.box.midY > $1.box.midY })
                where h.box.midY < lines.last!.box.midY && h.box.midY > lines.last!.box.midY - 0.04 && h.box.minX < 0.15
                    && match(h.text, in: cats.rarities) == nil && match(h.text, in: cats.genres) == nil {
                    lines.append(h)
                }
                title = lines.map(\.text).joined(separator: " ")
                required = firstNumber(t.text)
                let bottom = lines.last!.box.midY
                headerRarity = hits.filter { $0.box.midY < bottom && $0.box.midY > bottom - 0.09 }
                    .compactMap { match($0.text, in: cats.rarities) }.first
            }

            rows = addableRows(hits, cats: cats, image: image)
            return
        }

        // Quest cards are read by LAYOUT, not by their first word, so any wording or symbol works
        // ("Merge…", "Trade with … starts with \"*\"", "Acquire shiny, epics or radiants", …).
        // A card = artist name, then 1–2 lines of quest text, then a progress line; cards are separated by a gap.
        let addButton = hits.first { $0.low.contains("add a new quest") }
        let column = hits.filter { $0.box.minX > 0.12 && $0.box.minX < 0.34 && $0.box.midY > 0.02 && $0.box.midY < 0.88 && $0.low != "<" }
        let medianX = column.map(\.box.minX).sorted().dropFirst(column.count / 2).first ?? 0.25
        let lines = column.filter { abs($0.box.minX - medianX) < 0.035 }.sorted { $0.box.midY > $1.box.midY }
        var cards: [[TextHit]] = []
        for l in lines {
            if let last = cards.last?.last, last.box.midY - l.box.midY < 0.045 { cards[cards.count - 1].append(l) }
            else { cards.append([l]) }
        }
        func isProgress(_ h: TextHit, _ card: [TextHit]) -> Bool {
            let t = h.low
            return (t.contains(" more ") && t.contains(" to ")) || t.contains("more levels") || t.hasPrefix("select a shiny")
                || t.hasPrefix("for artists") || (card.count >= 3 && squash(h.text) == squash(card[1].text))
                || (t.hasPrefix("acquire") && card.count >= 3 && h.box.midY < card[1].box.midY - 0.001 && card.firstIndex(where: { $0.text == h.text }) == card.count - 1)
        }
        for card in cards where card.count >= 2 {
            var artistHit = card[0]
            var nameUnreadable = false
            // Artist name cut off above the screen edge: the first line is already quest text.
            if Self.isRequirement(artistHit) || artistHit.low.hasPrefix("acquire") || artistHit.low.hasPrefix("names ")
                || artistHit.low.hasPrefix("with ") || artistHit.low.hasPrefix("start") {
                // …unless the card sits well inside the list: then the name is there but in a script the text reader
                // can't read (Japanese, Chinese, Korean: "照井順政"). Keep the card under a placeholder name.
                guard Self.isRequirement(artistHit), artistHit.box.maxY < 0.76, artistHit.box.minY > 0.15 else { continue }
                nameUnreadable = true
                artistHit = TextHit(text: "Unreadable artist name", box: artistHit.box.offsetBy(dx: 0, dy: 0.03))
            }
            var rest = nameUnreadable ? card : Array(card.dropFirst())
            var progress: TextHit?
            if rest.count >= 2, let last = rest.last, isProgress(last, card) { progress = last; rest.removeLast() }
            guard let first = rest.first else { continue }
            // Can't be tapped if half off-screen or hidden behind the floating "Add a new quest" button.
            guard first.box.midY > 0.12 && first.box.midY < 0.88 else { continue }
            if let add = addButton, abs(first.box.midY - add.box.midY) < 0.06 { continue }
            // OCR sometimes glues the › arrow onto a line: strip it from every line before joining.
            let req = rest.map { line -> String in
                var t = line.text.trimmingCharacters(in: .whitespaces)
                while t.hasSuffix(">") || t.hasSuffix(" ") { t.removeLast() }
                return t
            }.joined(separator: " ")
            // A half-visible card can leave only its progress line: that's not a quest.
            let rl = req.lowercased()
            if (rl.contains(" more ") && rl.contains(" to ")) || rl.hasPrefix("more levels") { continue }
            let name = artistHit.text.trimmingCharacters(in: CharacterSet(charactersIn: " •·.*\"'…™"))
            var row = QuestRow(artist: name.isEmpty ? "?" : name, requirement: req, hit: first)
            row.artistHit = nameUnreadable ? nil : artistHit
            if let image { row.ready = rest.contains { hasGreenCheck(row: $0, in: image) } || hasGreenCheck(row: artistHit, in: image) }
            // Some finished cards show a green "Claim" button on the right instead of a ✓.
            let cardTop = artistHit.box.maxY + 0.01, cardBottom = (progress ?? rest.last ?? first).box.minY - 0.02
            if let c = hits.first(where: { $0.low.trimmingCharacters(in: .punctuationCharacters) == "claim" && $0.box.minX > 0.5
                                           && $0.box.midY < cardTop && $0.box.midY > cardBottom }) {
                row.claimButton = c; row.ready = true
            }
            if let p = progress, p.low.contains(" more song") { row.moreToTier = firstNumber(p.text) }
            row.openable = hits.contains { ($0.low == ">" || $0.text.hasSuffix(">")) && abs($0.box.midY - first.box.midY) < 0.04 }
            quests.append(row)
        }
        let known = quests.filter { ["merge", "trade", "acquire"].contains($0.kind) }.count
        if isList || known >= 2 {
            kind = .list
            quests.sort { $0.hit.box.midY > $1.hit.box.midY }
            return
        }
        quests = []

        let mapButtons = hits.filter { ["shop", "quest", "game"].contains($0.low) }
        if mapButtons.count >= 2 {
            kind = .map
            questButton = hits.first { $0.low == "quest" }
        }
    }

    /// Something to compare before/after a scroll.
    var signature: String { hits.map(\.text).joined(separator: "|") }
}

/// A rarity chip with a glow in its own colour around it is a shiny.
func chipGlows(_ chip: TextHit, in img: CGImage) -> Bool { chipGlowScore(chip, in: img) > 0.3 }

/// The chip's own colour (hue in degrees), read from its coloured text and icon.
func chipHue(_ chip: TextHit, in img: CGImage) -> Double? {
    let W = CGFloat(img.width), H = CGFloat(img.height)
    let r = CGRect(x: chip.box.minX * W, y: (1 - chip.box.maxY) * H, width: chip.box.width * W, height: chip.box.height * H)
        .integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
    guard r.width > 2, r.height > 2 else { return nil }
    let px = framePixels(img), w = img.width
    var sx = 0.0, sy = 0.0, n = 0
    for y in Int(r.minY)..<Int(r.maxY) {
        for x in Int(r.minX)..<Int(r.maxX) {
            let i = (y * w + x) * 4
            guard let (h, sat, v) = hsv(px[i], px[i + 1], px[i + 2]), sat > 0.35, v > 0.4 else { continue }
            let a = h / 180 * .pi
            sx += cos(a); sy += sin(a); n += 1
        }
    }
    guard n >= 6 else { return nil }
    var deg = atan2(sy, sx) * 180 / .pi
    if deg < 0 { deg += 360 }
    return deg
}

/// How much picture detail the song card's artwork square has (luminance spread, 0–128).
/// A card still loading shows a flat gradient (~2–6); real album art is usually well above 12.
func cardArtDetail(_ img: CGImage) -> Double {
    let W = Double(img.width), H = Double(img.height)
    let r = CGRect(x: W * 0.2, y: H * 0.33, width: W * 0.6, height: H * 0.25).integral
    guard let crop = img.cropping(to: r) else { return 0 }
    let n = 32
    var px = [UInt8](repeating: 0, count: n * n * 4)
    guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
    ctx.draw(crop, in: CGRect(x: 0, y: 0, width: n, height: n))
    var lum: [Double] = []
    for i in stride(from: 0, to: px.count, by: 4) { lum.append(0.299 * Double(px[i]) + 0.587 * Double(px[i + 1]) + 0.114 * Double(px[i + 2])) }
    let mean = lum.reduce(0, +) / Double(lum.count)
    return (lum.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(lum.count)).squareRoot()
}

/// Hue (degrees), saturation and brightness of one pixel; nil for pure black.
@inline(__always) func hsv(_ R: UInt8, _ G: UInt8, _ B: UInt8) -> (Double, Double, Double)? {
    let r = Double(R) / 255, g = Double(G) / 255, b = Double(B) / 255
    let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
    guard mx > 0 else { return nil }
    guard d > 0 else { return (0, 0, mx) }
    var h: Double
    if mx == r { h = (g - b) / d } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
    h *= 60; if h < 0 { h += 360 }
    return (h, d / mx, mx)
}

/// The whole frame as RGBA bytes (top row first), decoded once per captured frame and reused by every chip
/// check on that frame. (Cropping and redrawing the frame for each chip made the app lag on song lists.)
enum FramePixelCache {
    static let lock = NSLock()
    static var image: CGImage?
    static var pixels: [UInt8] = []
}
extension FramePixelCache {
    static func drop() { lock.lock(); image = nil; pixels = []; lock.unlock() }
}
func framePixels(_ img: CGImage) -> [UInt8] {
    FramePixelCache.lock.lock(); defer { FramePixelCache.lock.unlock() }
    if let c = FramePixelCache.image, c === img { return FramePixelCache.pixels }
    let px = rgba(img)
    FramePixelCache.image = img; FramePixelCache.pixels = px
    return px
}

func rgba(_ img: CGImage) -> [UInt8] {
    let w = img.width, h = img.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    if let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return px
}

/// Share of pixels in the halo just outside a chip that carry the chip's own colour.
/// 0 = plain chip on a grey/neutral background; ~0.4–0.6 = shiny glow.
func chipGlowScore(_ chip: TextHit, in img: CGImage) -> Double {
    let W = CGFloat(img.width), H = CGFloat(img.height), th = chip.box.height * H
    let hue = chipHue(chip, in: img) ?? 125          // default: Common green
    var g = 0, total = 0
    for band in [(-1.9, -1.3), (1.3, 1.9)] {
        let y0 = (1 - chip.box.midY) * H + CGFloat(band.0) * th, y1 = (1 - chip.box.midY) * H + CGFloat(band.1) * th
        let r = CGRect(x: (chip.box.midX - 0.3 * chip.box.width) * W, y: y0, width: 0.6 * chip.box.width * W, height: y1 - y0)
            .integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard r.width > 2, r.height > 1, let crop = img.cropping(to: r) else { continue }
        let px = rgba(crop)
        for i in stride(from: 0, to: px.count, by: 4) {
            let c = NSColor(srgbRed: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
            total += 1
            guard c.saturationComponent > 0.2, c.brightnessComponent > 0.11 else { continue }
            var d = abs(Double(c.hueComponent) * 360 - hue)
            if d > 180 { d = 360 - d }
            if d < 35 { g += 1 }
        }
    }
    return total > 0 ? Double(g) / Double(total) : 0
}

/// A shiny's rarity chip is a DARK pill with a bright ring in the chip's colour at its edge, and a soft glow
/// that fades out around it. A normal chip is a flat tinted pill with no ring. This looks along 6 short lines
/// (3 columns × up and down) from the chip's text outward and counts how many show that ring:
///  • a peak of the chip's colour 0.7–2.3 text-heights from the centre,
///  • clearly brighter than the pill's inside, which must be dark (a normal pill is tinted),
///  • a glow at least 0.2 text-heights wide (filter buttons have a thin crisp outline instead),
///  • fading to under 60% a little further out (a coloured background — card art, a quest header — stays bright).
/// Tested on 255 chips from real screens: every shiny scored 5–6, every normal chip 0.
func chipRingVotes(_ chip: TextHit, in img: CGImage) -> Int {
    let W = CGFloat(img.width), H = CGFloat(img.height)
    let th = chip.box.height * H, tw = chip.box.width * W
    guard th >= 4, tw >= 6 else { return 0 }
    let cx = chip.box.midX * W, cy = (1 - chip.box.midY) * H
    let q = squash(chip.text)
    let fallback: Double? = q.contains("uncommon") ? 275 : q.contains("common") ? 125 : q.contains("rare") ? 22 : nil
    guard let hue = chipHue(chip, in: img) ?? fallback else { return 0 }
    let reach = 3.4 * th
    let rect = CGRect(x: cx - tw / 2, y: cy - reach, width: tw, height: 2 * reach).integral
        .intersection(CGRect(x: 0, y: 0, width: W, height: H))
    guard rect.width >= 3, rect.height >= 3 else { return 0 }
    let px = framePixels(img), fw = img.width
    let ox = Int(rect.minX), oy = Int(rect.minY), cw = Int(rect.width), ch = Int(rect.height)
    func strength(_ x: Int, _ y: Int) -> Double {
        guard x >= 0, x < cw, y >= 0, y < ch else { return 0 }
        let i = ((y + oy) * fw + x + ox) * 4
        let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        guard mx > 0, d / mx > 0.25 else { return 0 }
        var h: Double
        if mx == r { h = (g - b) / d } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h *= 60; if h < 0 { h += 360 }
        var dh = abs(h - hue); if dh > 180 { dh = 360 - dh }
        return dh < 40 ? mx : 0
    }
    let x0 = Double(cx - tw / 2 - rect.minX), y0 = Double(cy - rect.minY), t = Double(th)
    var votes = 0
    for fx in [0.3, 0.5, 0.7] {
        let X = Int(x0 + fx * Double(tw))
        for sgn in [-1.0, 1.0] {
            let prof: [Double] = (Int(0.5 * t)..<Int(3.4 * t)).map { k in strength(X, Int(y0 + sgn * Double(k))) }
            let a = Int(0.2 * t), b = min(Int(1.8 * t), prof.count)
            guard b > a else { continue }
            let pk = (a..<b).max { prof[$0] < prof[$1] }!
            let peak = prof[pk]
            let fill = pk > 1 ? prof[0..<(pk - 1)].min() ?? 0 : 0
            let o = pk + Int(1.1 * t)
            let outer = o + 3 <= prof.count ? (prof[o] + prof[o + 1] + prof[o + 2]) / 3 : 0
            var gw = 0
            for j in (pk + 1)..<prof.count { if prof[j] >= 0.35 * peak { gw += 1 } else { break } }
            if Double(gw) / t >= 0.2 && peak >= 0.2 && fill < 0.12 && peak > fill * 1.5 + 0.05 && outer < peak * 0.6 { votes += 1 }
        }
    }
    return votes
}

/// Three-way answer so the bot can leave a song alone when it isn't sure.
enum ShinyCheck { case normal, shiny, unsure }
func shinyCheck(_ chip: TextHit, in img: CGImage) -> ShinyCheck {
    let v = chipRingVotes(chip, in: img)
    let base: ShinyCheck = v >= 4 ? .shiny : v >= 2 ? .unsure : .normal
    guard let fp = ShinyRefs.fingerprint(chip, in: img) else { return base }
    ShinyRefs.learn(fp, votes: v, chip: chip, img: img)
    // Pictures only ever add caution: a chip the ring check calls plain but that looks like the shiny
    // chips seen before is left alone. They never turn a shiny or unsure chip into a plain one.
    if base == .normal, ShinyRefs.looksShiny(fp) { return .unsure }
    return base
}

/// Picture memory for shiny detection. Every chip the ring check is certain about (5–6 votes = shiny, 0 = plain)
/// is stored as a small fingerprint: a 16 × 12 map of where the chip's own colour glows around it. A new chip is
/// compared with the closest stored ones; if it looks like the shinies, the bot treats it as "maybe shiny".
/// Kept in shiny-references.json; a small picture of each shiny chip goes in shiny-references/.
enum ShinyRefs {
    struct Ref: Codable { var v: [Float]; var shiny: Bool }
    static let cols = 16, rows = 12
    static let lock = NSLock()
    static var refs: [Ref] = {
        guard let d = try? Data(contentsOf: url), let r = try? JSONDecoder().decode([Ref].self, from: d) else { return [] }
        return r
    }()
    /// Built in: shiny chips from pictures shipped with the app (Resources/ShinyReferences), never forgotten.
    static let builtIn: [Ref] = {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("ShinyReferences"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out: [Ref] = []
        for u in files where u.pathExtension.lowercased() == "png" {
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            for h in (try? recognizeText(in: img)) ?? [] where h.text.count <= 14 && match(h.text, in: Categories.defaults.rarities) != nil {
                if chipRingVotes(h, in: img) >= 4, let fp = fingerprint(h, in: img) { out.append(Ref(v: fp, shiny: true)) }
            }
        }
        return out
    }()
    static var all: [Ref] { lock.lock(); defer { lock.unlock() }; return builtIn + refs }
    static var dirty = false, savedAt = Date.distantPast
    static var url: URL { Categories.dataFolder.appendingPathComponent("shiny-references.json") }
    static var pictures: URL { Categories.dataFolder.appendingPathComponent("shiny-references", isDirectory: true) }
    static var counts: (shiny: Int, plain: Int) {
        lock.lock(); defer { lock.unlock() }
        let n = refs.filter(\.shiny).count
        return (n + builtIn.count, refs.count - n)
    }

    /// Where the chip's colour sits around it: the area from 0.65 chip-widths left to right of centre and
    /// 2.6 text-heights above and below, averaged into 16 × 12 cells (0 = none of the chip's colour, 1 = bright).
    /// White text and grey backgrounds count as 0, so the song's name doesn't change the fingerprint.
    static func fingerprint(_ chip: TextHit, in img: CGImage) -> [Float]? {
        let W = CGFloat(img.width), H = CGFloat(img.height)
        let th = chip.box.height * H, tw = chip.box.width * W
        guard th >= 4, tw >= 6 else { return nil }
        let q = squash(chip.text)
        let fallback: Double? = q.contains("uncommon") ? 275 : q.contains("common") ? 125 : q.contains("rare") ? 22 : nil
        guard let hue = chipHue(chip, in: img) ?? fallback else { return nil }
        let cx = chip.box.midX * W, cy = (1 - chip.box.midY) * H
        let x0 = cx - 0.65 * tw, x1 = cx + 0.65 * tw, y0 = cy - 2.6 * th, y1 = cy + 2.6 * th
        let px = framePixels(img), fw = img.width, fh = img.height
        var out = [Float](repeating: 0, count: cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                var sum: Float = 0, n: Float = 0
                for sy in 0..<3 {
                    for sx in 0..<3 {
                        let x = Int(x0 + (CGFloat(c) + (CGFloat(sx) + 0.5) / 3) / CGFloat(cols) * (x1 - x0))
                        let y = Int(y0 + (CGFloat(r) + (CGFloat(sy) + 0.5) / 3) / CGFloat(rows) * (y1 - y0))
                        guard x >= 0, y >= 0, x < fw, y < fh else { continue }
                        let i = (y * fw + x) * 4
                        n += 1
                        guard let (h, sat, v) = hsv(px[i], px[i + 1], px[i + 2]), sat > 0.25 else { continue }
                        var dh = abs(h - hue); if dh > 180 { dh = 360 - dh }
                        if dh < 40 { sum += Float(v) }
                    }
                }
                out[r * cols + c] = n > 0 ? sum / n : 0
            }
        }
        return out
    }

    static func dist(_ a: [Float], _ b: [Float]) -> Float {
        var d: Float = 0
        for i in 0..<min(a.count, b.count) { let x = a[i] - b[i]; d += x * x }
        return d.squareRoot()
    }

    /// Closest stored shiny and closest stored plain chip.
    static func nearest(_ fp: [Float], in list: [Ref]) -> (shiny: Float, plain: Float) {
        var s = Float.infinity, p = Float.infinity
        for r in list { let d = dist(fp, r.v); if r.shiny { s = min(s, d) } else { p = min(p, d) } }
        return (s, p)
    }

    /// Looks like a known shiny: clearly closer to a stored shiny than to any stored plain chip.
    /// Needs at least 3 stored shinies and 10 plain chips before it says anything.
    static func looksShiny(_ fp: [Float]) -> Bool {
        let list = all
        guard list.lazy.filter(\.shiny).count >= 3, list.lazy.filter({ !$0.shiny }).count >= 10 else { return false }
        let n = nearest(fp, in: list)
        return n.shiny < n.plain * 0.8 && n.shiny < 2.2
    }

    /// Stores a chip the ring check was certain about (not near-duplicates; at most 150 shiny and 300 plain).
    /// A "plain" chip that already looks like a stored shiny is not stored, so a dim frame can't teach it wrong.
    static func learn(_ fp: [Float], votes: Int, chip: TextHit, img: CGImage) {
        let shiny: Bool
        if votes >= 5 { shiny = true } else if votes == 0 { shiny = false } else { return }
        _ = builtIn                      // load the built-in pictures outside the lock
        lock.lock()
        let n = nearest(fp, in: builtIn + refs)
        let same = shiny ? n.shiny : n.plain
        if same < 0.35 || (!shiny && n.shiny < n.plain) { lock.unlock(); return }
        refs.append(Ref(v: fp, shiny: shiny))
        let cap = shiny ? 150 : 300
        if refs.filter({ $0.shiny == shiny }).count > cap, let i = refs.firstIndex(where: { $0.shiny == shiny }) { refs.remove(at: i) }
        dirty = true
        let saveNow = Date().timeIntervalSince(savedAt) > 20
        lock.unlock()
        if shiny { savePicture(chip, img) }
        if saveNow { save() }
    }

    static func save() {
        lock.lock()
        guard dirty else { lock.unlock(); return }
        dirty = false; savedAt = Date()
        let list = refs
        lock.unlock()
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: url, options: .atomic) }
    }

    /// A small picture of a shiny chip with its glow, for you to look at (newest 60 kept).
    static func savePicture(_ chip: TextHit, _ img: CGImage) {
        let W = CGFloat(img.width), H = CGFloat(img.height)
        let r = CGRect(x: (chip.box.midX - 0.8 * chip.box.width) * W, y: (1 - chip.box.midY) * H - 3 * chip.box.height * H,
                       width: 1.6 * chip.box.width * W, height: 6 * chip.box.height * H).integral
            .intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard r.width > 4, r.height > 4, let crop = img.cropping(to: r) else { return }
        try? FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let u = pictures.appendingPathComponent("\(f.string(from: Date()))-\(UUID().uuidString.prefix(4)).png")
        if let dest = CGImageDestinationCreateWithURL(u as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, crop, nil); CGImageDestinationFinalize(dest)
        }
        let files = ((try? FileManager.default.contentsOfDirectory(at: pictures, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in files.dropFirst(60) { try? FileManager.default.removeItem(at: old) }
    }
}

// MARK: - Shared: songs you can add with "+" (quest page, new offer page)

/// Rows BELOW "Filters" (rows above it are already selected and show an X).
func addableRows(_ hits: [TextHit], cats: Categories, image: CGImage? = nil) -> [SongRow] {
    let f = hits.first(where: { $0.low == "filters" })
    let pluses = hits.filter { $0.low == "+" && $0.box.minX > 0.75 }
    // Without "Filters" on screen we can't tell selected rows from addable ones — unless the row shows a "+".
    guard f != nil || !pluses.isEmpty else { return [] }
    let button = hits.first { squash($0.text).hasSuffix("reroll") || $0.low == "submit offer" }
    let floor = (button?.box.maxY ?? 0.05) + 0.02
    var rows: [SongRow] = []
    for chip in hits where chip.text.count <= 14 && chip.box.midY < 0.85 {
        guard let r = match(chip.text, in: cats.rarities) else { continue }
        let plus = pluses.first { $0.box.midY > chip.box.midY - 0.01 && $0.box.midY < chip.box.midY + 0.05 }
        if let f { guard chip.box.midY < f.box.midY - 0.01 else { continue } } else { guard plus != nil else { continue } }
        // Title is the top line above the chip; the artist is either the line between or on the chip's row.
        let above = hits.filter { $0.box.midY > chip.box.midY + 0.008 && $0.box.midY < chip.box.midY + 0.07
            && $0.box.minX < 0.4 && $0.box.minX > 0.18 && $0.low != "+" }.sorted { $0.box.midY > $1.box.midY }
        let titleHit = above.first
        let artistHit = above.count > 1 ? above[1]
            : hits.first { abs($0.box.midY - chip.box.midY) < 0.012 && $0.box.maxX < chip.box.minX && $0.box.minX > 0.1 }
        let y = plus?.box.midY ?? titleHit.map { ($0.box.midY + chip.box.midY) / 2 } ?? chip.box.midY + 0.012
        guard y > floor else { continue }
        if hits.contains(where: { $0.low == "x" && $0.box.minX > 0.8 && abs($0.box.midY - y) < 0.02 }) { continue }
        var row = SongRow(title: titleHit?.text ?? "?", artist: artistHit?.text ?? "?", rarity: r, tapY: y)
        if let image { row.shiny = shinyCheck(chip, in: image) }
        rows.append(row)
    }
    return rows.sorted { $0.tapY > $1.tapY }
}

/// Where the top-left "<" back arrow is: read directly, or 0.059 below the status-bar clock.
func backArrowPoint(_ hits: [TextHit]) -> CGPoint {
    if let a = hits.first(where: { $0.low == "<" && $0.box.minX < 0.15 && $0.box.midY > 0.7 }) {
        return CGPoint(x: a.box.midX, y: a.box.midY)
    }
    if let c = hits.first(where: { $0.box.midY > 0.85 && $0.box.minX < 0.3 && $0.text.range(of: #"^\d{1,2}:\d{2}"#, options: .regularExpression) != nil }) {
        return CGPoint(x: 0.055, y: c.box.midY - 0.059)
    }
    return CGPoint(x: 0.055, y: 0.855)
}

// MARK: - Popup knowledge

/// What a popup is about, worked out from its words.
enum PopupKind: String {
    case network = "connection problem", maintenance = "server maintenance", update = "update request",
         signIn = "sign-in request", rateApp = "rating request", notEnough = "not enough coins", issue = "error"
}

struct PopupDecision {
    let kind: PopupKind
    let button: TextHit?        // nil: no button the bot may safely press
    let message: String
    var hasButtons = true       // false: nothing under the message looks like a button, so it may just be words on a screen
}

/// What the bot knows about Soundmap's (and iOS's) popups: how to recognise one, which button only closes it,
/// and which buttons it must never press. A popup it doesn't recognise is left alone, never pressed blindly.
enum PopupKnowledge {
    /// Phrases (letters and digits only, lower case) by what they mean. More specific kinds come first.
    static let phrases: [(PopupKind, [String])] = [
        (.network, ["networkrequestfailed", "networkerror", "networkconnection", "nointernet", "nointernetconnection",
                    "noconnection", "connectionlost", "connectionfailed", "connectionerror", "lostconnection",
                    "youreoffline", "youareoffline", "appearstobeoffline", "requesttimedout", "timedout",
                    "couldnotconnect", "couldntconnect", "unabletoconnect", "checkyourconnection", "checkyourinternet",
                    "servernotresponding", "serverisnotresponding", "servererror", "toomanyrequests", "ratelimit",
                    "requestfailed", "failedtofetch", "failedtoload", "couldntload", "couldnotload", "unabletoload",
                    "badgateway", "gatewaytimeout"]),
        (.maintenance, ["maintenance", "serverdown", "serversaredown", "temporarilyunavailable", "serviceunavailable",
                        "underconstruction", "comebacklater"]),
        (.update, ["updaterequired", "newversion", "pleaseupdate", "updateavailable", "updatetheapp", "updatesoundmap",
                   "outdatedversion", "versionisnolongersupported"]),
        (.signIn, ["sessionexpired", "pleaselogin", "pleasesignin", "loggedout", "signedout", "signinagain",
                   "loginagain", "authenticationfailed", "notauthorized", "unauthorized"]),
        (.rateApp, ["enjoyingsoundmap", "rateus", "rateourapp", "leaveareview", "writeareview", "doyouenjoy", "doyoulike"]),
        (.notEnough, ["notenoughcoins", "notenoughdiamonds", "notenoughgems", "insufficientfunds", "insufficientcoins",
                      "youdonthaveenough", "notenoughbalance"]),
        (.issue, ["therewasanissue", "therewasaproblem", "therewasanerror", "somethingwentwrong", "anerroroccurred",
                  "unexpectederror", "pleasetryagain", "tryagainlater", "unabletocomplete", "couldnotcomplete",
                  "couldntcomplete", "limitreached", "alreadyclaimed", "requestcouldnotbe", "operationcouldnotbe"]),
    ]
    /// Short title words that mean an error popup when they stand on their own line ("Error", "Oops!").
    static let titleWords = ["error", "oops", "whoops", "uhoh", "failed", "invalid", "expired", "networkerror", "connectionerror"]
    /// Popups the quest loop already knows and handles its own way (it skips, re-reads or sells after them).
    static let handledElsewhere = ["notrackfound", "questupdated", "changedontheserver", "questunavailable", "nolongeravailable",
                                   "freereroll", "rerollsforall", "unlimitedreroll", "areyousure", "luckyquest"]
    /// Buttons that only close a popup, best first. None of them spends, sells, trades or changes a setting.
    static let safeButtons = ["understood", "ok", "okay", "gotit", "close", "dismiss", "continue", "done", "notnow",
                              "later", "maybelater", "nothanks", "remindmelater", "skip", "tryagain", "retry", "cancel"]
    /// Never pressed by the popup handler, whatever the popup says.
    static let neverPress = ["buy", "purchase", "pay", "spend", "openfor", "sell", "delete", "remove", "decline",
                             "accept", "confirm", "subscribe", "upgrade", "watch", "spin", "reroll", "unlock", "letsgo",
                             "merge", "allow", "update", "signout", "logout", "login", "signin", "report", "block",
                             "rate", "review", "submit", "trade", "send", "claim", "collect"]

    static func isSafe(_ h: TextHit) -> Bool {
        let q = squash(h.text)
        return safeButtons.contains(q) && !neverPress.contains(where: { q.hasPrefix($0) })
    }

    /// Vision skips a lone short word like "OK" when it's small on screen. Read just the strip under the
    /// popup's message, cut out so the button's text is big enough, and map what it finds back to the screen.
    static func buttonsBelow(_ line: TextHit, in img: CGImage) -> [TextHit] {
        let top = line.box.minY, bottom = max(0.08, top - 0.3)
        guard top - bottom > 0.03 else { return [] }
        let W = CGFloat(img.width), H = CGFloat(img.height)
        let rect = CGRect(x: 0.06 * W, y: (1 - top) * H, width: 0.88 * W, height: (top - bottom) * H).integral
        guard let crop = img.cropping(to: rect) else { return [] }
        // Drawn at twice the size: Vision reads a lone "OK" far more reliably when it's big.
        let cw = crop.width * 2, ch = crop.height * 2
        guard let ctx = CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: cw, height: ch))
        guard let big = ctx.makeImage() else { return [] }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: big).perform([req])) != nil else { return [] }
        let x0 = rect.minX / W, w = rect.width / W, y0 = 1 - rect.maxY / H, h = rect.height / H
        return (req.results ?? []).compactMap { obs in
            guard let t = obs.topCandidates(1).first?.string else { return nil }
            let b = obs.boundingBox
            return TextHit(text: t, box: CGRect(x: x0 + b.minX * w, y: y0 + b.minY * h, width: b.width * w, height: b.height * h))
        }
    }

    static func read(_ hits: [TextHit], image: CGImage? = nil) -> PopupDecision? {
        let mid = hits.filter { $0.box.midY > 0.1 && $0.box.midY < 0.9 }
        // "Understood" only ever shows on Soundmap's "There was an issue" popup.
        if let b = mid.first(where: { squash($0.text) == "understood" }) {
            let msg = mid.filter { $0.box.midY > b.box.midY && $0.box.midY < b.box.midY + 0.3 }
                .sorted { $0.box.midY > $1.box.midY }.map(\.text).joined(separator: " ")
            return PopupDecision(kind: .issue, button: b, message: msg.isEmpty ? "There was an issue" : msg)
        }
        // Which line says what kind of popup this is?
        var found: (PopupKind, TextHit)?
        outer: for (kind, words) in phrases {
            for h in mid where h.text.count <= 120 {
                let q = squash(h.text)
                if words.contains(where: { q.contains($0) }) { found = (kind, h); break outer }
            }
        }
        if found == nil, let h = mid.first(where: { h in
            let q = squash(h.text)
            return h.text.count <= 24 && titleWords.contains(where: { q == $0 || (q.hasPrefix($0) && q.count <= $0.count + 4) })
        }) { found = (.issue, h) }
        guard let (kind, line) = found else { return nil }
        // Part of a popup the quest loop handles itself ("Error — No track found"): leave it to that.
        if mid.contains(where: { h in
            let q = squash(h.text)
            return abs(h.box.midY - line.box.midY) < 0.08 && handledElsewhere.contains { q.contains($0) }
        }) { return nil }
        // Its button sits below the message, within a popup's height. Prefer the earliest in safeButtons.
        var below = mid.filter { $0.box.midY < line.box.midY - 0.01 && $0.box.midY > line.box.midY - 0.4 && isSafe($0) }
        if below.isEmpty, let img = image {
            below = buttonsBelow(line, in: img).filter { $0.box.midY > 0.065 && isSafe($0) }
        }
        let button = below.min { a, b in
            (safeButtons.firstIndex(of: squash(a.text)) ?? 99) < (safeButtons.firstIndex(of: squash(b.text)) ?? 99)
        }
        // A bare title word ("Error") with no closing button under it is just a word on the screen.
        if button == nil && !phrases.contains(where: { $0.0 == kind && $0.1.contains(where: { squash(line.text).contains($0) }) }) { return nil }
        let text = mid.filter { $0.box.midY <= line.box.midY + 0.06 && $0.box.midY > (button?.box.midY ?? line.box.midY - 0.2) }
            .sorted { $0.box.midY > $1.box.midY }.map(\.text).joined(separator: " ")
        // Update and sign-in popups show their own button ("Update", "Log in"); without one it's just words on a screen.
        let ownButton: [String] = kind == .update ? ["update", "appstore", "goto"] : kind == .signIn ? ["login", "signin", "logback"] : []
        let looksLikeButton = button != nil || mid.contains { h in
            let q = squash(h.text)
            return h.box.midY < line.box.midY - 0.01 && h.box.midY > line.box.midY - 0.35 && q.count <= 14
                && ownButton.contains { q.hasPrefix($0) }
        }
        return PopupDecision(kind: kind, button: button, message: text.isEmpty ? line.text : text, hasButtons: looksLikeButton)
    }
}

/// Pages the bot should never stay on: the "add a new artist" picker and your own offers list (Yours).
func strayPage(_ hits: [TextHit]) -> String? {
    if hits.contains(where: { $0.low.contains("search for artists") || $0.low.contains("favourite artists") || $0.low.contains("favorite artists") }) {
        return "artist picker"
    }
    if hits.contains(where: { $0.low == "fav artists" && $0.box.midY > 0.8 }) || hits.contains(where: { $0.low.contains("fav artist drop rate") }) {
        return "Fav Artists page"
    }
    // An offer someone else's listing ("X is offering <song>"): not ours to change.
    if hits.contains(where: { $0.low.hasSuffix("is offering") && $0.box.midY > 0.75 }) && hits.contains(where: { $0.low.hasSuffix("new offer") }) {
        return "reply-offer page"
    }
    let top = hits.filter { $0.box.midY > 0.8 }
    if (top.contains { $0.low == "pending" } && top.contains { $0.low == "auctions" })
        || hits.contains(where: { $0.low.contains("you have no open offers") })
        || (hits.contains { $0.low == "open offer" } && hits.contains { $0.low == "remove" }) {
        return "your offers page"
    }
    return nil
}

/// A spot just outside a centred popup: finds the popup's text block in the middle of the screen
/// and returns a point a little below it (or above, if there's no room) — never near the bezel.
func outsidePopupPoint(_ hits: [TextHit], anchor: TextHit? = nil, preferAbove: Bool = false) -> CGPoint {
    let middle = hits.filter { $0.box.midY > 0.15 && $0.box.midY < 0.85 && $0.box.midX > 0.2 && $0.box.midX < 0.8 }
    var group = anchor.map { a in middle.filter { abs($0.box.midY - a.box.midY) < 0.2 } } ?? middle
    // The popup's own buttons belong to it even when they sit far below the message ("Let's Go!" under the artist picture).
    if let a = anchor {
        let buttonWords = ["let's go", "lets go", "let's go!", "ok", "okay", "cancel", "understood", "close", "continue", "sell", "re-roll", "reroll"]
        group += middle.filter { h in h.box.midY < a.box.midY && buttonWords.contains(h.low.trimmingCharacters(in: .punctuationCharacters)) }
    }
    guard let lo = group.map(\.box.minY).min(), let hi = group.map(\.box.maxY).max() else { return CGPoint(x: 0.5, y: 0.2) }
    // Popup boxes have ~0.05 of padding around their text and buttons; tap a little beyond that.
    let below = lo - 0.11, above = hi + 0.11
    // Never above 0.83: the map's top bar (gems, coins and their "+" buy button) is at about 0.86.
    if preferAbove && above < 0.83 { return CGPoint(x: 0.5, y: above) }
    if below > 0.14 { return CGPoint(x: 0.5, y: below) }
    return CGPoint(x: 0.5, y: min(above, 0.83))
}

/// Bottom navigation (Map / Trade / Inbox / Profile).
func tabButton(_ name: String, _ hits: [TextHit]) -> TextHit? {
    let tabs = hits.filter { $0.box.midY < 0.08 && ["map", "trade", "inbox", "profile"].contains($0.low) }
    guard tabs.count >= 3, let t = tabs.first(where: { $0.low == name }) else { return nil }
    // Tap the tab's icon (just above its label), well clear of the home bar.
    return TextHit(text: t.text, box: CGRect(x: t.box.minX, y: t.box.midY + 0.03, width: t.box.width, height: 0))
}

// MARK: - Inbox trade offer

struct TradeView {
    var from: String?
    var theirs: [String] = []
    var mine: [String] = []
    var theirTitles: [String] = []
    var myTitles: [String] = []
    var accept: TextHit?
    var decline: TextHit?
    var confirm: TextHit?
    var handshake: CGPoint?          // Vision coords of the 🤝 button in the reaction row
    var myTip = false
    var theirTip = 0
    var myShiny: [ShinyCheck] = []
    var theirShiny: [ShinyCheck] = []

    /// Why this trade isn't fair (nil = fair). Fair = you get at least as many songs, each at least
    /// as rare as what you give; you never add coins; you never give a never-sell rarity. Tips from them are fine.
    func unfairReason(cats: Categories) -> String? {
        let rank = { (r: String) in cats.rarities.firstIndex { $0.name == r } ?? 0 }
        let kept = { (r: String) in cats.rarities.first { $0.name == r }?.keep ?? false }
        if theirs.isEmpty { return "I can't read what they're offering" }
        if myShiny.contains(.shiny) { return "you'd give away a shiny" }
        if myShiny.contains(.unsure) { return "not sure whether your song is a shiny" }
        if myTip { return "it asks you to add coins" }
        if let k = mine.first(where: kept) { return "you'd give away a \(k) (never-trade rarity)" }
        if mine.count > theirs.count { return "you'd give \(mine.count) songs for \(theirs.count)" }
        // A shiny is worth far more than a normal song: their shiny counts as at least the "Shiny" rank
        // (above every normal Common, Uncommon and Rare). Epic, Lyrics and the other special rarities rank higher still.
        let shinyRank = cats.rarities.firstIndex { $0.name == "Shiny" } ?? 3
        let theirRanks = theirs.enumerated().map { i, r in
            i < theirShiny.count && theirShiny[i] == .shiny ? max(rank(r), shinyRank) : rank(r)
        }
        let m = mine.map(rank).sorted(by: >), t = theirRanks.sorted(by: >)
        for (i, x) in m.enumerated() where t[i] < x {
            return "you'd give a \(cats.rarities[x].name) for a \(cats.rarities[t[i]].name)"
        }
        return nil
    }

    var signature: String { (from ?? "") + "|" + theirTitles.joined(separator: ",") + "|" + myTitles.joined(separator: ",") }

    /// "X wants to trade with you and is offering:" / "X requests for a trade and is offering:"
    static func isOfferHeader(_ h: TextHit) -> Bool {
        let t = h.low
        return t.contains("wants to trade") || t.contains("requests for a trade") || t.contains("request for a trade")
            || (t.contains("trade") && t.contains("is offering"))
    }

    static func isInbox(_ hits: [TextHit]) -> Bool {
        hits.contains { TradeView.isOfferHeader($0) }
            || (hits.contains { $0.low == "active" && $0.box.midY > 0.8 } && hits.contains { $0.low == "all" && $0.box.midY > 0.8 })
            || (hits.contains { $0.low == "active" && $0.box.midY > 0.8 } && hits.contains { $0.low.hasPrefix("nothing here yet") })
    }

    init(hits: [TextHit], image: CGImage?, cats: Categories) {
        guard let head = hits.first(where: { TradeView.isOfferHeader($0) }) else { return }
        from = head.text.split(separator: " ").first.map(String.init)
        let give = hits.first { squash($0.text).hasPrefix("youregiving") || squash($0.text).hasPrefix("youaregiving") }
        let giveY = give?.box.midY ?? 0
        var mineChipY: CGFloat?
        for chip in hits where chip.text.count <= 14 && chip.box.midY > 0.08 {
            guard let r = match(chip.text, in: cats.rarities) else { continue }
            let title = hits.filter { $0.box.midY > chip.box.midY + 0.04 && $0.box.midY < chip.box.midY + 0.07 && abs($0.box.minX - chip.box.minX) < 0.06 }
                .min { $0.box.midY < $1.box.midY }?.text ?? "?"
            let sc: ShinyCheck = image.map { shinyCheck(chip, in: $0) } ?? .unsure
            if chip.box.midY > giveY && chip.box.midY < head.box.midY {
                theirs.append(r); theirTitles.append(title); theirShiny.append(sc)
            } else if give != nil && chip.box.midY < giveY {
                mine.append(r); myTitles.append(title); myShiny.append(sc)
                mineChipY = min(mineChipY ?? 1, chip.box.midY)
            }
        }
        accept = hits.first { $0.low == "accept" }
        decline = hits.first { $0.low == "decline" }
        confirm = hits.first { $0.low == "confirm" }
        if let p = hits.first(where: { $0.low == "+" && $0.box.midY < giveY && $0.box.midY > 0.08 }) {
            handshake = CGPoint(x: p.box.midX + 0.132, y: p.box.midY)
        }
        _ = mineChipY   // the 🤝 position is only used when the reaction row's "+" is actually seen
        // Coin tips: a bare number with a gold coin icon beside it.
        if let image {
            for h in hits where h.box.midY > 0.08 && h.text.range(of: #"^[\d,\.]+[kK]?$"#, options: .regularExpression) != nil {
                guard icon(leftOf: h, in: image) == .coin else { continue }
                if h.box.midY < giveY { myTip = true }
                else if h.box.midY < head.box.midY { theirTip += number(in: h.text) ?? 0 }
            }
        }
    }
}

// MARK: - Market (Trade tab) and New Offer page

struct MarketView {
    var yours: Int?
    var newOffer: TextHit?
    static func isMarket(_ hits: [TextHit]) -> Bool {
        hits.contains { squash($0.text).hasPrefix("yours") && $0.box.midY > 0.85 }
            || (hits.contains { $0.low == "new offer" && $0.box.midY < 0.25 } && tabButton("trade", hits) != nil)
    }
    init(hits: [TextHit]) {
        yours = hits.first { squash($0.text).hasPrefix("yours") }.flatMap { number(in: $0.text) }
        newOffer = hits.first { $0.low == "new offer" && $0.box.midY < 0.25 }
    }
}

struct NewOfferView {
    var selected: [String] = []        // rarities already added to the offer
    var selectedChips: [(rarity: String, y: CGFloat)] = []   // where each added song's rarity chip is (top first)
    var selectionKnown = false         // false when scrolled so the offer area isn't visible
    var rows: [SongRow] = []
    var submit: TextHit?
    var title: TextHit?
    static func isNewOffer(_ hits: [TextHit]) -> Bool {
        hits.contains { $0.low.contains("add songs to offer") || $0.low.contains("open for 7 days") }
            || (hits.contains { $0.low.hasSuffix("new offer") && $0.box.midY > 0.8 } && hits.contains { $0.low == "+" && $0.box.minX > 0.75 })
    }
    init(hits: [TextHit], cats: Categories, image: CGImage? = nil) {
        title = hits.first { $0.low.hasSuffix("new offer") && $0.box.midY > 0.8 }
        submit = hits.first { $0.low == "submit offer" }
        rows = addableRows(hits, cats: cats, image: image)
        if let top = hits.first(where: { $0.low.contains("add songs to offer") })?.box.midY,
           let filtersY = hits.first(where: { $0.low == "filters" })?.box.midY {
            selectedChips = hits.filter { $0.box.midY < top && $0.box.midY > filtersY + 0.01 && $0.text.count <= 14 }
                .sorted { $0.box.midY > $1.box.midY }
                .compactMap { h in match(h.text, in: cats.rarities).map { (rarity: $0, y: h.box.midY) } }
            selected = selectedChips.map(\.rarity)
            selectionKnown = true
        }
    }
}

// MARK: - Debug snapshots & log file

enum Debug {
    static var folder: URL {
        let d = Categories.fileURL.deletingLastPathComponent().appendingPathComponent("debug", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static var logURL: URL { Categories.fileURL.deletingLastPathComponent().appendingPathComponent("log.txt") }

    static func log(_ line: String) {
        let data = Data((line + "\n").utf8)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
           (attrs[.size] as? Int ?? 0) > 2_000_000 {
            try? FileManager.default.removeItem(at: logURL.appendingPathExtension("old"))
            try? FileManager.default.moveItem(at: logURL, to: logURL.appendingPathExtension("old"))
        }
        if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: logURL) }
    }

    /// Saves the picture and everything OCR read from it, so a problem screen can be inspected later.
    @discardableResult
    static func snapshot(_ img: CGImage, hits: [TextHit], label: String, in dir: URL = folder) -> URL {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let base = dir.appendingPathComponent("\(f.string(from: Date()))-\(label)")
        if let dest = CGImageDestinationCreateWithURL(base.appendingPathExtension("png") as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
        }
        let text = hits.sorted { $0.box.midY > $1.box.midY }
            .map { String(format: "y=%.3f x=%.3f-%.3f h=%.3f  ", $0.box.midY, $0.box.minX, $0.box.maxX, $0.box.height) + $0.text }
            .joined(separator: "\n")
        try? ("\(img.width)x\(img.height)\n" + text).write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }),
           files.count > 80 {
            for old in files.prefix(files.count - 80) { try? FileManager.default.removeItem(at: old) }
        }
        return base
    }

    /// One-off capture of the game window (used by --snapshot).
    static func capture(app: String) async throws -> CGImage? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let me = ProcessInfo.processInfo.processIdentifier
        guard let win = content.windows.filter({ w in
            guard let a = w.owningApplication, a.processID != me else { return false }
            return a.applicationName.lowercased() == app.lowercased() && w.frame.width > 150 && w.frame.height > 150
        }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(win.frame.width * scale); cfg.height = Int(win.frame.height * scale)
        cfg.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    /// This app's own main window (for promo pictures).
    static func captureOwnWindow() async throws -> CGImage? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let me = ProcessInfo.processInfo.processIdentifier
        guard let win = content.windows.filter({ $0.owningApplication?.processID == me && $0.frame.width > 400 && $0.frame.height > 300 })
            .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(win.frame.width * scale); cfg.height = Int(win.frame.height * scale)
        cfg.showsCursor = false; cfg.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    static func writePNG(_ img: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
    }
}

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
    private func save() {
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

// MARK: - Now playing background

/// Where the now-playing background takes its song from.
enum MusicSource: String, CaseIterable, Identifiable {
    case nowPlaying = "Now Playing", appleMusic = "Apple Music", spotify = "Spotify"
    var id: String { rawValue }
}

/// Watches what's playing (only while the setting is on) and turns the cover art into a few colours for the
/// animated background. Music and Spotify are only asked when they're already open — never launched. Nothing is
/// sent anywhere; for Spotify the cover is downloaded from Spotify's own image server, since that's the only way
/// to get it.
@MainActor final class NowPlayingWatcher: ObservableObject {
    static let shared = NowPlayingWatcher()
    @Published var enabled = Store.bool("nowPlayingOn", false) { didSet { Store.set(enabled, "nowPlayingOn"); restart() } }
    @Published var source = MusicSource(rawValue: Store.str("nowPlayingSource", MusicSource.nowPlaying.rawValue)) ?? .nowPlaying {
        didSet { Store.set(source.rawValue, "nowPlayingSource"); lastKey = ""; restart() }
    }
    /// Colours from the current cover, brightest-and-most-colourful first. Empty when nothing is playing.
    @Published private(set) var colors: [Color] = []
    @Published private(set) var track = ""
    @Published private(set) var status = "Off"
    private var timer: Timer?
    private var lastKey = ""
    private var busy = false
    nonisolated static let queue = DispatchQueue(label: "smt.nowplaying")

    init() { restart() }

    private func restart() {
        timer?.invalidate(); timer = nil
        guard enabled else { colors = []; track = ""; status = "Off"; lastKey = ""; return }
        status = "Looking for music…"
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in Task { @MainActor in NowPlayingWatcher.shared.poll() } }
    }

    private func poll() {
        guard enabled, !busy else { return }
        busy = true
        let src = source, known = lastKey
        Self.queue.async {
            let r = NowPlayingWatcher.read(src, skipArtFor: known)
            DispatchQueue.main.async { [self] in
                busy = false
                guard enabled, src == source else { return }
                guard let r else {
                    if !colors.isEmpty || track.isEmpty == false { withAnimation(.easeInOut(duration: 1.2)) { colors = [] } }
                    track = ""; lastKey = ""
                    status = src == .nowPlaying ? "No song in Music or Spotify" : "No song in \(src.rawValue)"
                    return
                }
                track = r.title + (r.artist.isEmpty ? "" : " — \(r.artist)")
                status = (r.playing ? "Playing: " : "Paused: ") + track
                guard r.key != lastKey else { return }
                lastKey = r.key
                if let img = r.art {
                    let c = ArtColors.extract(img)
                    withAnimation(.easeInOut(duration: 1.6)) { colors = c }
                } else {
                    // No cover from the player (streamed Apple Music songs don't share theirs): look it up.
                    let show: @MainActor (CGImage?) -> Void = { img in
                        guard let img, self.lastKey == r.key else { return }
                        withAnimation(.easeInOut(duration: 1.6)) { self.colors = ArtColors.extract(img) }
                    }
                    if let u = r.artURL { Self.fetch(u, done: show) }
                    else { Self.lookUpArt(title: r.title, artist: r.artist) { u in if let u { Self.fetch(u, done: show) } } }
                }
            }
        }
    }

    struct Reading { var key: String; var title: String; var artist: String; var art: CGImage?; var artURL: URL?; var playing = true }

    nonisolated static func running(_ bundle: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty
    }

    /// Runs on `queue`. Returns nil when nothing is playing from that source.
    nonisolated static func read(_ src: MusicSource, skipArtFor known: String) -> Reading? {
        switch src {
        case .appleMusic: return appleMusic(skipArtFor: known)
        case .spotify: return spotify()
        case .nowPlaying:
            let all = [mediaRemote(), appleMusic(skipArtFor: known), spotify()].compactMap { $0 }
            return all.first(where: \.playing) ?? all.first
        }
    }

    nonisolated static func appleMusic(skipArtFor known: String) -> Reading? {
        guard running("com.apple.Music") else { return nil }
        let script = """
        tell application id "com.apple.Music"
            if player state is stopped then return {}
            set t to current track
            set out to {name of t, artist of t, album of t, (player state is playing)}
            return out
        end tell
        """
        guard let d = runScript(script), d.numberOfItems >= 3 else { return nil }
        let title = d.atIndex(1)?.stringValue ?? "", artist = d.atIndex(2)?.stringValue ?? ""
        let key = "music|\(title)|\(artist)|\(d.atIndex(3)?.stringValue ?? "")"
        let playing = d.numberOfItems >= 4 ? (d.atIndex(4)?.booleanValue ?? true) : true
        var art: CGImage?
        if key != known, let a = runScript("""
            tell application id "com.apple.Music"
                try
                    return raw data of artwork 1 of current track
                end try
            end tell
            """), let img = NSImage(data: a.data) {
            art = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return Reading(key: key, title: title, artist: artist, art: art, artURL: nil, playing: playing)
    }

    nonisolated static func spotify() -> Reading? {
        guard running("com.spotify.client") else { return nil }
        let script = """
        tell application id "com.spotify.client"
            if player state is stopped then return {}
            set t to current track
            return {name of t, artist of t, artwork url of t, id of t, (player state is playing)}
        end tell
        """
        guard let d = runScript(script), d.numberOfItems >= 4 else { return nil }
        let title = d.atIndex(1)?.stringValue ?? "", artist = d.atIndex(2)?.stringValue ?? ""
        // Only Spotify's own image server.
        let u = (d.atIndex(3)?.stringValue).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && ($0.host ?? "").hasSuffix("scdn.co") ? $0 : nil }
        let playing = d.numberOfItems >= 5 ? (d.atIndex(5)?.booleanValue ?? true) : true
        return Reading(key: "spotify|\(d.atIndex(4)?.stringValue ?? title)", title: title, artist: artist, art: nil, artURL: u, playing: playing)
    }

    /// The system's Now Playing (any app). macOS may not share this with other apps; then Music and Spotify are asked.
    nonisolated static func mediaRemote() -> Reading? {
        typealias GetInfo = @convention(c) (DispatchQueue, @escaping @convention(block) (NSDictionary?) -> Void) -> Void
        guard let h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY),
              let sym = dlsym(h, "MRMediaRemoteGetNowPlayingInfo") else { return nil }
        let get = unsafeBitCast(sym, to: GetInfo.self)
        let done = DispatchSemaphore(value: 0)
        var info: NSDictionary?
        get(DispatchQueue.global()) { d in info = d; done.signal() }
        guard done.wait(timeout: .now() + 1.5) == .success, let i = info,
              let title = i["kMRMediaRemoteNowPlayingInfoTitle"] as? String, !title.isEmpty else { return nil }
        let playing = (i["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double ?? 1) > 0
        let artist = i["kMRMediaRemoteNowPlayingInfoArtist"] as? String ?? ""
        let art = (i["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data).flatMap { NSImage(data: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        return Reading(key: "mr|\(title)|\(artist)", title: title, artist: artist, art: art, artURL: nil, playing: playing)
    }

    nonisolated static func runScript(_ src: String) -> NSAppleEventDescriptor? {
        var err: NSDictionary?
        let d = NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil ? d : nil
    }

    /// Finds a song's cover with Apple's public iTunes search (sends only the title and artist). Cached per song.
    private static var artCache: [String: URL] = [:]
    static func lookUpArt(title: String, artist: String, done: @escaping @MainActor (URL?) -> Void) {
        let key = (title + "|" + artist).lowercased()
        if let u = artCache[key] { done(u); return }
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [.init(name: "term", value: "\(title) \(artist)"), .init(name: "media", value: "music"),
                        .init(name: "entity", value: "song"), .init(name: "limit", value: "5")]
        guard let url = c.url else { done(nil); return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            var found: URL?
            if let data, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let res = o["results"] as? [[String: Any]] {
                // Prefer a result by the same artist; any result otherwise.
                let pick = res.first { ($0["artistName"] as? String)?.lowercased().contains(artist.lowercased().split(separator: ",").first.map(String.init) ?? artist.lowercased()) ?? false } ?? res.first
                if let s = pick?["artworkUrl100"] as? String {
                    found = URL(string: s.replacingOccurrences(of: "100x100bb", with: "600x600bb"))
                    if let h = found?.host, !h.hasSuffix("mzstatic.com") { found = nil }   // Apple's image server only
                }
            }
            Task { @MainActor in if let f = found { artCache[key] = f }; done(found) }
        }.resume()
    }

    nonisolated static func fetch(_ u: URL, done: @escaping @MainActor (CGImage?) -> Void) {
        URLSession.shared.dataTask(with: u) { data, _, _ in
            let img = data.flatMap { NSImage(data: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            Task { @MainActor in done(img) }
        }.resume()
    }
}

/// The few colours that make a cover art recognisable: buckets of similar colours, scored by how much of the cover
/// they fill and how colourful they are, toned down so text stays readable on top.
enum ArtColors {
    static func extract(_ img: CGImage) -> [Color] {
        let n = 32
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
        struct Bucket { var r = 0.0, g = 0.0, b = 0.0, n = 0.0 }
        var buckets: [Int: Bucket] = [:]
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
            let k = Int(r * 5.99) * 36 + Int(g * 5.99) * 6 + Int(b * 5.99)
            var v = buckets[k] ?? Bucket(); v.r += r; v.g += g; v.b += b; v.n += 1; buckets[k] = v
        }
        typealias HSB = (h: Double, s: Double, v: Double, score: Double)
        var cands: [HSB] = buckets.values.map { b in
            let c = NSColor(red: b.r / b.n, green: b.g / b.n, blue: b.b / b.n, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &v, alpha: nil)
            let share = b.n / Double(n * n)
            return (Double(h), Double(s), Double(v), share * (0.25 + Double(s)) * (0.3 + min(Double(v), 0.8)))
        }
        cands.sort { $0.score > $1.score }
        var picked: [HSB] = []
        for c in cands where picked.count < 4 {
            // Skip near-duplicates (same hue family and similar brightness).
            let close = picked.contains { p in
                let dh = min(abs(p.h - c.h), 1 - abs(p.h - c.h))
                return (dh < 0.06 || (p.s < 0.15 && c.s < 0.15)) && abs(p.v - c.v) < 0.25
            }
            if !close { picked.append(c) }
        }
        return picked.map { Color(hue: $0.h, saturation: min($0.s * 1.1, 0.85), brightness: min(max($0.v, 0.25), 0.72)) }
    }
}

/// Slowly drifting, blurred colours from the song's cover behind everything. Still when Reduce Motion is on.
struct NowPlayingBackdrop: View {
    let colors: [Color]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let c = (colors + colors + colors).prefix(9).map { $0 }
        TimelineView(.animation(minimumInterval: 1 / 10, paused: reduceMotion)) { ctx in
            let t = reduceMotion ? 0 : ctx.date.timeIntervalSinceReferenceDate / 9
            let w = { (a: Double, b: Double) in Float(0.5 + 0.22 * sin(t * a + b)) }
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [w(0.7, 1), 0], [1, 0],
                [0, w(0.9, 2)], [w(0.6, 3), w(0.8, 4)], [1, w(0.5, 5)],
                [0, 1], [w(0.8, 6), 1], [1, 1],
            ], colors: [c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8]])
        }
        .overlay(Theme.base.opacity(0.45))      // keeps text and cards readable
        .ignoresSafeArea()
    }
}

// MARK: - UI polish hook

extension View {
    /// Fallback for `.uiPolish`: does nothing. polish.swift has the real one (Swift picks it over this one because
    /// this has an extra defaulted parameter), so removing polish.swift simply turns the polish off.
    func uiPolish(e: Engine, page: String, _ fallback: Void = ()) -> some View { self }
}

// MARK: - First-run setup guide

/// Opens on the first launch of a new install (and from Settings → Advanced): permissions, how you play,
/// what the bot may do, and which mode to start in. Everything that sells, trades or spends stays off unless switched on here.
struct SetupGuide: View {
    @ObservedObject var e: Engine
    var close: () -> Void
    @State private var step = 0
    private let steps = ["Welcome", "Permissions", "How you play", "What it may do", "Ready"]

    var body: some View {
        VStack(spacing: 0) {
            // progress dots
            HStack(spacing: 8) {
                ForEach(steps.indices, id: \.self) { i in
                    Capsule().fill(i <= step ? Theme.accent : Color.white.opacity(0.12))
                        .frame(width: i == step ? 26 : 8, height: 8)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: step)
            .padding(.top, 22)

            Group {
                switch step {
                case 0: welcome
                case 1: permissions
                case 2: howYouPlay
                case 3: whatItMayDo
                default: ready
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 34).padding(.top, 22)
            .id(step)

            HStack {
                if step > 0 { Button("Back") { step -= 1 }.buttonStyle(.borderless) }
                Spacer()
                Button("Skip") { finish() }.buttonStyle(.borderless).foregroundStyle(Theme.muted)
                Button(step == steps.count - 1 ? "Finish" : "Continue") {
                    if step == steps.count - 1 { finish() } else { step += 1 }
                }
                .buttonStyle(PillButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .padding(24)
        }
        .frame(width: 600, height: 540)
        .background(Theme.base)
        .environment(\.colorScheme, .dark)
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            if step == 1 { e.refreshPermissions() }
        }
    }

    private func finish() { Store.set(true, "setupDone"); close() }

    private func title(_ t: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t).font(Theme.display(30)).foregroundStyle(Theme.ink)
            Text(sub).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 14)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Welcome to Soundmap Stat Tools", "It plays Soundmap's quest grind for you: merges songs, claims rewards, handles trades and opens drops, while you watch or do something else.")
            Label("Never spends gems, diamonds or real money.", systemImage: "checkmark.shield.fill").foregroundStyle(Theme.accent)
            Label("Never trades, merges, posts or sells shinies or rare cards.", systemImage: "sparkles").foregroundStyle(Theme.ink)
            Label("Anything that sells, trades or spends coins starts off.", systemImage: "switch.2").foregroundStyle(Theme.ink)
            Text("This app is unofficial and not affiliated with Soundmap. Automating a game can break its terms of service — use it at your own risk.")
                .font(.caption).foregroundStyle(.orange).padding(.top, 8)
        }
    }

    private func permRow(_ name: String, _ why: String, _ ok: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(ok ? Theme.accent : Theme.muted)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text(why).font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Two permissions", "macOS asks you to allow these once. They tick themselves off here when they're on.")
            permRow("Screen Recording", "So the bot can see the game window. It only captures that window.", e.screenOK)
            permRow("Accessibility", "So it can tap and scroll in the game, and so Esc and ⌘9 work from any app.", e.axOK)
            HStack {
                Button("Open System Settings") { e.requestPermissions() }
                if !(e.screenOK && e.axOK) {
                    Button("Relaunch") { e.relaunch() }.buttonStyle(.borderless)
                }
            }
            .padding(.top, 4)
            if !(e.screenOK && e.axOK) {
                Text("Turned them on but they don't tick? Press Relaunch: macOS sometimes needs the app restarted.").font(.caption).subtle()
            }
        }
    }

    private var howYouPlay: some View {
        VStack(alignment: .leading, spacing: 12) {
            title("How do you play Soundmap?", "The bot reads whichever window you choose here. You can change it later in Settings → Advanced.")
            ForEach([("iPhone Mirroring", "iPhone Mirroring", "The game on your iPhone, shown on the Mac (macOS 15 or later)."),
                     ("Soundmap", "Soundmap (Mac app)", "The iPhone/iPad app running on an Apple-silicon Mac.")], id: \.0) { tag, name, sub in
                Button { e.targetApp = tag } label: {
                    HStack(spacing: 12) {
                        Image(systemName: e.targetApp == tag ? "largecircle.fill.circle" : "circle").font(.title2)
                            .foregroundStyle(e.targetApp == tag ? Theme.accent : Theme.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(.headline).foregroundStyle(Theme.ink)
                            Text(sub).font(.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                    }
                    .padding(12).contentShape(Rectangle())
                    .background(RoundedRectangle(cornerRadius: 12).fill(e.targetApp == tag ? Theme.accent.opacity(0.12) : Theme.panel))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var whatItMayDo: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("What may it do?", "Switch on only what you want. All of these can be changed later in Settings.")
            choice("Accept fair trade offers in my inbox", $e.inboxOn)
            choice("Post Common/Uncommon songs on the market", $e.listOn)
            choice("Sell 2 songs when an artist's catalog is full", $e.sellFromCollection)
            choice("Use Trader+ re-rolls (only if you have Super Trader Boost)", $e.traderPlus)
            choice("Mac notifications (Epics, shinies, if it gets stuck)", $e.notifyOn)
            Text("Shinies, Epics and other rare cards are never traded, merged, posted or sold, whatever you choose here.").font(.caption).subtle().padding(.top, 4)
        }
        .toggleStyle(.switch)
    }

    private func choice(_ label: String, _ on: Binding<Bool>) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.ink)
            Spacer()
            Toggle("", isOn: on).labelsHidden().toggleStyle(.switch)
        }
        .padding(.vertical, 2)
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("You're set", "Pick a mode. Open Soundmap on the map screen, then press Start on the Dashboard.")
            HStack(spacing: 12) {
                ForEach(Mode.allCases, id: \.self) { m in
                    Button { e.mode = m } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(m.rawValue).font(.headline).foregroundStyle(Theme.ink)
                            Text(m == .quests ? "Merges quests and collects rewards. Never spends coins." : "Opens drops within a coin budget you set.")
                                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14).frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 14).fill(e.mode == m ? Theme.accent.opacity(0.14) : Theme.panel))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(e.mode == m ? Theme.accent : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            Label("\(e.shortcuts[.stop]?.label ?? "The stop shortcut") stops the bot from any app. \(e.shortcuts[.pause]?.label ?? "The pause shortcut") pauses and resumes.", systemImage: "keyboard")
                .font(.callout).foregroundStyle(Theme.ink)
            Label("The Guide page explains every screen and setting.", systemImage: "book").font(.callout).foregroundStyle(Theme.ink)
        }
    }
}

// MARK: - Developer mode (password protected)

/// The developer password: only a salted SHA-256 hash is kept (in the app's preferences), never the password itself.
enum DevPassword {
    static var isSet: Bool { !(Store.str("devPassHash", "")).isEmpty }
    private static func hash(_ pw: String, _ salt: String) -> String {
        SHA256.hash(data: Data((salt + "|" + pw).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func set(_ pw: String) {
        let salt = UUID().uuidString
        Store.set(salt, "devPassSalt"); Store.set(hash(pw, salt), "devPassHash")
    }
    static func check(_ pw: String) -> Bool {
        let salt = Store.str("devPassSalt", ""), h = Store.str("devPassHash", "")
        return !h.isEmpty && hash(pw, salt) == h
    }
}

extension XPTracker {
    /// Developer mode: ends a Double XP preview straight away.
    func endDoubleXPPreview() { doubleUntil = nil; save() }
}

/// Settings → Advanced → Developer mode. Tools for testing what the bot will do on event screens and popups,
/// without touching the game: a screen tester (reads a screenshot and shows every decision) and previews.
struct DevModeView: View {
    @ObservedObject var e: Engine
    var close: () -> Void
    @State var unlocked = false
    @State private var pw = ""
    @State private var pw2 = ""
    @State private var wrong = false
    @State private var result: [(String, String)] = []
    @State private var testing = false
    @State private var picked: String?
    @State private var showPrize = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Developer mode", systemImage: "hammer.fill").font(.title2.weight(.bold))
                Spacer()
                if unlocked { Button("Lock") { unlocked = false; pw = "" }.buttonStyle(.borderless) }
                Button("Done") { close() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            if unlocked { tools } else { lock }
        }
        .frame(width: 680, height: 600)
        .background(Theme.base)
        .environment(\.colorScheme, .dark)
    }

    // Password
    private var lock: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "lock.fill").font(.system(size: 38)).foregroundStyle(Theme.muted)
            if DevPassword.isSet {
                Text("Enter the developer password").font(.headline)
                SecureField("Password", text: $pw).textFieldStyle(.roundedBorder).frame(width: 260)
                    .onSubmit(tryUnlock)
                if wrong { Text("That's not it.").font(.caption).foregroundStyle(.red) }
                Button("Unlock", action: tryUnlock).buttonStyle(PillButtonStyle()).disabled(pw.isEmpty)
            } else {
                Text("Choose a developer password").font(.headline)
                Text("Only a scrambled (hashed) copy is saved on this Mac.").font(.caption).subtle()
                SecureField("Password (6+ characters)", text: $pw).textFieldStyle(.roundedBorder).frame(width: 260)
                SecureField("Type it again", text: $pw2).textFieldStyle(.roundedBorder).frame(width: 260)
                if wrong { Text("They don't match, or it's shorter than 6 characters.").font(.caption).foregroundStyle(.red) }
                Button("Set password") {
                    guard pw.count >= 6, pw == pw2 else { wrong = true; return }
                    DevPassword.set(pw); pw = ""; pw2 = ""; wrong = false; unlocked = true
                }
                .buttonStyle(PillButtonStyle()).disabled(pw.isEmpty || pw2.isEmpty)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func tryUnlock() {
        if DevPassword.check(pw) { unlocked = true; wrong = false; pw = "" } else { wrong = true }
    }

    // Tools
    private var tools: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card(title: "Screen tester", icon: "viewfinder", tint: .teal) {
                    Text("Reads a game screenshot the way the bot would and shows every decision. Nothing is tapped.").font(.caption).subtle()
                    HStack {
                        Menu(picked ?? "Saved samples") {
                            ForEach(samples, id: \.self) { f in Button(f) { test(SelfCheck.folder.appendingPathComponent(f)) } }
                        }
                        .frame(width: 280)
                        Button("Choose a screenshot…") {
                            let p = NSOpenPanel(); p.allowedContentTypes = [.png, .jpeg]; p.allowsMultipleSelection = false
                            if p.runModal() == .OK, let u = p.url { test(u) }
                        }
                        if testing { ProgressView().controlSize(.small) }
                    }
                    if !result.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(result.indices, id: \.self) { i in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(result[i].0).font(.caption.weight(.bold)).foregroundStyle(Theme.muted).frame(width: 120, alignment: .leading)
                                    Text(result[i].1).font(.caption.monospaced()).foregroundStyle(Theme.ink).textSelection(.enabled)
                                }
                            }
                        }
                        .padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel))
                    }
                }
                Card(title: "Event previews", icon: "sparkles", tint: .purple) {
                    Text("Shows what you'd see during an event. Off-limits while the bot is running, so a real run is never affected.").font(.caption).subtle()
                    HStack {
                        Button(XPTracker.shared.doubleActive ? "End Double XP preview" : "Preview Double XP (2 min)") {
                            if XPTracker.shared.doubleActive { XPTracker.shared.endDoubleXPPreview() }
                            else { XPTracker.shared.sawDoubleXP(left: 120) }
                        }
                        Button(showPrize ? "Hide event prize" : "Preview an event prize") { showPrize.toggle() }
                        Button("Send a test alert") { e.notify(.rare, "✨ Epic pulled (test)", "Sample alert from developer mode.") }
                    }
                    .disabled(e.running)
                    if showPrize {
                        EventRewardCard(reward: EventReward(id: "dev-preview", date: Date(), event: "Christmas", found: "Ornament",
                                                            prize: "100 coins", amount: 100, kind: "coins", file: nil))
                            .frame(width: 220)
                    }
                }
            }
            .padding(20)
        }
    }

    private var samples: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: SelfCheck.folder.path)) ?? [])
            .filter { $0.hasSuffix(".png") }
            .sorted { a, b in (a.hasPrefix("sample") ? 0 : 1, a) < (b.hasPrefix("sample") ? 0 : 1, b) }
    }

    private func test(_ url: URL) {
        picked = url.lastPathComponent; testing = true; result = []
        let cats = e.cats, ol = e.openLabel, cl = e.collectLabel
        Task.detached(priority: .userInitiated) {
            let final = DevModeView.readScreen(url, cats: cats, openLabel: ol, collectLabel: cl)
            await MainActor.run { result = final; testing = false }
        }
    }

    /// Everything the bot would read and decide on a screenshot (no taps). Also used by `--dev-test`.
    nonisolated static func readScreen(_ url: URL, cats: Categories, openLabel ol: String, collectLabel cl: String) -> [(String, String)] {
        var out: [(String, String)] = []
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return [("Error", "Couldn't open that image.")]
        }
        let hits = (try? recognizeText(in: img)) ?? []
        out.append(("Text read", "\(hits.count) lines"))
        for line in SelfCheck.signature(img, cats: cats, openLabel: ol, collectLabel: cl).split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            out.append((String(parts.first ?? ""), String(parts.count > 1 ? parts[1] : "").trimmingCharacters(in: .whitespaces)))
        }
        if let d = PopupKnowledge.read(hits, image: img) {
            out.append(("Popup", "\(d.kind.rawValue): “\(d.message)” → \(d.button.map { "would press “\($0.text)”" } ?? "leaves it to you")"))
        }
        if TradeView.isInbox(hits) {
            let t = TradeView(hits: hits, image: img, cats: cats)
            out.append(("Trade", "\(t.from ?? "?"): theirs \(t.theirs.joined(separator: "+")) · mine \(t.mine.joined(separator: "+")) → \(t.unfairReason(cats: cats).map { "unfair: \($0)" } ?? "fair")"))
        }
        // Same checks as the Double XP watcher.
        if hits.contains(where: { $0.low.contains("double xp event") || $0.low.contains("double amount the xp") || $0.low.contains("base level xp") }),
           let ok = hits.first(where: { $0.low.hasPrefix("got it") }) {
            out.append(("Double XP", "info popup → would press “\(ok.text)” and start counting Double XP"))
        } else if let left = XPTracker.doubleXPBanner(hits) {
            out.append(("Double XP", "banner → on\(left.map { " for \(Int($0) / 3600) h \(Int($0) % 3600 / 60) min" } ?? "")"))
        }
        let q = QuestView(hits: hits, cats: cats, image: img)
        out.append(("Quest screen", "\(q.kind)"))
        if let ev = EventScreen.read(hits) { out.append(("Event screen", "\(ev.event) · \(ev.page)")) }
        return out
    }
}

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
    static let colors: [Color] = [Color(hex: "#FF4D5E"), Color(hex: "#C98A2E"), Color(hex: "#6EE07A"), Color(hex: "#5AA8FF"),
                                  Color(hex: "#C2304A"), Color(hex: "#FFC93C")]
    var body: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion ? 3600 : 0.9)) { tl in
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
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 10, paused: reduceMotion)) { tl in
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

// MARK: - Phone alerts and backups

/// Sends an alert to your phone through ntfy (the free ntfy app subscribes to a topic name you pick). Nothing is sent
/// unless you switch it on and enter a topic in Settings → Alerts. A full https:// address works for your own server.
enum PhoneAlert {
    static func url(_ topic: String) -> URL? {
        let t = topic.trimmingCharacters(in: .whitespaces)
        if t.lowercased().hasPrefix("https://") { return URL(string: t) }
        let clean = t.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return clean.isEmpty ? nil : URL(string: "https://ntfy.sh/\(clean)")
    }
    static func send(_ topic: String, _ title: String, _ body: String, done: ((Bool) -> Void)? = nil) {
        guard let u = url(topic) else { done?(false); return }
        var req = URLRequest(url: u); req.httpMethod = "POST"; req.timeoutInterval = 15
        req.setValue(title.data(using: .ascii, allowLossyConversion: true).flatMap { String(data: $0, encoding: .ascii) } ?? "Soundmap", forHTTPHeaderField: "Title")
        req.setValue("musical_note", forHTTPHeaderField: "Tags")
        req.httpBody = Data(body.utf8)
        URLSession.shared.dataTask(with: req) { _, resp, err in
            let ok = err == nil && ((resp as? HTTPURLResponse)?.statusCode ?? 0) < 300
            DispatchQueue.main.async { done?(ok) }
        }.resume()
    }
}

/// Zips your data (stats, showcase, XP, artist memory, settings) — not the debug screenshots — into a backup.
/// Made automatically when the app is updated (newest 5 kept), or any time from Settings → Advanced.
enum Backup {
    static var folder: URL {
        Categories.dataFolder.deletingLastPathComponent().appendingPathComponent("Soundmap Stat Tools Backups", isDirectory: true)
    }
    @discardableResult
    static func make(to dest: URL? = nil) -> URL? {
        let fm = FileManager.default
        let data = Categories.dataFolder
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        // Settings live in the app's preferences: put a copy next to the data for the zip.
        let prefs = data.appendingPathComponent("settings-backup.plist")
        if let dom = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "local.soundmaptools") {
            (dom as NSDictionary).write(to: prefs, atomically: true)
        }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"
        let out = dest ?? folder.appendingPathComponent("Soundmap Stat Tools \(f.string(from: Date())).zip")
        try? fm.removeItem(at: out)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = data
        p.arguments = ["-r", "-q", "-y", out.path, ".", "-x", "debug/*", "promo/*", "selfcheck/*", "*.DS_Store", "log.txt.old"]
        do { try p.run(); p.waitUntilExit() } catch { return nil }
        guard p.terminationStatus == 0 else { return nil }
        if dest == nil {
            let all = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "zip" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
            for old in all.dropFirst(5) { try? fm.removeItem(at: old) }
        }
        return out
    }
    /// After an update (a different version or build than last launch), back up once, in the background.
    static func autoIfUpdated() {
        let v = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") + "-"
            + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?")
        guard Store.str("lastBackupVersion", "") != v else { return }
        Store.set(v, "lastBackupVersion")
        DispatchQueue.global(qos: .utility).async { make() }
    }
}

// MARK: - Self-check

/// Re-reads a set of saved game screenshots with the current build and compares what it makes of each one (what the
/// spend guard refuses, cards, event and Double XP screens, the level screen) against the last accepted results.
/// Catches a change that breaks screen reading before a live run does. The screenshots are kept in selfcheck/
/// (copied from debug/, which gets cleared out over time); accepted results in selfcheck-baseline.json.
enum SelfCheck {
    struct Result: Identifiable {
        var id: String { file }
        let file: String
        let now: String
        let before: String?
        var changed: Bool { before != nil && before != now }
        var isNew: Bool { before == nil }
    }
    static var folder: URL { Categories.dataFolder.appendingPathComponent("selfcheck", isDirectory: true) }
    static var baselineURL: URL { Categories.dataFolder.appendingPathComponent("selfcheck-baseline.json") }
    static let keep = 80

    static func baseline() -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: baselineURL))) ?? [:]
    }
    static func accept(_ results: [Result]) {
        var b = baseline()
        for r in results { b[r.file] = r.now }
        let files = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        b = b.filter { files.contains($0.key) }
        if let d = try? JSONEncoder().encode(b) { try? d.write(to: baselineURL, options: .atomic) }
    }

    /// Copies screenshots from debug/ that aren't in the set yet (newest first), keeping at most `keep`.
    static func collect(extra: [URL] = []) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let have = Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
        let debug = ((try? fm.contentsOfDirectory(at: Debug.folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for u in extra + debug where !have.contains(u.lastPathComponent) {
            let n = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).count
            if n >= keep { break }
            try? fm.copyItem(at: u, to: folder.appendingPathComponent(u.lastPathComponent))
        }
    }

    /// What this build reads from one screenshot, as one line per check.
    static func signature(_ img: CGImage, cats: Categories, openLabel: String, collectLabel: String) -> String {
        let hits = (try? recognizeText(in: img)) ?? []
        var out: [String] = []
        let blocked = hits.filter { $0.box.midY > 0.065 && $0.box.midY < 0.9 }
            .compactMap { h in SpendGuard.blockReason(tap: h, hits: hits, image: img, allowCoins: false).map { "\(h.text) → \($0.prefix(40))" } }
        out.append("guard: " + (blocked.isEmpty ? "nothing refused" : blocked.sorted().joined(separator: " | ")))
        let sc = Screen(hits: hits, image: img, cats: cats, openLabel: openLabel, collectLabel: collectLabel)
        if sc.collectButton != nil || sc.openButton != nil {
            out.append("card: \(sc.title ?? "-") / \(sc.artist ?? "-") / \(sc.rarity ?? "-")\(sc.openButton != nil ? " / open \(sc.openCost.map(String.init) ?? "?")" : "")\(sc.sellButton != nil ? " / sell \(sc.sellValue.map(String.init) ?? "?")" : "")")
        }
        if let ev = EventScreen.read(hits) { out.append("event: \(ev.event) \(ev.page) [\(ev.button?.text ?? "-")]") }
        if let d = XPTracker.doubleXPBanner(hits) { out.append("double xp: \(d.map { "\(Int($0)) s" } ?? "no time")") }
        if let x = XPTracker.read(img) { out.append("level: \(x.level), \(x.xpToLevel) to go") }
        return out.joined(separator: "\n")
    }

    /// Runs the check on every screenshot in the set. `progress` gets (done, total).
    static func run(cats: Categories, openLabel: String, collectLabel: String, progress: ((Int, Int) -> Void)? = nil) -> [Result] {
        collect()
        let base = baseline()
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var out: [Result] = []
        for (i, u) in files.enumerated() {
            progress?(i, files.count)
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            out.append(Result(file: u.lastPathComponent, now: signature(img, cats: cats, openLabel: openLabel, collectLabel: collectLabel),
                              before: base[u.lastPathComponent]))
        }
        progress?(files.count, files.count)
        return out
    }
}

// MARK: - Mac notifications

enum NotifyKind: String, CaseIterable, Identifiable {
    case stuck, closed, rare, milestone, stopped, trades
    var id: String { rawValue }
    var label: String {
        switch self {
        case .stuck: return "Bot is stuck on a screen"
        case .closed: return "Soundmap closed / iPhone Mirroring paused"
        case .rare: return "Never-sell rarity pulled (Epic, Radiant…)"
        case .milestone: return "Every N quests completed"
        case .stopped: return "Bot stopped by itself"
        case .trades: return "Trade completed"
        }
    }
    var icon: String {
        switch self {
        case .stuck: return "exclamationmark.triangle.fill"
        case .closed: return "iphone.slash"
        case .rare: return "star.fill"
        case .milestone: return "checkmark.seal.fill"
        case .stopped: return "stop.circle.fill"
        case .trades: return "arrow.left.arrow.right"
        }
    }
    var color: Color {
        switch self {
        case .stuck: return .orange
        case .closed: return .red
        case .rare: return .pink
        case .milestone: return .green
        case .stopped: return .gray
        case .trades: return .blue
        }
    }
    var defaultOn: Bool { self != .trades }
}

enum Notify {
    static func requestPermission(_ done: ((Bool) -> Void)? = nil) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            DispatchQueue.main.async { done?(ok) }
        }
    }
    static func send(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

// MARK: - Clicking

/// When the bot last sent mouse or keyboard input of its own (to tell it apart from yours).
nonisolated(unsafe) var lastSyntheticAt = Date.distantPast

/// Seconds since you last moved the mouse, clicked, scrolled or typed — ignoring the bot's own input.
func userIdleSeconds() -> Double {
    let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown, .flagsChanged]
    let since = types.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 999
    let ours = Date().timeIntervalSince(lastSyntheticAt)
    return since + 0.03 >= ours ? 999 : since     // the newest event was the bot's own
}

func click(at p: CGPoint) {
    lastSyntheticAt = Date()
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(60_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(70_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}

/// How fast the mouse clicks. The pointer jumps straight to the spot (no gliding); these are the only pauses:
/// after the jump (so the game sees where the pointer is) and between button down and up (so it counts as a tap).
enum ClickSpeed: String, CaseIterable, Identifiable {
    case instant = "Instant", quick = "Quick", normal = "Normal"
    var id: String { rawValue }
    var moveWait: Int { switch self { case .instant: return 0; case .quick: return 8; case .normal: return 60 } }    // ms
    var hold: Int { switch self { case .instant: return 12; case .quick: return 25; case .normal: return 70 } }       // ms
    /// Pause between taps when adding several songs in a row.
    var burstGap: Int { switch self { case .instant: return 70; case .quick: return 120; case .normal: return 250 } } // ms
}

/// A click that doesn't freeze the app while it waits: the pointer jumps to the spot, then button down and up.
func quickClick(at p: CGPoint, _ c: ClickSpeed) async {
    lastSyntheticAt = Date()
    defer { lastSyntheticAt = Date() }
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    if c.moveWait > 0 { try? await Task.sleep(for: .milliseconds(c.moveWait)) }
    let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)
    let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)
    down?.setIntegerValueField(.mouseEventClickState, value: 1)
    up?.setIntegerValueField(.mouseEventClickState, value: 1)
    down?.post(tap: .cghidEventTap)
    try? await Task.sleep(for: .milliseconds(c.hold))
    up?.post(tap: .cghidEventTap)
}

/// Taps delivered to iPhone Mirroring while it stays behind your other windows (scrolls and swipes aren't accepted
/// this way, so those still use the real mouse) — your pointer
/// never moves. For the instant of each action the game is made the active app without raising its window, its
/// window is told it has focus, and each event is signed by the window server so the game accepts it. Then your app
/// gets activation back. Uses private macOS functions (looked up at runtime: if a macOS update removes them,
/// `available` is false and the bot uses normal clicks).
enum BackgroundInput {
    private typealias GetPSN = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32
    private typealias PostRec = @convention(c) (UnsafeRawPointer, UnsafePointer<UInt8>) -> Int32
    private typealias RecPtr = @convention(c) (CGEvent) -> UnsafeMutableRawPointer?
    private typealias SetAuth = @convention(c) (CGEvent, AnyObject) -> Void
    private typealias SetWinLoc = @convention(c) (CGEvent, CGPoint) -> Void
    private typealias SetField = @convention(c) (CGEvent, UInt32, Int64) -> Void
    private typealias PostPid = @convention(c) (pid_t, CGEvent) -> Void
    private typealias GetFront = @convention(c) (UnsafeMutableRawPointer) -> Int32
    private typealias SetFront = @convention(c) (UnsafeRawPointer, UInt32, UInt32) -> Int32
    private typealias MsgFn = @convention(c) (AnyClass, Selector, UnsafeMutableRawPointer, Int32, UInt32) -> Unmanaged<AnyObject>?

    private struct Fns {
        let getPSN: GetPSN, postRec: PostRec, recPtr: RecPtr, setAuth: SetAuth, setWinLoc: SetWinLoc, setField: SetField
        let postPid: PostPid, getFront: GetFront, setFront: SetFront, msg: MsgFn, cls: AnyClass, sel: Selector
    }
    private static let fns: Fns? = {
        guard let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let as_ = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let a = dlsym(as_, "GetProcessForPID"), let b = dlsym(sl, "SLPSPostEventRecordTo"),
              let c = dlsym(sl, "SLEventRecordPointer"), let d = dlsym(sl, "SLEventSetAuthenticationMessage"),
              let e = dlsym(sl, "SLEventSetWindowLocation"), let f = dlsym(sl, "SLEventSetIntegerValueField"),
              let g = dlsym(sl, "SLEventPostToPid"), let h = dlsym(sl, "_SLPSGetFrontProcess"),
              let i = dlsym(sl, "SLPSSetFrontProcessWithOptions"), let m = dlsym(dlopen(nil, RTLD_LAZY), "objc_msgSend"),
              let cls = NSClassFromString("SLSEventAuthenticationMessage") else { return nil }
        let sel = NSSelectorFromString("messageWithEventRecord:pid:version:")
        guard class_getClassMethod(cls, sel) != nil else { return nil }
        return Fns(getPSN: unsafeBitCast(a, to: GetPSN.self), postRec: unsafeBitCast(b, to: PostRec.self),
                   recPtr: unsafeBitCast(c, to: RecPtr.self), setAuth: unsafeBitCast(d, to: SetAuth.self),
                   setWinLoc: unsafeBitCast(e, to: SetWinLoc.self), setField: unsafeBitCast(f, to: SetField.self),
                   postPid: unsafeBitCast(g, to: PostPid.self), getFront: unsafeBitCast(h, to: GetFront.self),
                   setFront: unsafeBitCast(i, to: SetFront.self), msg: unsafeBitCast(m, to: MsgFn.self), cls: cls, sel: sel)
    }()
    static var available: Bool { fns != nil }
    nonisolated(unsafe) private static var number: Int64 = 0
    nonisolated(unsafe) private static var serial: Int64 = 0
    nonisolated(unsafe) static var signedCount = 0

    /// One delivery target: the game's process and window, and the window's top-left corner on screen.
    struct Target { var pid: pid_t; var window: UInt32; var origin: CGPoint }

    private static func psn(_ pid: pid_t) -> ProcessSerialNumber {
        var p = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: 0)
        _ = fns?.getPSN(pid, &p); return p
    }

    /// Tells the window it has key focus (without raising it).
    private static func focus(_ t: Target, _ psn: ProcessSerialNumber) {
        guard let f = fns else { return }
        var p = psn, wid = t.window
        for kind: UInt8 in [1, 2] {
            var b = [UInt8](repeating: 0, count: 0xf8); b[0x04] = 0xf8; b[0x08] = kind; b[0x3a] = 0x10
            for i in 0x20..<0x30 { b[i] = 0xff }
            withUnsafeBytes(of: &wid) { for i in 0..<4 { b[0x3c + i] = $0[i] } }
            _ = withUnsafePointer(to: &p) { f.postRec($0, b) }
        }
    }

    /// Builds, signs and sends one event to the game.
    private static func send(_ e: CGEvent, _ t: Target, at: CGPoint, click: Int64 = 0, newNumber: Bool = true) {
        guard let f = fns else { return }
        if newNumber { number += 1 }
        func set(_ k: UInt32, _ v: Int64) { e.setIntegerValueField(CGEventField(rawValue: k)!, value: v) }
        set(0, number); set(1, click); set(7, 3)
        set(51, Int64(t.window)); set(91, Int64(t.window)); set(92, Int64(t.window))
        if e.type == .leftMouseDown { set(2, 255); set(108, 1) }
        e.timestamp = UInt64(serial); set(58, serial); f.setField(e, 169, serial)
        f.setWinLoc(e, CGPoint(x: at.x - t.origin.x, y: at.y - t.origin.y))
        if let rec = f.recPtr(e), let m = f.msg(f.cls, f.sel, rec, t.pid, 0)?.takeUnretainedValue() { f.setAuth(e, m); signedCount += 1 }
        lastSyntheticAt = Date()
        f.postPid(t.pid, e)
    }

    /// Runs `body` with the game briefly active (window not raised), then gives activation back.
    private static func withGameActive(_ t: Target, _ body: (ProcessSerialNumber) async -> Void) async {
        guard let f = fns else { return }
        serial += 1
        var prev = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: 0)
        _ = f.getFront(&prev)
        var game = psn(t.pid)
        let wasFront = prev.highLongOfPSN == game.highLongOfPSN && prev.lowLongOfPSN == game.lowLongOfPSN
        // Always (even when the game is already in front): this is what points input at the game's window.
        _ = withUnsafePointer(to: &game) { f.setFront($0, t.window, 0x400) }   // 0x400: no windows raised
        try? await Task.sleep(for: .milliseconds(20))
        await body(game)
        if !wasFront {
            try? await Task.sleep(for: .milliseconds(40))
            _ = withUnsafePointer(to: &prev) { f.setFront($0, 0, 0x400) }
        }
    }

    nonisolated(unsafe) private static let source = CGEventSource(stateID: .hidSystemState)
    private static func mouse(_ type: CGEventType, _ p: CGPoint) -> CGEvent {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)!
    }

    /// An off-screen press first: the window takes it as its "click to focus", so the next input counts.
    /// The 100 ms pause after it is needed (shorter and the game ignores the input).
    private static func prime(_ t: Target, _ psn: ProcessSerialNumber, at p: CGPoint) async {
        send(mouse(.mouseMoved, p), t, at: p)
        try? await Task.sleep(for: .milliseconds(5))
        let off = CGPoint(x: -1, y: -1)
        focus(t, psn); send(mouse(.leftMouseDown, off), t, at: off, click: 1); send(mouse(.leftMouseUp, off), t, at: off, click: 1)
        try? await Task.sleep(for: .milliseconds(100))
    }

    static func click(_ t: Target, at p: CGPoint, hold: Int) async {
        await withGameActive(t) { psn in
            await prime(t, psn, at: p)
            focus(t, psn); send(mouse(.leftMouseDown, p), t, at: p, click: 1)
            try? await Task.sleep(for: .milliseconds(max(hold, 20)))
            send(mouse(.leftMouseUp, p), t, at: p, click: 1)
        }
    }

}

/// Click sent straight to the game process: no cursor movement, game doesn't need to be in front.
/// Not every app accepts these, so the engine falls back to normal clicks if they're ignored.
func clickInBackground(at p: CGPoint, pid: pid_t, hold: Int = 50) async {
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.postToPid(pid)
    try? await Task.sleep(for: .milliseconds(max(hold, 12)))
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.postToPid(pid)
}

/// Type text into the frontmost app (used for iPhone Mirroring's Search).
func typeText(_ text: String) {
    for ch in text {
        lastSyntheticAt = Date()
        var u = Array(String(ch).utf16)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u)
            e?.post(tap: .cghidEventTap)
        }
        usleep(30_000)
    }
}

func pressKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
    lastSyntheticAt = Date()
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }
}

/// Drag with the mouse (screen coordinates).
/// With `pid`, the drag goes straight to that app (background mode: your pointer doesn't move).
func drag(from a: CGPoint, to b: CGPoint, pid: pid_t? = nil) {
    let src = CGEventSource(stateID: .hidSystemState)
    let send = { (e: CGEvent?) in lastSyntheticAt = Date(); if let pid { e?.postToPid(pid) } else { e?.post(tap: .cghidEventTap) } }
    send(CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left))
    for i in 1...12 {
        let t = CGFloat(i) / 12
        let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        send(CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left))
        usleep(12_000)
    }
    send(CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left))
}

/// The phone's home screen (Soundmap got closed).
func isHomeScreen(_ hits: [TextHit]) -> Bool {
    let apps = ["facetime", "photos", "camera", "settings", "app store", "calendar", "maps", "wallet", "notes", "reminders", "clock", "weather", "messages", "phone", "safari", "mail", "music"]
    return hits.filter { apps.contains($0.low) }.count >= 4
}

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
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 20)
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
    private func save() {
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

// MARK: - Engine (state machine)

enum Phase: Equatable {
    case searching                              // look for an "Open for" button
    case opening(since: Date, tries: Int)       // clicked Open, waiting for the card
    case collecting(since: Date, tries: Int)    // clicked Collect, waiting for it to close
    case selling(since: Date, tries: Int)       // clicked Sell, waiting for it to close
}

/// When a Drops run ends by itself.
enum DropStop: String, CaseIterable, Identifiable {
    case never = "Never", pulls = "After X pulls", cooldown = "When the cooldown ends"
    var id: String { rawValue }
    var short: String { switch self { case .never: return "Never"; case .pulls: return "After X pulls"; case .cooldown: return "Cooldown ends" } }
}

enum CooldownSource: String, CaseIterable { case game = "Game hourglass (read from screen)", counters = "My Epic / Lyrics counters" }

// MARK: - Speed

/// How patient the bot is with the game. Every tap waits for the game to react, then for the screen to hold still.
enum Speed: String, CaseIterable, Identifiable {
    case rapid = "Rapid", fast = "Fast", balanced = "Balanced", patient = "Patient"
    var id: String { rawValue }
    var afterTap: Double { switch self { case .rapid: return 0.06; case .fast: return 0.15; case .balanced: return 0.35; case .patient: return 0.7 } }
    var reactWait: Double { switch self { case .rapid: return 0.5; case .fast: return 0.8; case .balanced: return 1.5; case .patient: return 2.5 } }
    var still: Double { switch self { case .rapid: return 0.08; case .fast: return 0.15; case .balanced: return 0.4; case .patient: return 0.8 } }
    /// Pause after a tap before the next read.
    var settleMs: Int { switch self { case .rapid: return 35; case .fast: return 60; case .balanced: return 90; case .patient: return 150 } }
}

// MARK: - Keyboard shortcuts

/// What a keyboard shortcut can do. They work from any app, like Esc always has.
enum HotkeyAction: String, CaseIterable, Identifiable, Codable {
    case pause, stop, startQuests, startDrops, checkInbox, postOffers
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pause: return "Pause or resume"
        case .stop: return "Stop"
        case .startQuests: return "Start quests"
        case .startDrops: return "Start drops"
        case .checkInbox: return "Check the inbox now"
        case .postOffers: return "Post offers now"
        }
    }
    var detail: String {
        switch self {
        case .pause: return "Holds the run where it is. Nothing is reset."
        case .stop: return "Ends the run."
        case .startQuests, .startDrops: return "Only while stopped."
        case .checkInbox, .postOffers: return "While questing. Runs after the current quest."
        }
    }
    static let defaults: [HotkeyAction: Shortcut] = [
        .pause: Shortcut(keyCode: 25, mods: NSEvent.ModifierFlags.command.rawValue, key: "9"),
        .stop: Shortcut(keyCode: 53, mods: 0, key: "Esc"),
    ]
}

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var mods: UInt          // NSEvent modifier flags: command, option, control and shift only
    var key: String         // how the key is shown, e.g. "9" or "Esc"

    init(keyCode: UInt32, mods: UInt, key: String) { self.keyCode = keyCode; self.mods = mods; self.key = key }
    init(event: NSEvent) {
        keyCode = UInt32(event.keyCode)
        mods = event.modifierFlags.intersection([.command, .option, .control, .shift]).rawValue
        key = Shortcut.names[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "?").uppercased()
    }
    static let names: [UInt16: String] = [53: "Esc", 49: "Space", 36: "Return", 48: "Tab", 51: "Delete",
        123: "←", 124: "→", 125: "↓", 126: "↑", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: mods) }
    var label: String {
        (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + key
    }
    var carbonMods: UInt32 {
        (flags.contains(.command) ? UInt32(cmdKey) : 0) | (flags.contains(.option) ? UInt32(optionKey) : 0)
            | (flags.contains(.control) ? UInt32(controlKey) : 0) | (flags.contains(.shift) ? UInt32(shiftKey) : 0)
    }
    /// A plain letter or number on its own would block typing everywhere, so it needs ⌘, ⌥ or ⌃.
    var needsModifier: Bool {
        !flags.contains(.command) && !flags.contains(.option) && !flags.contains(.control)
            && keyCode != 53 && !(Shortcut.names[UInt16(keyCode)]?.hasPrefix("F") ?? false)
    }
}

/// System-wide shortcuts (Carbon hot keys: they work while another app is in front, and the key press
/// goes to Soundmap Stat Tools instead of that app).
final class Hotkeys {
    static let shared = Hotkeys()
    var onFire: ((HotkeyAction) -> Void)?
    private(set) var failed: Set<HotkeyAction> = []
    private var refs: [EventHotKeyRef] = []
    private var installed = false

    func register(_ map: [HotkeyAction: Shortcut], when active: (HotkeyAction) -> Bool) {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let all = HotkeyAction.allCases
                if Int(id.id) < all.count { let a = all[Int(id.id)]; DispatchQueue.main.async { Hotkeys.shared.onFire?(a) } }
                return noErr
            }, 1, &spec, nil, nil)
        }
        unregisterAll()
        for (i, a) in HotkeyAction.allCases.enumerated() {
            guard let sc = map[a], active(a) else { continue }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(sc.keyCode, sc.carbonMods, EventHotKeyID(signature: OSType(0x534D_5454), id: UInt32(i)),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { failed.insert(a) }
        }
    }

    func unregisterAll() {
        for r in refs { UnregisterEventHotKey(r) }
        refs = []; failed = []
    }
}

@MainActor
final class Engine: ObservableObject {
    static let shared = Engine()
    @Published var runs: [RunSummary] = Runs.load()
    @Published var showcase: [ShowcaseItem] = Showcase.load()
    @Published var eventRewards: [EventReward] = EventRewards.load()
    var knownArtists: Set<String>?
    var lastDetailTitle = ""
    var lastHopelessNote = ""
    var balanceSuspect: Int?
    // Run health (reset on Start)
    var healthMisreads = 0, healthUnknown = 0, healthRefused = 0, healthRecovered = 0
    /// After a refused tap paused the run: when the bot tries to close the screen and carry on by itself.
    var autoRecoverAt: Date?
    var recoveries: [Date] = []
    @Published var autoRecover = Store.bool("autoRecover", true) { didSet { Store.set(autoRecover, "autoRecover") } }
    var eventFound: (event: String, item: String, at: Date)?
    var eventSeenAt = Date.distantPast
    var dropOpenedAt = Date.distantPast
    private var eventPressAt = Date.distantPast
    private var eventUnknownSince: Date?
    private var eventPicture: (file: String, tint: String)?
    @Published var days: [String: DayStat] = DayStats.load()
    @Published var stopAfterQuests = Store.int("stopAfterQuests", 0) { didSet { Store.set(stopAfterQuests, "stopAfterQuests") } }
    @Published var startAtOn = Store.bool("startAtOn", false) { didSet { Store.set(startAtOn, "startAtOn") } }
    /// Which mode a scheduled start uses: "dashboard" (whatever's chosen there), "quests" or "drops".
    @Published var scheduleMode = Store.str("scheduleMode", "dashboard") { didSet { Store.set(scheduleMode, "scheduleMode") } }
    /// During Double XP: "keep" the current mode, or switch to "quests" or "drops" (Drops spends coins) and back after.
    @Published var doubleXPSwitch = Store.str("doubleXPSwitch", "keep") { didSet { Store.set(doubleXPSwitch, "doubleXPSwitch") } }
    var modeBeforeDoubleXP: Mode?
    var doubleWasOn = false
    /// Sell plain Rares from an artist's collection when they have no Common/Uncommon to spare. Off unless you switch it on.
    @Published var sellRaresFromCollection = Store.bool("sellRaresFromCollection", false) {
        didSet {
            Store.set(sellRaresFromCollection, "sellRaresFromCollection")
            // Artists skipped for having nothing to sell get another go.
            if sellRaresFromCollection {
                for (k, n) in ArtistBook.shared.notes where n.noSellableAt != nil { completeArtists.remove(k) }
            }
        }
    }
    @Published var startAtHour = Store.int("startAtHour", 1) { didSet { Store.set(startAtHour, "startAtHour") } }
    @Published var stopAtOn = Store.bool("stopAtOn", false) { didSet { Store.set(stopAtOn, "stopAtOn") } }
    @Published var stopAtHour = Store.int("stopAtHour", 7) { didSet { Store.set(stopAtHour, "stopAtHour") } }
    @Published var menuBarIcon = Store.bool("menuBarIcon", true) { didSet { if oldValue != menuBarIcon { Store.set(menuBarIcon, "menuBarIcon") } } }
    var lastScheduleAction = Store.str("lastScheduleAction", "")
    struct UpdateInfo { let version: String; let url: URL }
    @Published var updateAvailable: UpdateInfo?
    @Published var checkUpdates = Store.bool("checkUpdates", true) { didSet { Store.set(checkUpdates, "checkUpdates") } }
    @Published var updateStatus = ""
    @Published var cats = Categories.load()

    // Settings (saved between launches)
    @Published var targetApp = Store.str("targetApp", "Soundmap") { didSet { Store.set(targetApp, "targetApp") } }
    @Published var openLabel = Store.str("openLabel", "Open for") { didSet { Store.set(openLabel, "openLabel") } }
    @Published var collectLabel = Store.str("collectLabel", "Collect") { didSet { Store.set(collectLabel, "collectLabel") } }
    @Published var maxCost = Store.int("maxCost", 500) { didSet { Store.set(maxCost, "maxCost") } }
    @Published var budget = Store.int("budget", 5_000) { didSet { Store.set(budget, "budget") } }
    @Published var maxDrops = Store.int("maxDrops", 0) { didSet { Store.set(maxDrops, "maxDrops") } }
    /// How a Drops run ends: never, after X pulls, or when the game's hourglass cooldown runs out (X is then filled
    /// in from the hourglass and kept up to date while it counts down).
    @Published var dropStop = DropStop(rawValue: Store.str("dropStop", "")) ?? (Store.int("maxDrops", 0) > 0 ? .pulls : .never) {
        didSet {
            Store.set(dropStop.rawValue, "dropStop")
            if dropStop == .cooldown, let c = gameCooldown, c > 0 { maxDrops = c }
            if dropStop == .pulls, maxDrops == 0 { maxDrops = 50 }
        }
    }
    /// Never spend below this many coins (0 = off).
    @Published var keepCoins = Store.int("keepCoins", 0) { didSet { Store.set(keepCoins, "keepCoins") } }
    /// End a Drops run after this many minutes (0 = off).
    @Published var dropMinutes = Store.int("dropMinutes", 0) { didSet { Store.set(dropMinutes, "dropMinutes") } }
    /// Pulls when this run started (the pull counter covers the whole session), and whether the cooldown just ended.
    var dropsAtStart = 0
    var cooldownEndedThisRun = false
    var cooldownZeroSince: Date?
    var cooldownZeroReads = 0
    var cooldownSeenThisRun = false
    var dropsThisRun: Int { max(0, drops - dropsAtStart) }
    @Published var interval = Store.dbl("interval", 0.3) { didSet { Store.set(interval, "interval") } }
    @Published var autoSell = Store.bool("autoSell", false) { didSet { Store.set(autoSell, "autoSell") } }
    @Published var sellAt = Store.int("sellAt", 50) { didSet { Store.set(sellAt, "sellAt") } }
    @Published var sellDuringCooldown = Store.bool("sellDuringCooldown", false) { didSet { Store.set(sellDuringCooldown, "sellDuringCooldown") } }
    @Published var sellDuplicates = Store.bool("sellDuplicates", false) { didSet { Store.set(sellDuplicates, "sellDuplicates") } }
    @Published var skipRarities = Set(Store.d.stringArray(forKey: "skipRarities") ?? []) { didSet { Store.set(Array(skipRarities), "skipRarities") } }
    @Published var skipGenres = Set(Store.d.stringArray(forKey: "skipGenres") ?? []) { didSet { Store.set(Array(skipGenres), "skipGenres") } }
    @Published var openUnreadable = Store.bool("openUnreadable", false) { didSet { Store.set(openUnreadable, "openUnreadable") } }
    @Published var lossLimitOn = Store.bool("lossLimitOn", false) { didSet { Store.set(lossLimitOn, "lossLimitOn") } }
    @Published var maxLoss = Store.int("maxLoss", 60) { didSet { Store.set(maxLoss, "maxLoss") } }
    @Published var liveFeed = Store.bool("liveFeed", true) { didSet { Store.set(liveFeed, "liveFeed") } }
    /// Normal clicks wait for a pause in your own mouse/keyboard use, then put your pointer back and return you to
    /// the app you were in — so you can keep using the Mac while the bot runs.
    @Published var shareMouse = Store.bool("shareMouse", true) { didSet { Store.set(shareMouse, "shareMouse") } }
    private var borrowed: (point: CGPoint, app: NSRunningApplication?)?
    private var giveBackTask: Task<Void, Never>?
    private var waitingForYouSince: Date?
    @Published var waitingForYou = false
    @Published var backgroundClicks = Store.bool("backgroundClicks", false) { didSet { Store.set(backgroundClicks, "backgroundClicks"); bgFailed = false } }
    @Published var cooldownSource = CooldownSource(rawValue: Store.str("cooldownSource", CooldownSource.game.rawValue)) ?? .game {
        didSet { Store.set(cooldownSource.rawValue, "cooldownSource") }
    }
    @Published var epicCooldown = Store.int("epicCooldown", 400) { didSet { Store.set(epicCooldown, "epicCooldown") } }
    @Published var lyricCooldown = Store.int("lyricCooldown", 200) { didSet { Store.set(lyricCooldown, "lyricCooldown") } }

    // Lifetime tracking (saved between launches)
    @Published var rarityCounts = Store.counts("rarityCounts") { didSet { Store.set(rarityCounts, "rarityCounts") } }
    @Published var genreCounts = Store.counts("genreCounts") { didSet { Store.set(genreCounts, "genreCounts") } }
    @Published var lifePulls = Store.int("lifePulls", 0) { didSet { Store.set(lifePulls, "lifePulls") } }
    @Published var lifeSpent = Store.int("lifeSpent", 0) { didSet { Store.set(lifeSpent, "lifeSpent") } }
    @Published var lifeSold = Store.int("lifeSold", 0) { didSet { Store.set(lifeSold, "lifeSold") } }
    @Published var lifeSoldCoins = Store.int("lifeSoldCoins", 0) { didSet { Store.set(lifeSoldCoins, "lifeSoldCoins") } }
    @Published var lifeSkipped = Store.int("lifeSkipped", 0) { didSet { Store.set(lifeSkipped, "lifeSkipped") } }
    @Published var bestSale = Store.int("bestSale", 0) { didSet { Store.set(bestSale, "bestSale") } }
    @Published var bestSaleName = Store.str("bestSaleName", "") { didSet { Store.set(bestSaleName, "bestSaleName") } }
    @Published var lifeSince = Store.dbl("lifeSince", 0) { didSet { Store.set(lifeSince, "lifeSince") } }
    /// Songs pulled since the last Epic / Lyrics (-1 = none seen yet).
    @Published var sinceEpic = Store.int("sinceEpic", -1) { didSet { Store.set(sinceEpic, "sinceEpic") } }
    @Published var sinceLyric = Store.int("sinceLyric", -1) { didSet { Store.set(sinceLyric, "sinceLyric") } }
    @Published var history: [Pull] = History.load()
    private var knownSongs = Set<String>()

    // Live screen info
    @Published var balance: Int?
    @Published var diamonds: Int?
    @Published var gameCooldown: Int?

    // Session
    @Published var running = false { didSet { if !running && oldValue { runEndedAt = Date() } else if running { runEndedAt = nil } } }
    var runEndedAt: Date?
    @Published var phase: Phase = .searching
    @Published var startBalance: Int?
    @Published var drops = 0
    @Published var spent = 0
    @Published var soldCount = 0
    @Published var soldCoins = 0
    @Published var skipped = 0
    @Published var dupes = 0
    @Published var cycleTimes: [Double] = []
    @Published var log: [String] = []
    @Published var screenOK = CGPreflightScreenCaptureAccess()
    @Published var axOK = AXIsProcessTrusted()

    private var task: Task<Void, Never>?
    @Published var paused = false
    @Published var clickSpeed = ClickSpeed(rawValue: Store.str("clickSpeed", ClickSpeed.quick.rawValue)) ?? .quick { didSet { Store.set(clickSpeed.rawValue, "clickSpeed") } }
    /// Adds several checked songs to a quest in one quick burst instead of one tap per screen read.
    @Published var autoAddSongs = Store.bool("autoAddSongs", true) { didSet { Store.set(autoAddSongs, "autoAddSongs") } }
    @Published var speed = Speed(rawValue: Store.str("speed", Speed.balanced.rawValue)) ?? .balanced { didSet { Store.set(speed.rawValue, "speed") } }
    private var pausedAt: Date?
    private var forceInbox = false, forceMarket = false
    @Published var shortcuts: [HotkeyAction: Shortcut] = Engine.loadShortcuts()
    private var balanceBeforeOpen: Int?
    private var pendingPrice: Int?
    private var openCharged = false               // the balance dropped after tapping Open: never tap it again for this drop
    private var holdOpenUntil = Date.distantPast  // don't open another drop before this (a paid card may still be coming)
    private var pendingSale = 0
    private var cycleStart: Date?
    private var skipSignature: String?
    private var lastDetailRead = Date.distantPast
    private var bgFailed = false
    private let feed = FrameFeed()
    private var cachedWindow: SCWindow?
    private var cachedAt = Date.distantPast
    var lastFrame: (CGImage, [TextHit])?
    var lastWidgetPush = Date.distantPast
    var lastSnapshot: [String: Date] = [:]
    var cardWaitUntil: Date?
    var cardFirstSeen: Date?
    var cardLoadedAt: Date?
    /// When the free "Open drop" was tapped: the reward card follows after an animation.
    var rewardDropAt = Date.distantPast
    /// 1 s pause before tapping "Open drop" / the quest's Open button, so the screen is complete first.
    var dropSeenAt: Date?
    var openSeenAt: Date?
    /// After "Open drop": how long the quest page/list has been showing with no card, and the most detailed
    /// in-between frame (used as the reward picture if the game never shows a Collect card).
    var dropPageSince: Date?
    var dropBest: (img: CGImage, hits: [TextHit], art: Double)?
    var dropShotsTaken = 0
    var lastFinishedKey = ""
    var recoverStep = 0
    var lastRecover = Date.distantPast

    // Quests
    @Published var mode = Mode(rawValue: Store.str("mode", "Drops")) ?? .drops { didSet { Store.set(mode.rawValue, "mode") } }
    @Published var questRetryMin = Store.int("questRetryMin", 3) { didSet { Store.set(questRetryMin, "questRetryMin") } }
    @Published var lifeQuests = Store.int("lifeQuests", 0) { didSet { Store.set(lifeQuests, "lifeQuests") } }
    @Published var lifeMerged = Store.int("lifeMerged", 0) { didSet { Store.set(lifeMerged, "lifeMerged") } }
    @Published var questsDone = 0
    @Published var songsMerged = 0
    @Published var questsSkipped = 0
    var questStatus = "Idle" { willSet { if newValue != questStatus { objectWillChange.send() } } }
    var questTitle = "" { willSet { if newValue != questTitle { objectWillChange.send() } } }
    var questAdded = 0 { willSet { if newValue != questAdded { objectWillChange.send() } } }
    var questNeeded = 0 { willSet { if newValue != questNeeded { objectWillChange.send() } } }
    @Published var traderPlus = Store.bool("traderPlus", false) { didSet { Store.set(traderPlus, "traderPlus") } }
    /// Trader+: finish merge quests you already have the songs for before re-rolling, so each artist moves on to
    /// its next quest (and soon reaches a "Trade with" quest) instead of re-rolling away work you could finish.
    @Published var traderFinishFirst = Store.bool("traderFinishFirst", true) { didSet { Store.set(traderFinishFirst, "traderFinishFirst") } }
    @Published var tradeMaxPeople = Store.int("tradeMaxPeople", 10) { didSet { Store.set(tradeMaxPeople, "tradeMaxPeople") } }
    @Published var maxRerolls = Store.int("maxRerolls", 100) { didSet { Store.set(maxRerolls, "maxRerolls") } }
    /// Trader+: also re-roll "Trade with N people whose username starts with …" (only open-to-anyone trades are kept).
    @Published var tradeAnyName = Store.bool("tradeAnyName", true) { didSet { Store.set(tradeAnyName, "tradeAnyName") } }
    @Published var inboxOn = Store.bool("inboxOn", false) { didSet { Store.set(inboxOn, "inboxOn") } }
    @Published var inboxEvery = Store.int("inboxEvery", 5) { didSet {
        Store.set(inboxEvery, "inboxEvery")
        nextInbox = max(Date(), Date(timeIntervalSince1970: Store.dbl("lastInboxAt", 0)).addingTimeInterval(Double(inboxEvery) * 60))
    } }
    @Published var declineUnfair = Store.bool("declineUnfair", true) { didSet { Store.set(declineUnfair, "declineUnfair") } }
    @Published var listOn = Store.bool("listOn", false) { didSet { Store.set(listOn, "listOn") } }
    @Published var listEvery = Store.int("listEvery", 5) { didSet {
        Store.set(listEvery, "listEvery")
        nextList = max(Date(), Date(timeIntervalSince1970: Store.dbl("lastListAt", 0)).addingTimeInterval(Double(listEvery) * 60))
    } }
    @Published var keepOpen = Store.int("keepOpen", 15) { didSet { Store.set(keepOpen, "keepOpen") } }
    @Published var listRarities = Set(Store.d.stringArray(forKey: "listRarities") ?? ["Common", "Uncommon"]) { didSet { Store.set(Array(listRarities), "listRarities") } }
    @Published var offersPerVisit = Store.int("offersPerVisit", 3) { didSet { Store.set(offersPerVisit, "offersPerVisit") } }
    @Published var lifeTrades = Store.int("lifeTrades", 0) { didSet { Store.set(lifeTrades, "lifeTrades") } }
    @Published var lifeOffers = Store.int("lifeOffers", 0) { didSet { Store.set(lifeOffers, "lifeOffers") } }
    @Published var lifeRerolls = Store.int("lifeRerolls", 0) { didSet { Store.set(lifeRerolls, "lifeRerolls") } }
    @Published var luckyGems = Store.int("luckyGems", 0) { didSet { Store.set(luckyGems, "luckyGems") } }
    /// Also send alerts to your phone through ntfy (off until you switch it on and pick a topic).
    @Published var phoneOn = Store.bool("phoneOn", false) { didSet { Store.set(phoneOn, "phoneOn") } }
    @Published var phoneTopic = Store.str("phoneTopic", "") { didSet { Store.set(phoneTopic, "phoneTopic") } }
    @Published var notifyOn = Store.bool("notifyOn", true) { didSet { Store.set(notifyOn, "notifyOn"); if notifyOn { Notify.requestPermission { self.notifyAllowed = $0 } } } }
    @Published var notifyKinds = Set(Store.d.stringArray(forKey: "notifyKinds") ?? NotifyKind.allCases.filter(\.defaultOn).map(\.rawValue)) {
        didSet { Store.set(Array(notifyKinds), "notifyKinds") }
    }
    @Published var notifyEveryQuests = Store.int("notifyEveryQuests", 10) { didSet { Store.set(notifyEveryQuests, "notifyEveryQuests") } }
    @Published var notifyAllowed = true
    /// Sell a quest's reward song when that artist is 1–2 songs from their next tier.
    @Published var sellFromCollection = Store.bool("sellFromCollection", false) { didSet { Store.set(sellFromCollection, "sellFromCollection") } }
    /// Full-catalog artists: sell their quest rewards with "Sell for" on the reward card (Common, Uncommon and Rare
    /// only, never a shiny or a kept rarity), so their catalog never fills up again and no trip to the artist page is needed.
    @Published var sellFullCatalogRewards = Store.bool("sellFullCatalogRewards", Store.bool("sellFromCollection", false)) {
        didSet { Store.set(sellFullCatalogRewards, "sellFullCatalogRewards") }
    }
    /// Artists that showed "No track found" (every song collected).
    @Published var fullCatalog = Set(Store.d.stringArray(forKey: "fullCatalogArtists") ?? []) {
        didSet { Store.set(Array(fullCatalog).sorted(), "fullCatalogArtists") }
    }
    var rewardSellAt = Date.distantPast
    /// The reward card the bot pressed "Sell for" on, waiting for the game's "Are you sure to quicksell…?" — counted once confirmed.
    var pendingRewardSale: (title: String?, artist: String?, rarity: String?, coins: Int)?
    /// Selling is final, so a reward card's chip is checked on several frames first (the shiny glow pulses).
    var sellLooks: (key: String, count: Int, at: Date) = ("", 0, .distantPast)
    /// Artists whose whole catalog is collected (game says "No track found") — their quests are skipped.
    @Published var completeArtists = Set(Store.d.stringArray(forKey: "completeArtists") ?? []) { didSet { Store.set(Array(completeArtists), "completeArtists") } }
    @Published var traders = Set(Store.d.stringArray(forKey: "traders") ?? []) { didSet { Store.set(Array(traders), "traders") } }
    @Published var tradesDone = 0
    @Published var offersPosted = 0
    @Published var rerollsDone = 0
    var goal: Goal = .quests
    var nextInbox = Date.distantPast
    var nextList = Date.distantPast
    var tradeTried: [String: Date] = [:]
    var tradeDone = Set<String>()
    var tradeRecorded = Set<String>()
    var rerolls = 0
    /// When the open quest first showed "no songs to merge" (Trader+ waits a moment for the Re-roll button before leaving).
    var noSongsSeenAt: Date?
    var offerStage = 0          // 0 none, 1 adding a song, 2 submitted
    var offerTaps = 0
    var offerScrolls = 0
    var offerSubmittedAt: Date?
    var offerSongName = ""
    var offerOpenedAt = Date.distantPast
    var lastFinishFirstNote = ""
    var offerTapAt = Date.distantPast
    var offerFixes = 0
    var listLeaving = 0
    var claimTried: [String: Date] = [:]
    var lastStableKey = ""
    var leftDetailAt = Date.distantPast
    var lastSellAt = Date.distantPast
    var unstableSince: Date?
    var offersThisVisit = 0
    var inboxStep = 0
    var inboxButtonScrolls = 0
    var inboxEnteredAt = Date.distantPast     // when the inbox was opened this visit
    var inboxSeenSig = ""                     // what the inbox showed last look, and since when (taps wait until it holds still)
    var inboxSeenButtons: [CGPoint?] = []
    var inboxSeenSince = Date.distantPast
    var lastConnectTry = Date.distantPast
    var lastReopenTry = Date.distantPast
    var lastClaimScan = Date.distantPast
    var scanningClaims = false
    var scanStale = 0
    var claimVisit = false
    var rowTapAt: Date?
    var lastRerollAt = Date.distantPast
    var lastRerollTitle = ""
    var rerollsStreak = 0
    var letsGoTaps = 0
    /// Shinies seen (by song title), kept between runs so a shiny is protected even where its glow can't be read.
    @Published var shinySongs: Set<String> = Set(Store.d.stringArray(forKey: "shinySongs") ?? []) {
        didSet { if shinySongs != oldValue { Store.set(Array(shinySongs).sorted(), "shinySongs") } }
    }
    /// How each remembered shiny looked when it was spotted ("Nightcore 2 — Ken Carson"), for showing in lists.
    var shinyNames: [String: String] = (Store.d.dictionary(forKey: "shinyNames") as? [String: String]) ?? [:] {
        didSet { Store.set(shinyNames, "shinyNames") }
    }
    /// A remembered shiny for display: its spotted name, or its key tidied up ("nightcore2|kencarson" → "Nightcore2 — Kencarson").
    func shinyDisplayName(_ key: String) -> String {
        if let n = shinyNames[key] { return n }
        return key.split(separator: "|").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " — ")
    }
    @Published var shiniesProtected = 0
    var protectedOffers = Set<String>()
    var lastQuickKey = ""
    var keyChangedAt = Date.distantPast
    // Learning from taps that do nothing (see press / reviewLastPress).
    var pendingPress: (label: String, key: String, at: Date, nudge: Int)?
    var pressMisses: [String: (count: Int, at: Date)] = [:]
    @Published var tapFixes: [String: Int] = (Store.d.dictionary(forKey: "tapFixes") as? [String: Int]) ?? [:] {
        didSet { Store.set(tapFixes, "tapFixes") }
    }
    @Published var tapsLearnedThisRun = 0
    var shiniesThisRun = 0
    /// Small vertical nudges (share of the window height) tried when a button doesn't respond. Negative = lower.
    static let tapNudges: [CGFloat] = [0, -0.008, 0.008, -0.015, 0.015]
    var lastTapAt = Date.distantPast
    var tapKey = ""
    var lastNoTrackAt = Date.distantPast
    var lastCardKey = ""
    var lastCardAt = Date.distantPast
    var lastCardRetries = 0
    var lastCardSold = false
    @Published var runStartedAt: Date?
    var inventoryChangedAt = Date.distantPast      // a song arrived: undoable quests may be doable now
    var skipKind: [String: String] = [:]           // quest key → "nosongs"
    var skipLogged: [String: Date] = [:]
    /// Quests passed over without opening during this pass through the list, by kind — logged as one line.
    var passSkips: [String: Set<String>] = [:]
    var passOddExamples: [String] = []
    var passSummaryAt = Date()

    /// One line for everything skipped without opening since the last summary.
    func logPassSummary(_ now: Date) {
        let total = passSkips.values.reduce(0) { $0 + $1.count }
        guard total > 0 else { return }
        var parts: [String] = []
        if let n = passSkips["acquire"]?.count { parts.append("\(n) Acquire (finish when you pull shiny/Epic/Radiant songs)") }
        if let n = passSkips["trade"]?.count { parts.append("\(n) Trade (your trades count toward them)") }
        if let n = passSkips["special"]?.count { parts.append("\(n) special Radiant/Weekly Shiny") }
        if let n = passSkips["other"]?.count {
            parts.append("\(n) unreadable or unknown" + (passOddExamples.isEmpty ? "" : " (e.g. \(passOddExamples.joined(separator: "; ")))"))
        }
        note("Passed over \(total) quests without opening them: " + parts.joined(separator: ", "))
        passSkips = [:]; passOddExamples = []; passSummaryAt = now
    }
    @Published var events: [BotEvent] = []
    @Published var rewardShots: [RewardShot] = []
    @Published var eventBanner: String?
    @Published var readyQuestsSeen = 0
    var wheelNotified = Date.distantPast
    var sellJob: SellJob?
    var lastNotified: [String: Date] = [:]
    var pickedRows = Set<Int>()
    var lastQuestArtist: String?
    var lastQuestMore: Int?
    var lastQuestFinishedAt = Date.distantPast
    var rerollBlocked = false
    var rerollPopupStrikes = 0
    var rerollPopupTaps = 0
    var tradeQuestsOpen = 0
    var keptTrades = Set<String>()
    var lastPopupRerollAt = Date.distantPast
    var sawUnlimitedPopup = false
    var unlimitedPopupSince: Date?
    var lastScrollAt = Date.distantPast
    var acquireNoOpen = 0
    var rowTapRetries = 0
    var claimWaitStart: Date?
    var claimScrolled = false
    var falseReady: [String: Date] = [:]     // quests whose ✓ turned out to be a misread (ignored for 30 min)
    var inboxRefreshAt = Date.distantPast
    var claimingTrade = false
    let scrollSign = -1          // fixed: negative wheel = reveal content further down
    var qphase: QPhase = .navigate {
        didSet {
            switch qphase {
            case .navigate, .roundWait: questStep = currentQuest == nil ? 0 : 1
            case .filling: questStep = 2
            case .confirming: questStep = 3
            case .afterMerge: questStep = 4
            }
        }
    }
    /// 0 idle · 1 opening · 2 adding songs · 3 unlocking · 4 merging / reward
    var questStep = 0 { willSet { if newValue != questStep { objectWillChange.send() } } }
    var currentQuest: QuestRow?
    var questNeeds: Int?
    var triedAt: [String: Date] = [:]
    var shinyVotes: [String: Int] = [:]
    var rememberedQuests = 0 { willSet { if newValue != rememberedQuests { objectWillChange.send() } } }
    var refusedPopupAt = Date.distantPast
    var refusedCloseTries = 0
    var pickupTitle: String?
    var pickupSince = Date.distantPast
    var listStale = 0
    var lastListSignature = ""
    var listWaitUntil = Date.distantPast
    var passSeen = Set<String>()          // quests seen on the list in this pass
    var passStartedAt = Date()            // with "Constant" re-checks, a quest is tried once per pass
    var unknownSince: Date?
    var scrollCheck: (hits: [TextHit], down: Bool)?

    init() {
        if lifeSince == 0 { lifeSince = Date().timeIntervalSince1970 }
        if let old = rarityCounts.removeValue(forKey: "Lyric") { rarityCounts["Lyrics", default: 0] += old }
        if !Store.bool("migratedV4", false) {         // faster scans are now cheap: lower the old 1.5 s default
            if interval >= 1.5 { interval = 0.3 }
            Store.set(true, "migratedV4")
        }
        knownSongs = Set(history.compactMap { songKey($0.title, $0.artist) }); knownArtists = nil
    }

    func color(rarity r: String) -> Color { Color(hex: cats.rarities.first { $0.name == r }?.color) }
    func color(genre g: String) -> Color { Color(hex: cats.genres.first { $0.name == g }?.color) }
    func isKept(_ r: String) -> Bool { cats.rarities.first { $0.name == r }?.keep ?? false }

    func setKept(_ r: String, _ on: Bool) {
        guard let i = cats.rarities.firstIndex(where: { $0.name == r }) else { return }
        cats.rarities[i].keep = on
        saveCategories()
    }

    func saveCategories() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(cats).write(to: Categories.fileURL)
    }

    func editCategories() { NSWorkspace.shared.open(Categories.fileURL) }
    func reloadCategories() { cats = Categories.load(); note("Reloaded rarities & genres (\(cats.rarities.count) / \(cats.genres.count)).") }

    /// Average cost and sell value per rarity, from pull history.
    var economics: [Economics] {
        let names = cats.rarities.map(\.name) + ["Unknown"]
        return names.compactMap { r in
            let ps = history.filter { $0.rarity == r }
            guard !ps.isEmpty else { return nil }
            let costs = ps.map(\.cost).filter { $0 > 0 }
            let sells = ps.compactMap(\.sell)
            return Economics(rarity: r, pulls: ps.count,
                             avgCost: costs.isEmpty ? nil : costs.reduce(0, +) / costs.count,
                             avgSell: sells.isEmpty ? nil : sells.reduce(0, +) / sells.count)
        }
    }

    /// Average sell value of a rarity, once there are at least 5 samples.
    func expectedSell(_ r: String) -> Int? {
        let sells = history.filter { $0.rarity == r }.compactMap(\.sell)
        return sells.count >= 5 ? sells.reduce(0, +) / sells.count : nil
    }

    var avgCycle: Double? { cycleTimes.isEmpty ? nil : cycleTimes.reduce(0, +) / Double(cycleTimes.count) }

    /// Why a Drops run should end now (checked only between drops, never with a card on its way).
    func dropStopReason(_ now: Date) -> String? {
        switch dropStop {
        case .never: break
        case .pulls:
            if maxDrops > 0, dropsThisRun >= maxDrops { return "Done: pulled \(dropsThisRun) drops." }
        case .cooldown:
            if cooldownEndedThisRun { return "The cooldown ended: pulled \(dropsThisRun) drops." }
            if maxDrops > 0, cooldownSeenThisRun, dropsThisRun >= maxDrops { return "Pulled \(dropsThisRun) drops, the cooldown's count." }
        }
        if dropMinutes > 0, let st = runStartedAt, now.timeIntervalSince(st) >= Double(dropMinutes) * 60 {
            return "Time limit reached (\(dropMinutes) min): pulled \(dropsThisRun) drops."
        }
        return nil
    }

    /// True while a pull cooldown is running.
    var onCooldown: Bool {
        switch cooldownSource {
        case .game: return (gameCooldown ?? 0) > 0
        case .counters:
            return (sinceEpic >= 0 && sinceEpic < epicCooldown) || (sinceLyric >= 0 && sinceLyric < lyricCooldown)
        }
    }

    /// This run's pace, from Start to now.
    var questsPerHour: Int? {
        guard let started = runStartedAt, questsDone > 0 else { return nil }
        let hours = max((runEndedAt ?? Date()).timeIntervalSince(started) / 3600, 1.0 / 60)
        return Int((Double(questsDone) / hours).rounded())
    }

    /// Timers the Dashboard counts down to. Quest re-check only shows while every quest is waiting.
    /// Promo pictures (hidden switch): `defaults write local.soundmaptools promoCapture -bool YES`.
    /// While running, every ~3 s it saves what the game shows plus this app's window at the same moment,
    /// to ~/Library/Application Support/Soundmap Stat Tools/promo/, with a note of what the bot was doing.
    var promoLastAt = Date.distantPast
    func promoTick() async {
        guard running, Store.bool("promoCapture", false), Date().timeIntervalSince(promoLastAt) > 3,
              let (game, _) = lastFrame else { return }
        promoLastAt = Date()
        let dir = Categories.dataFolder.appendingPathComponent("promo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "HHmmss"
        let stamp = f.string(from: Date())
        Debug.writePNG(game, to: dir.appendingPathComponent("\(stamp)-game.png"))
        if let me = try? await Debug.captureOwnWindow() { Debug.writePNG(me, to: dir.appendingPathComponent("\(stamp)-app.png")) }
        try? "\(phaseText)\n\(questTitle)".write(to: dir.appendingPathComponent("\(stamp).txt"), atomically: true, encoding: .utf8)
    }

    func scheduledActions() -> [(name: String, at: Date)] {
        var out: [(name: String, at: Date)] = []
        if mode == .quests {
            if case .roundWait(let until) = qphase { out.append(("Quest re-check", until)) }
            if inboxOn { out.append(("Inbox", nextInbox)) }
            if listOn { out.append(("Offers", nextList)) }
        }
        return out
    }

    var phaseText: String {
        guard running else { return "Stopped" }
        if paused { return "Paused\(shortcuts[.pause].map { " — \($0.label) to resume" } ?? "")" }
        if waitingForYou { return "Waiting for you to pause the mouse…" }
        if mode == .quests { return questStatus }
        switch phase {
        case .searching: return sellDuringCooldown && onCooldown ? "Looking for a drop · cooldown: selling all" : "Looking for a drop…"
        case .opening: return "Opening drop…"
        case .collecting: return "Collecting…"
        case .selling: return "Selling…"
        }
    }

    func note(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        events.append(BotEvent(date: Date(), kind: EventKind.of(s), text: s))
        if events.count > 400 { events.removeFirst(events.count - 400) }
        log.insert("\(f.string(from: Date()))  \(s)", at: 0)
        if log.count > 300 { log.removeLast() }
        let d = DateFormatter(); d.dateFormat = "yyyy-MM-dd HH:mm:ss"
        Debug.log("\(d.string(from: Date()))  [\(mode.rawValue)] \(s)")
        if running && s.hasPrefix("Recovering") { healthRecovered += 1 }
    }

    /// Send a Mac notification if that kind is switched on (at most once every 2 min per kind, except rare pulls).
    func notify(_ kind: NotifyKind, _ title: String, _ body: String) {
        let phone = phoneOn && !phoneTopic.isEmpty
        guard notifyOn || phone, notifyKinds.contains(kind.rawValue) else { return }
        if kind != .rare && kind != .milestone, let t = lastNotified[kind.rawValue], Date().timeIntervalSince(t) < 120 { return }
        lastNotified[kind.rawValue] = Date()
        if notifyOn { Notify.send(title, body) }
        if phone { PhoneAlert.send(phoneTopic, title, body) }
    }

    func checkNotifyPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { st in
            let ok = st.authorizationStatus == .authorized || st.authorizationStatus == .provisional
            DispatchQueue.main.async { self.notifyAllowed = ok }
        }
    }

    func deleteReward(_ shot: RewardShot) {
        try? FileManager.default.removeItem(at: shot.url)
        rewardShots.removeAll { $0.id == shot.id }
    }
    func deleteAllRewards() {
        for r in rewardShots { try? FileManager.default.removeItem(at: r.url) }
        rewardShots = []
    }
    /// Pictures deleted outside the app (e.g. in Finder) disappear from the list.
    func pruneRewards() {
        let kept = rewardShots.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        if kept.count != rewardShots.count { rewardShots = kept }
    }

    // MARK: shiny memory (kept while the app is open)

    /// Remembers a song as shiny so it's never traded, merged, posted or sold — even when the glow
    /// can't be seen later (e.g. on a screen without the halo).
    /// Remembered as "title|artist" whenever the artist is known: songs called "Outro" or "Amazing" by other
    /// artists are not shinies. (Older entries are title-only; those only count where no artist can be read.)
    func rememberShiny(_ title: String?, artist: String? = nil, where place: String) {
        guard let t = title, squash(t).count >= 2, t != "?" else { return }
        let a = artist.map(squash) ?? ""
        let k = a.count >= 2 && artist != "?" ? squash(t) + "|" + a : squash(t)
        if shinySongs.insert(k).inserted {
            shinyNames[k] = a.count >= 2 && artist != "?" ? "\(t) — \(artist!)" : t
            shiniesThisRun += 1
            note("✨ Shiny spotted: \(t)\(a.count >= 2 ? " — \(artist!)" : "") (\(place)) — it will never be traded, merged, posted or sold")
            snapshot("shiny-spotted")
        }
    }
    /// Songs whose chip looked "maybe shiny" on some frame this run: never sold this run, even if a later frame looks plain
    /// (the shiny glow pulses, so one frame can catch it dim).
    var maybeShiny = Set<String>()
    func noteMaybeShiny(_ title: String?, artist: String?) {
        guard let t = title, squash(t).count >= 2 else { return }
        maybeShiny.insert(squash(t) + "|" + squash(artist ?? ""))
    }
    func isMaybeShiny(_ title: String?, artist: String?) -> Bool {
        guard let t = title else { return false }
        return maybeShiny.contains(squash(t) + "|" + squash(artist ?? ""))
    }
    func isShinyKnown(_ title: String?, artist: String? = nil) -> Bool {
        guard let t = title else { return false }
        if isMaybeShiny(t, artist: artist) { return true }
        let tk = squash(t)
        if let artist, artist != "?", squash(artist).count >= 2 {
            // Older title-only entries still count for distinctive titles ("margiela", "nightcore2"); short common
            // titles ("outro", "amazing") only count with the artist, so other artists' songs aren't blocked.
            return shinySongs.contains(tk + "|" + squash(artist)) || (tk.count >= 8 && shinySongs.contains(tk))
        }
        return shinySongs.contains(tk) || shinySongs.contains { $0.hasPrefix(tk + "|") }
    }

    /// A row in the collection's sell mode that may be sold: Common/Uncommon, not never-sell, clearly not shiny.
    func sellable(_ chip: TextHit, _ rarity: String, hits: [TextHit], img: CGImage, order: [String], artist: String? = nil) -> Bool {
        guard order.contains(rarity), !isKept(rarity) else { return false }
        let title = hits.first { t in t.box.maxX < chip.box.minX && abs(t.box.midY - chip.box.midY) < 0.03 && t.box.minX > 0.15 }?.text
        let sc = shinyCheck(chip, in: img)
        if sc == .shiny { rememberShiny(title, artist: artist, where: "your collection") }
        if sc == .unsure { noteMaybeShiny(title, artist: artist) }
        return sc == .normal && !isShinyKnown(title, artist: artist)
    }

    /// A song row the bot may use (merge, offer, sell): readable rarity, not never-sell, clearly not shiny.
    /// The game already lists only songs that fit the quest; of those, spend Commons before rarer songs.
    func cheapestFirst(_ rows: [SongRow]) -> SongRow? {
        let rank = ["common": 0, "uncommon": 1, "rare": 2]
        return rows.min { a, b in
            let ra = rank[a.rarity.lowercased()] ?? 3, rb = rank[b.rarity.lowercased()] ?? 3
            return ra != rb ? ra < rb : a.tapY > b.tapY        // same rarity: the higher row on screen
        }
    }

    func usable(_ r: SongRow) -> Bool {
        if r.shiny == .shiny {
            // Never tapped while it glows; remembered for the whole run once a second frame agrees.
            let k = squash(r.title)
            shinyVotes[k, default: 0] += 1
            if shinyVotes[k]! >= 2 { rememberShiny(r.title, artist: r.artist, where: "song list") }
        }
        if r.shiny != .normal || isShinyKnown(r.title, artist: r.artist) { return false }
        return !isKept(r.rarity)
    }

    /// Saves a kept card (Epic, Lyrics, anything on the keep list, or a confirmed shiny) to the Stats showcase.
    func addToShowcase(_ img: CGImage, _ s: Screen, source: String) {
        let r = s.rarity ?? "Unknown"
        let shiny = s.title.map { isShinyKnown($0, artist: s.artist) && !isMaybeShiny($0, artist: s.artist) } ?? false
        guard isKept(r) || shiny else { return }
        let title = s.title ?? "Unknown song", artist = s.artist ?? ""
        if let last = showcase.first(where: { squash($0.title) == squash(title) && squash($0.artist) == squash(artist) }),
           Date().timeIntervalSince(last.date) < 120 { return }            // the same card seen twice
        let tall = ShowcaseItem.isTallRarity(r)
        guard let pic = Showcase.savePicture(img, tall: tall) else { return }
        showcase.insert(ShowcaseItem(id: pic.art, file: pic.art, title: title, artist: artist, rarity: r, genre: s.genre ?? "",
                                     date: Date(), source: source, shiny: shiny, tint: pic.tint, cardFile: pic.card, tall: tall), at: 0)
        if showcase.count > 400 {
            for old in showcase.suffix(from: 400) { try? FileManager.default.removeItem(at: old.url); try? FileManager.default.removeItem(at: old.cardURL) }
            showcase = Array(showcase.prefix(400))
        }
        Showcase.write(showcase)
    }
    func removeFromShowcase(_ item: ShowcaseItem) {
        try? FileManager.default.removeItem(at: item.url)
        if item.cardURL != item.url { try? FileManager.default.removeItem(at: item.cardURL) }
        showcase.removeAll { $0.id == item.id }
        Showcase.write(showcase)
    }

    /// Keep a temporary picture of each quest reward (cleared when the app starts).
    func saveRewardShot(_ img: CGImage, _ s: Screen, quest: String?, sold: Bool) {
        let dir = RewardShot.folder
        let H = img.height, W = img.width
        // The song card sits in the middle of the screen.
        let crop = img.cropping(to: CGRect(x: 0, y: Int(Double(H) * 0.12), width: W, height: Int(Double(H) * 0.70))) ?? img
        let f = DateFormatter(); f.dateFormat = "HHmmss"
        let url = dir.appendingPathComponent("\(f.string(from: Date()))-\(UUID().uuidString.prefix(6)).png")
        if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, crop, nil); CGImageDestinationFinalize(dest)
        }
        rewardShots.insert(RewardShot(url: url, title: s.title ?? "Unknown song", artist: s.artist ?? quest ?? "",
                                      rarity: s.rarity ?? "Unknown", date: Date(), sold: sold), at: 0)
        if !sold { addToShowcase(img, s, source: quest != nil ? "Quest reward" : "Received") }
        if rewardShots.count > 60 {
            for old in rewardShots.suffix(from: 60) { try? FileManager.default.removeItem(at: old.url) }
            rewardShots = Array(rewardShots.prefix(60))
        }
    }

    /// Write stats for the desktop widget and ask it to refresh.
    func publishWidget(force: Bool = false) {
        if force { recordDay() }
        if !force, Date().timeIntervalSince(lastWidgetPush) < 5 { return }
        lastWidgetPush = Date()
        struct WidgetStats: Codable {
            var lifeQuests: Int, sessionQuests: Int, lifeMerged: Int, lifeTrades: Int, lifeOffers: Int
            var running: Bool, status: String, updated: Date
        }
        let st = WidgetStats(lifeQuests: lifeQuests, sessionQuests: questsDone, lifeMerged: lifeMerged, lifeTrades: lifeTrades,
                             lifeOffers: lifeOffers, running: running, status: phaseText, updated: Date())
        guard let group = Bundle.main.object(forInfoDictionaryKey: "SMTAppGroup") as? String, !group.isEmpty,
              let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
              let data = try? JSONEncoder().encode(st) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent("stats.json"), options: .atomic)
        WidgetCenter.shared.reloadTimelines(ofKind: "QuestWidget")
    }

    /// Save the last screen the bot read (at most once a minute per reason) for later inspection.
    func snapshot(_ label: String) {
        guard let (img, hits) = lastFrame else { return }
        if let t = lastSnapshot[label], Date().timeIntervalSince(t) < 60 { return }
        lastSnapshot[label] = Date()
        if running {
            if ["card-unreadable", "reroll-not-found", "quest-not-unlocking", "card-slow"].contains(label) { healthMisreads += 1 }
            if label.contains("unknown") || label == "event-screen" { healthUnknown += 1 }
        }
        Debug.snapshot(img, hits: hits, label: label)
    }

    // MARK: Permissions

    /// Asks macOS once (it only shows its prompt the first time), then opens the right Settings page.
    func requestPermissions() {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            openSettings("Privacy_ScreenCapture")
        } else if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            openSettings("Privacy_Accessibility")
        }
        refreshPermissions()
    }

    /// True when macOS is running this copy from a hidden temporary folder, because it was opened straight
    /// from Downloads. Permissions given to that copy don't stick: it has to be moved to Applications.
    var runningFromDownloads: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

    /// For when the switches in System Settings are on but macOS still says no. macOS tracks these permissions
    /// by the app's signature, so after an update (or switching between a downloaded and a self-built copy)
    /// the switch it shows can belong to the old copy. This clears this app's own entries and asks again.
    func resetPermissions() {
        let id = Bundle.main.bundleIdentifier ?? "local.soundmaptools"
        for service in ["ScreenCapture", "Accessibility"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = ["reset", service, id]
            try? p.run(); p.waitUntilExit()
        }
        note("Reset Screen Recording and Accessibility for this app — switch them on again in Settings, then press Relaunch.")
        CGRequestScreenCaptureAccess()
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        openSettings("Privacy_ScreenCapture")
        refreshPermissions()
    }

    func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    func refreshPermissions() {
        screenOK = CGPreflightScreenCaptureAccess()
        axOK = AXIsProcessTrusted()
    }

    /// Screen Recording changes only take effect after a relaunch.
    func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.5; open \"\(Bundle.main.bundlePath)\""]
        try? p.run()
        NSApp.terminate(nil)
    }

    // MARK: Resets

    func resetSession() {
        drops = 0; spent = 0; soldCount = 0; soldCoins = 0; skipped = 0; dupes = 0; cycleTimes = []
        startBalance = balance
        note("Session stats reset.")
    }

    func resetLifetime() {
        rarityCounts = [:]; genreCounts = [:]; sinceEpic = -1; sinceLyric = -1
        lifePulls = 0; lifeSpent = 0; lifeSold = 0; lifeSoldCoins = 0; lifeSkipped = 0; bestSale = 0; bestSaleName = ""
        lifeSince = Date().timeIntervalSince1970
        note("Lifetime stats reset.")
    }

    func clearHistory() {
        History.clear(); history = []; knownSongs = []; knownArtists = nil
        note("Pull history cleared (duplicate detection and coin economics start fresh).")
    }

    // MARK: Run loop

    func toggle() { running ? stop("Stopped.") : start() }

    func start() {
        refreshPermissions()
        guard screenOK, axOK else {
            note("Missing \(screenOK ? "" : "Screen Recording ")\(axOK ? "" : "Accessibility ")permission — use the banner above.")
            return
        }
        running = true
        phase = .searching
        bgFailed = false
        qphase = .navigate; currentQuest = nil; triedAt = [:]; listStale = 0; unknownSince = nil
        passSeen = []; passStartedAt = Date(); lastListSignature = ""
        goal = .quests; offerStage = 0; listLeaving = 0; cardWaitUntil = nil; recoverStep = 0
        // Keep the schedule across restarts; anything overdue runs shortly after Start.
        let lastInbox = Date(timeIntervalSince1970: Store.dbl("lastInboxAt", 0))
        let lastList = Date(timeIntervalSince1970: Store.dbl("lastListAt", 0))
        nextInbox = max(Date().addingTimeInterval(20), lastInbox.addingTimeInterval(Double(inboxEvery) * 60))
        nextList = max(Date().addingTimeInterval(8), lastList.addingTimeInterval(Double(listEvery) * 60))
        tradeTried = [:]; tradeDone = []; tradeRecorded = []; claimTried = [:]; claimingTrade = false
        lastClaimScan = .distantPast; scanningClaims = false; rowTapAt = nil; rowTapRetries = 0; rerollBlocked = false
        rerollPopupStrikes = 0; rerollPopupTaps = 0; acquireNoOpen = 0; sawUnlimitedPopup = false; lastPopupRerollAt = .distantPast; dropSeenAt = nil; openSeenAt = nil; dropPageSince = nil; dropBest = nil; dropShotsTaken = 0
        sellJob = nil; pickedRows = []
        questStatus = "Starting…"
        runStartedAt = Date()
        // "This run" numbers start from zero each Start (quests per hour used to divide the whole app session's
        // quests by just this run's time, giving numbers like 1,600 an hour).
        questsDone = 0; songsMerged = 0; questsSkipped = 0; tradesDone = 0; offersPosted = 0; rerollsDone = 0
        dropsAtStart = drops; cooldownEndedThisRun = false; cooldownSeenThisRun = false; cooldownZeroSince = nil; cooldownZeroReads = 0
        soldCount = 0; soldCoins = 0; spent = 0; maybeShiny = []; pendingRewardSale = nil; sellLooks = ("", 0, .distantPast)
        paused = false; pausedAt = nil; forceInbox = false; forceMarket = false
        waitUntil = nil; waitReason = ""; networkErrors = []; popupsHandled = 0; offersThisVisit = 0
        pendingPress = nil; pressMisses = [:]; tapsLearnedThisRun = 0; shiniesThisRun = 0
        healthMisreads = 0; healthUnknown = 0; healthRefused = 0; healthRecovered = 0; autoRecoverAt = nil
        let keys = [shortcuts[.stop].map { "\($0.label) to stop" }, shortcuts[.pause].map { "\($0.label) to pause" }].compactMap { $0 }
        note("Started \(mode == .quests ? "quests" : "drops").\(keys.isEmpty ? "" : " Press " + keys.joined(separator: ", ") + " from any app.")")
        publishWidget(force: true)
        refreshHotkeys()
        task = Task { [weak self] in
            while let self, !Task.isCancelled, self.running {
                if self.paused { await self.pausedTick(); try? await Task.sleep(for: .milliseconds(200)); continue }
                if self.mode == .quests { await self.questTick() } else { await self.tick() }
                await self.promoTick()
                // Mid-sequence: poll quickly. Waiting for drops: use the user's interval.
                let wait = self.mode == .quests ? 0.03 : self.phase == .searching ? self.interval : 0.15
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    func stop(_ why: String) {
        guard running else { return }
        DispatchQueue.global(qos: .utility).async { ShinyRefs.save() }
        running = false
        phase = .searching
        task?.cancel(); task = nil
        paused = false; pausedAt = nil
        refreshHotkeys()
        Task { await feed.stop() }
        note(why)
        summarizeRun(why)
        publishWidget(force: true)
        if why != "Stopped." && !why.hasPrefix("Stopped (") { notify(.stopped, "Soundmap Stat Tools stopped", why) }
    }

    // MARK: Pause and shortcuts

    /// Pausing holds the run where it is: nothing is reset and it carries on from the same step.
    private var spendBlocks: [Date] = []
    /// A tap was refused because it could spend something. Logged with a screenshot; the bot pauses so you can
    /// close the screen yourself (on a shop or payment screen straight away, otherwise after 2 refusals in a minute).
    func spendBlocked(_ why: String, hit: TextHit) {
        let now = Date()
        spendBlocks = spendBlocks.filter { now.timeIntervalSince($0) < 60 } + [now]
        if running { healthRefused += 1 }
        note("🛑 Didn't tap \(hit.text.isEmpty ? "there" : "“\(hit.text)”") — \(why). The bot never spends gems, diamonds or money.")
        snapshot("spend-blocked")
        Blackbox.save(label: "spend-blocked")
        if why.hasPrefix("shop") || spendBlocks.count >= 2, running, !paused {
            paused = true; pausedAt = now
            recoveries = recoveries.filter { now.timeIntervalSince($0) < 600 }
            // Not a shop/payment screen, and it hasn't had to do this 3 times in 10 minutes: it closes it itself shortly.
            if autoRecover && !why.hasPrefix("shop") && recoveries.count < 3 {
                autoRecoverAt = now.addingTimeInterval(12)
                note("⏸ Paused: a screen that can spend gems or money is open. The bot will close it and carry on in 12 s (or close it yourself and press Resume).")
            } else {
                note("⏸ Paused: a screen that can spend gems or money is open. Close it in the game, then press Resume.")
            }
            notify(.stuck, "Paused: purchase screen", "Soundmap is showing something that costs gems or money. Close it, then resume the bot.")
            publishWidget(force: true)
        }
    }

    /// While paused after a refused tap: once its time comes, close the screen (a cancel-type button, else the back
    /// arrow) and resume. Shop and payment screens are always left to you.
    func pausedTick() async {
        guard paused, let at = autoRecoverAt, Date() >= at else { return }
        autoRecoverAt = nil
        guard let pair = try? await grab() else { return }
        let (win, img) = pair
        let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img)) ?? [] }.value
        lastFrame = (img, hits)
        if hits.contains(where: { h in SpendGuard.shopScreen.contains { h.low.contains($0) } || SpendGuard.price(h.text) }) {
            note("⏸ Still paused: that's a shop or payment screen, which is always left to you. Close it, then press Resume.")
            notify(.stuck, "Paused: purchase screen", "Close it in Soundmap, then resume the bot.")
            return
        }
        recoveries.append(Date()); healthRecovered += 1
        let closers = ["x", "close", "cancel", "not now", "no thanks", "maybe later", "no", "back"]
        var done = false
        if let c = hits.first(where: { closers.contains($0.low) && $0.box.midY > 0.065 && $0.box.midY < 0.9 }) { done = await press(c, in: win) }
        if !done { let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win) }
        try? await Task.sleep(for: .milliseconds(600))
        spendBlocks = []
        note("🔁 Recovered by itself: closed the screen and carried on (\(recoveries.count) of 3 allowed in 10 min)")
        resume()
    }

    func togglePause() {
        guard running else { return }
        if paused { resume(); return }
        paused = true; pausedAt = Date()
        note("⏸ Paused\(shortcuts[.pause].map { " — press \($0.label) again to resume" } ?? "")")
        publishWidget(force: true)
    }

    func resume() {
        guard paused else { return }
        let away = Int(Date().timeIntervalSince(pausedAt ?? Date()))
        paused = false; pausedAt = nil; autoRecoverAt = nil
        // These timers measure how long a screen has been up: don't let the pause look like the game being stuck.
        unknownSince = nil; unstableSince = nil; lastQuickKey = ""; waitUntil = nil; waitReason = ""
        note("▶︎ Resumed after \(away >= 60 ? "\(away / 60) min \(away % 60) s" : "\(away) s")")
        publishWidget(force: true)
    }

    static func loadShortcuts() -> [HotkeyAction: Shortcut] {
        guard let d = Store.d.data(forKey: "shortcuts"),
              let m = try? JSONDecoder().decode([String: Shortcut].self, from: d) else { return HotkeyAction.defaults }
        var out: [HotkeyAction: Shortcut] = [:]
        for (k, v) in m { if let a = HotkeyAction(rawValue: k) { out[a] = v } }
        return out
    }

    func setShortcut(_ sc: Shortcut?, for a: HotkeyAction) {
        // One shortcut, one action: take it off any other action first.
        if let sc { for (other, v) in shortcuts where other != a && v.keyCode == sc.keyCode && v.mods == sc.mods { shortcuts[other] = nil } }
        shortcuts[a] = sc
        saveShortcuts()
    }

    func resetShortcuts() { shortcuts = HotkeyAction.defaults; saveShortcuts() }

    private func saveShortcuts() {
        let m = Dictionary(uniqueKeysWithValues: shortcuts.map { ($0.key.rawValue, $0.value) })
        if let d = try? JSONEncoder().encode(m) { Store.d.set(d, forKey: "shortcuts") }
        refreshHotkeys()
    }

    /// Registers only the shortcuts that do something right now, so Esc and ⌘9 still reach other apps while stopped.
    func refreshHotkeys() {
        Hotkeys.shared.onFire = { [weak self] a in Task { @MainActor in self?.hotkey(a) } }
        let running = self.running, mode = self.mode
        Hotkeys.shared.register(shortcuts) { a in
            switch a {
            case .pause, .stop: return running
            case .startQuests, .startDrops: return !running
            case .checkInbox, .postOffers: return running && mode == .quests
            }
        }
        objectWillChange.send()
    }

    private func hotkey(_ a: HotkeyAction) {
        switch a {
        case .pause: togglePause()
        case .stop: stop("Stopped (\(shortcuts[.stop]?.label ?? "shortcut")).")
        case .startQuests: guard !running else { return }; mode = .quests; start()
        case .startDrops: guard !running else { return }; mode = .drops; start()
        case .checkInbox:
            guard running, mode == .quests else { return }
            forceInbox = true; nextInbox = Date(); note("Inbox check requested — it runs after the current quest.")
        case .postOffers:
            guard running, mode == .quests else { return }
            forceMarket = true; nextList = Date(); note("Posting offers requested — it runs after the current quest.")
        }
    }

    // MARK: Window capture

    private func findWindow() async throws -> SCWindow? {
        if let w = cachedWindow, Date().timeIntervalSince(cachedAt) < 1 { return w }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let me = ProcessInfo.processInfo.processIdentifier
        let name = targetApp.lowercased()
        cachedWindow = content.windows.filter { w in
            guard let app = w.owningApplication, app.processID != me,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return false }
            return app.applicationName.lowercased() == name && w.frame.width > 150 && w.frame.height > 150
        }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        cachedAt = Date()
        return cachedWindow
    }

    /// Latest picture of the game window: live feed if possible, else a one-off screenshot.
    func grab() async throws -> (SCWindow, CGImage)? {
        guard let win = try await findWindow() else { await feed.stop(); return nil }
        if liveFeed {
            do {
                try await feed.ensure(for: win)
                // A feed that has gone quiet for a few seconds may be stuck (it once showed the same screen for
                // minutes): take a fresh screenshot instead so the bot never acts on an old picture.
                if let img = feed.latest, feed.age < 3 { return (win, img) }
                // Quiet feed (a still screen sends no frames): one fresh screenshot a second is plenty.
                if let shot = quietShot, Date().timeIntervalSince(shot.at) < 1 { return (win, shot.img) }
            } catch {
                liveFeed = false
                note("Live feed unavailable (\(error.localizedDescription)) — using screenshots.")
            }
        }
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(win.frame.width * scale)
        cfg.height = Int(win.frame.height * scale)
        cfg.showsCursor = false
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        if liveFeed { quietShot = (img, Date()) }
        return (win, img)
    }
    private var quietShot: (img: CGImage, at: Date)?

    /// OCR off the main thread. Fast mode (~7 ms) for polling, accurate (~100+ ms) for decisions.
    private func read(_ img: CGImage, accurate: Bool) async -> Screen {
        let cats = self.cats, ol = openLabel, cl = collectLabel
        return await Task.detached(priority: .userInitiated) {
            let hits = (try? recognizeText(in: img, fast: !accurate)) ?? []
            return Screen(hits: hits, image: accurate ? img : nil, cats: cats, openLabel: ol, collectLabel: cl)
        }.value
    }

    private func updateTopBar(_ s: Screen) {
        if let d = s.diamonds { diamonds = d }
        // The full map top bar (with diamonds) is where the hourglass lives: no hourglass there = no cooldown.
        if s.diamonds != nil {
            let new = s.cooldown ?? 0
            let now = Date()
            if new == 0 {
                // The hourglass hides for a moment while a card animates in or out, which used to read as
                // "cooldown finished" with hundreds of pulls left. Only believe 0 with no card on screen, read
                // 3 times over 4 s — and, if the last count was well above 0 (it counts down one per pull),
                // only after 20 s of 0.
                if s.collectButton != nil || s.openButton == nil && (gameCooldown ?? 0) > 0 { return }
                if cooldownZeroSince == nil { cooldownZeroSince = now; cooldownZeroReads = 0 }
                cooldownZeroReads += 1
                let waited = now.timeIntervalSince(cooldownZeroSince!)
                let last = gameCooldown ?? 0
                if cooldownZeroReads < 3 || waited < 4 || (last > 3 && waited < 20) { return }
            } else {
                cooldownZeroSince = nil; cooldownZeroReads = 0
            }
            if new > 0 && (gameCooldown ?? 0) == 0 { note("⌛ Game cooldown started: \(new)") }
            if new == 0 && (gameCooldown ?? 0) > 0 {
                note("⌛ Game cooldown finished")
                if running && mode == .drops && dropStop == .cooldown { cooldownEndedThisRun = true }
            }
            gameCooldown = new
            if running && mode == .drops && dropStop == .cooldown {
                // Fill X in from the hourglass: the pulls left in the cooldown, counted from this run's pulls so far.
                if new > 0 { maxDrops = dropsThisRun + new; cooldownSeenThisRun = true }
                else if !cooldownSeenThisRun && !cooldownEndedThisRun {
                    stop("No cooldown is running, so there's nothing to wait for. Choose “After X pulls” to set a number instead.")
                }
            }
        }
    }

    /// False when the tap was refused (spend guard, Re-Roll without Trader+) or couldn't be sent.
    @discardableResult
    func press(_ hit: TextHit, in win: SCWindow) async -> Bool {
        // Re-roll only works with Trader+; without it the button just opens a popup — never tap it then.
        if !traderPlus || rerollBlocked, let hits = lastFrame?.1,
           hits.contains(where: { r in
               (squash(r.text).hasSuffix("reroll") || r.low == "re-roll")
                   && abs(r.box.midY - hit.box.midY) < 0.035
                   && hit.box.midX > r.box.minX - 0.12 && hit.box.midX < r.box.maxX + 0.12
           }) {
            Debug.log("blocked a tap on Re-Roll (Trader+ is off)")
            return false
        }
        // Spend guard: never tap anything that buys, costs gems/diamonds or real money (or coins outside Drops).
        guard let (img, hits) = lastFrame else { Debug.log("no screen read yet — tap skipped"); return false }
        if let why = SpendGuard.blockReason(tap: hit, hits: hits, image: img, allowCoins: mode == .drops) {
            spendBlocked(why, hit: hit)
            return false
        }
        lastTapAt = Date(); tapKey = lastQuickKey
        // Learning: a button that didn't respond a moment ago is tapped a little higher or lower this time,
        // and a position that worked before is remembered (Settings → Advanced can forget them).
        let label = squash(hit.text)
        var nudge = 0
        if (2...24).contains(label.count) {
            nudge = tapFixes[label] ?? 0
            if let m = pressMisses[label], Date().timeIntervalSince(m.at) < 20 {
                nudge = (nudge + m.count) % Engine.tapNudges.count
            }
            pendingPress = (label, lastQuickKey, Date(), nudge)
        }
        let f = win.frame  // global points, top-left origin (same space as CGEvent)
        // Safe zone: anything in the bottom ~6% can hit the home bar and close Soundmap.
        let y = min(max(hit.box.midY + Engine.tapNudges[nudge] * (hit.box.midY > 0.1 ? 1 : 0), 0.065), 0.92)
        if y != hit.box.midY && hit.box.midY < 0.065 { Debug.log("tap raised from y=\(String(format: "%.3f", hit.box.midY)) to the safe zone") }
        let p = CGPoint(x: f.minX + min(max(hit.box.midX, 0.04), 0.96) * f.width, y: f.minY + (1 - y) * f.height)
        guard let pid = win.owningApplication?.processID else { return false }
        if let t = bgTarget(win) {
            await waitForTypingPause()
            await BackgroundInput.click(t, at: p, hold: clickSpeed.hold); return true
        }
        _ = pid
        await borrowInput(win)
        guard running || !shareMouse else { return false }
        if let app = NSRunningApplication(processIdentifier: pid), !app.isActive {
            app.activate()
            try? await Task.sleep(for: .milliseconds(150))
        }
        await quickClick(at: p, clickSpeed)
        giveBack()
        return true
    }

    private var lastPopupAt = Date.distantPast
    private var networkErrors: [Date] = []
    @Published var popupsHandled = 0
    /// After an error the bot waits before acting again; this says until when and why.
    @Published var waitUntil: Date?
    @Published var waitReason = ""

    /// Handles a popup the bot recognises. True when one was on screen (pressed, or waiting on it).
    private func handlePopup(_ hits: [TextHit], _ img: CGImage?, _ win: SCWindow) async -> Bool {
        guard let d = PopupKnowledge.read(hits, image: img) else { return false }
        let now = Date()
        if now.timeIntervalSince(lastPopupAt) < 1.5 { return true }       // give the last press time to work
        lastPopupAt = now
        unknownSince = nil
        guard let b = d.button else {
            switch d.kind {
            case .update where d.hasButtons, .signIn where d.hasButtons, .maintenance where d.hasButtons:
                // Only the user can deal with these: hold the run instead of guessing.
                if !paused {
                    note("⚠︎ Soundmap is showing a \(d.kind.rawValue): “\(d.message)” — pausing until you deal with it")
                    notify(.stopped, "Soundmap needs you", d.message)
                    snapshot("popup-\(d.kind)")
                    togglePause()
                }
                return true
            default:
                return false
            }
        }
        popupsHandled += 1
        note("⚠︎ Soundmap showed a \(d.kind.rawValue): “\(d.message)” — pressing \(b.text)")
        await press(b, in: win)
        // Patience afterwards: errors mean the game (or its server) needs a moment.
        switch d.kind {
        case .network:
            networkErrors = networkErrors.filter { now.timeIntervalSince($0) < 300 } + [now]
            let n = networkErrors.count
            if n >= 8 {
                note("⚠︎ \(n) connection errors in 5 minutes — pausing. Check your connection, then resume.")
                notify(.stopped, "Soundmap keeps losing its connection", "Paused after \(n) network errors in 5 minutes.")
                networkErrors = []
                togglePause()
            } else {
                let wait = [3.0, 8, 20, 45, 90, 120, 120][min(n - 1, 6)]
                holdOff(wait, "Waiting \(Int(wait)) s for the connection (error \(n) in 5 min)…")
            }
        case .maintenance: holdOff(120, "Soundmap is under maintenance — trying again in 2 min…")
        case .issue, .notEnough: holdOff(2, "Letting the game recover from an error…")
        default: break
        }
        return true
    }

    /// Did the last button press do anything? Once the game has had time to react: if the screen changed, the
    /// position worked (remember it if it took a nudge); if not, count a miss so the next press is nudged.
    func reviewLastPress(_ key: String, _ now: Date) {
        guard let p = pendingPress, now.timeIntervalSince(p.at) >= speed.reactWait + 0.5 else { return }
        pendingPress = nil
        if key != p.key {
            let hadMisses = pressMisses[p.label] != nil
            pressMisses[p.label] = nil
            if hadMisses && p.nudge != (tapFixes[p.label] ?? 0) {
                tapFixes[p.label] = p.nudge == 0 ? nil : p.nudge
                tapsLearnedThisRun += 1
                let d = Engine.tapNudges[p.nudge]
                note("🧠 Learned: “\(p.label)” responds when tapped \(d == 0 ? "in the middle" : d < 0 ? "a little lower" : "a little higher") — remembered for next time")
            }
        } else {
            let m = pressMisses[p.label]
            let count = (m.map { now.timeIntervalSince($0.at) < 20 ? $0.count : 0 } ?? 0) + 1
            pressMisses[p.label] = (count, now)
            // A remembered position that keeps missing is forgotten.
            if count >= 3, tapFixes[p.label] != nil { tapFixes[p.label] = nil; Debug.log("forgot the learned position for \(p.label)") }
        }
    }

    // MARK: Update check

    static let releasesAPI = URL(string: "https://api.github.com/repos/ZephyrPotts/soundmap-stat-tools/releases/latest")!
    static let releasesPage = URL(string: "https://github.com/ZephyrPotts/soundmap-stat-tools/releases/latest")!

    /// Asks GitHub for the latest release (no personal information is sent). Automatic checks run at most every 6 hours.
    func checkForUpdate(manual: Bool = false) async {
        guard manual || checkUpdates else { return }
        let last = Store.dbl("lastUpdateCheck", 0)
        if !manual && Date().timeIntervalSince1970 - last < 6 * 3600 {
            if let v = Store.d.string(forKey: "latestVersion"), Engine.isNewer(v, than: Engine.appVersion) {
                updateAvailable = UpdateInfo(version: v, url: URL(string: Store.str("latestURL", "")) ?? Engine.releasesPage)
            }
            return
        }
        if manual { updateStatus = "Checking…" }
        var req = URLRequest(url: Engine.releasesAPI, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("SoundmapStatTools", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            if manual { updateStatus = "Couldn't reach GitHub. Try again later." }
            return
        }
        let v = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let url = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? Engine.releasesPage
        Store.set(Date().timeIntervalSince1970, "lastUpdateCheck"); Store.set(v, "latestVersion"); Store.set(url.absoluteString, "latestURL")
        if Engine.isNewer(v, than: Engine.appVersion) {
            if updateAvailable?.version != v { note("Version \(v) is available on GitHub.") }
            updateAvailable = UpdateInfo(version: v, url: url)
            updateStatus = "Version \(v) is available."
        } else {
            updateAvailable = nil
            updateStatus = "You have the latest version (\(Engine.appVersion))."
        }
    }

    static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // MARK: History, run summaries and schedule

    var lifeCounters: [Int] { [lifeQuests, lifeMerged, lifeTrades, lifeOffers, lifeRerolls, lifeSold] }

    /// Keeps today's start/end lifetime totals so the History chart can show per-day numbers.
    func recordDay() {
        let key = DayStats.key(Date()), cur = lifeCounters
        if var d = days[key] {
            guard d.end != cur else { return }
            d.end = cur; days[key] = d
        } else {
            let prev = days.keys.filter { $0 < key }.max().flatMap { days[$0]?.end } ?? cur
            days[key] = DayStat(start: prev.count == cur.count ? prev : cur, end: cur)
        }
        DayStats.save(days)
    }

    func summarizeRun(_ why: String) {
        guard let started = runStartedAt else { return }
        let r = RunSummary(start: started, end: Date(), mode: mode.rawValue, quests: questsDone, merged: songsMerged,
                           trades: tradesDone, offers: offersPosted, rerolls: rerollsDone, sold: soldCount, soldCoins: soldCoins,
                           spent: spent, shinies: shiniesThisRun, popups: popupsHandled, tapFixes: tapsLearnedThisRun, why: why,
                           pulls: mode == .drops ? drops - dropsAtStart : nil,
                           misreads: healthMisreads, unknown: healthUnknown, refused: healthRefused, recovered: healthRecovered)
        recordDay()
        guard r.duration >= 30 else { return }
        Runs.append(r); runs.append(r)
        if runs.count > 200 { runs.removeFirst(runs.count - 200) }
        note("Run summary: \(r.line)")
    }

    /// Start or stop at the hours set in Settings → Quests → Schedule (checked every couple of seconds).
    func scheduleTick() {
        let now = Date(), cal = Calendar.current
        let h = cal.component(.hour, from: now), m = cal.component(.minute, from: now)
        let day = DayStats.key(now)
        func once(_ tag: String, _ act: () -> Void) {
            let k = "\(day)-\(tag)"
            guard lastScheduleAction != k else { return }
            lastScheduleAction = k; Store.set(k, "lastScheduleAction"); act()
        }
        if startAtOn, !running, h == startAtHour, m < 10, screenOK, axOK {
            once("start\(h)") {
                if let m = Mode(rawValue: scheduleMode.capitalized) { mode = m }
                note("Schedule: starting \(mode.rawValue.lowercased()) at \(hourText(h))"); start()
            }
        }
        // Double XP ended: say what it earned, and switch back if the bot switched modes for it.
        let dbl = XPTracker.shared.doubleActive
        if doubleWasOn && !dbl {
            note("✴️ Double XP is over — +\(XPTracker.shared.eventXP.formatted()) XP counted during the event")
            if let back = modeBeforeDoubleXP {
                modeBeforeDoubleXP = nil
                if running && mode != back { stop("Double XP over: switching back to \(back.rawValue)."); mode = back; start() }
            }
        }
        doubleWasOn = dbl
        if stopAtOn, running, h == stopAtHour, m < 10 {
            once("stop\(h)") { stop("Schedule: stopped at \(hourText(h)).") }
        }
    }

    func hourText(_ h: Int) -> String {
        var c = DateComponents(); c.hour = h; c.minute = 0
        return Calendar.current.date(from: c).map { $0.formatted(date: .omitted, time: .shortened) } ?? "\(h):00"
    }

    private func holdOff(_ seconds: Double, _ why: String) {
        waitUntil = Date().addingTimeInterval(seconds); waitReason = why
        if seconds >= 8 { note(why) }
    }

    /// True while the bot is waiting after an error (it shows why instead of acting).
    private func holdingOff(_ now: Date) -> Bool {
        guard let w = waitUntil else { return false }
        if now >= w { waitUntil = nil; waitReason = ""; return false }
        questStatus = waitReason
        return true
    }

    private var lastCaptureErrorAt = Date.distantPast
    /// Capturing the game window failed. A missing permission ends the run; anything else is logged once in a while.
    private func captureFailed(_ error: Error) {
        let msg = error.localizedDescription
        if msg.lowercased().contains("tcc") || msg.lowercased().contains("declined") {
            refreshPermissions()
            stop("Screen Recording isn't allowed for Soundmap Stat Tools any more — allow it again (see the banner), then press Start.")
            return
        }
        if Date().timeIntervalSince(lastCaptureErrorAt) > 10 { lastCaptureErrorAt = Date(); note("Error: \(msg)") }
    }

    /// Called when a button needed a retry: background clicks may not be reaching the game.
    private func retried(_ tries: Int) {
        if backgroundClicks && !bgFailed && tries >= 2 {
            bgFailed = true
            note("⚠︎ Background clicks aren't reaching Soundmap — switching to normal clicks for this run.")
        }
    }

    /// Try to close a popup we decided not to pay for.
    func dismiss(_ win: SCWindow) {
        guard let pid = win.owningApplication?.processID else { return }
        for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.postToPid(pid) }
    }

    // MARK: Test scan

    func testScan() {
        Task {
            do {
                guard let (win, img) = try await grab() else { note("No visible “\(targetApp)” window found."); return }
                let t0 = Date()
                let quick = await read(img, accurate: false)
                let t1 = Date()
                let s = await read(img, accurate: true)
                let t2 = Date()
                updateTopBar(s)
                if let b = s.balance { balance = b }
                note("Window: \(win.owningApplication?.applicationName ?? "?") \(Int(win.frame.width))×\(Int(win.frame.height)) · fast read \(Int(t1.timeIntervalSince(t0) * 1000)) ms, accurate \(Int(t2.timeIntervalSince(t1) * 1000)) ms")
                note("Coins \(s.balance.map(fmt) ?? "—") · Diamonds \(s.diamonds.map(fmt) ?? "—") · Hourglass \(s.cooldown.map(String.init) ?? "—")")
                if let o = s.openButton {
                    note("Drop: “\(o.text)” cost \(s.openCost.map(fmt) ?? "?") · \(s.rarity ?? "?") · \(s.genre ?? "?") → \(skipReason(s) ?? "would open")")
                } else if s.rarity != nil {
                    note("Card: \(s.title ?? "?") — \(s.artist ?? "?") [\(s.rarity ?? "?") · \(s.genre ?? "?")], sell \(s.sellValue.map(fmt) ?? "?")")
                }
                if quick.openButton == nil && quick.collectButton == nil && s.openButton == nil && s.collectButton == nil {
                    note("No drop buttons on screen.")
                }
            } catch { note("Error: \(error.localizedDescription)") }
        }
    }

    // MARK: Decisions

    /// Why we shouldn't pay for this drop (nil = open it).
    func skipReason(_ s: Screen) -> String? {
        guard let cost = s.openCost else { return "couldn't read the price" }
        if cost > maxCost { return "costs more than \(fmt(maxCost))" }
        if let r = s.rarity {
            if skipRarities.contains(r) { return "\(r) is switched off" }
            if lossLimitOn, !isKept(r), let exp = expectedSell(r), cost - exp > maxLoss {
                return "\(r) usually sells for \(fmt(exp)), losing \(fmt(cost - exp))"
            }
        } else if !openUnreadable { return "couldn't read the rarity" }
        if let g = s.genre, skipGenres.contains(g) { return "\(g) is switched off" }
        return nil
    }

    // MARK: Sequence

    private func tick() async {
        let grabbed: (SCWindow, CGImage)?
        do { grabbed = try await grab() } catch { captureFailed(error); return }
        guard let (win, firstImg) = grabbed else { phase = .searching; return }
        var img = firstImg

        // Cheap fast read every tick; accurate read only when we need to decide something.
        let quick = await read(img, accurate: false)
        var s = quick
        let needsDetail: Bool
        switch phase {
        case .searching:
            needsDetail = quick.openButton != nil || quick.collectButton != nil || Date().timeIntervalSince(lastDetailRead) > 10
        case .opening:
            needsDetail = quick.collectButton != nil
        default:
            needsDetail = false
        }
        if needsDetail {
            if quick.collectButton != nil {
                // The card is still animating in when Collect first shows: wait, then read a fresh frame.
                try? await Task.sleep(for: .milliseconds(800))
                if let again = try? await grab() { img = again.1 }
            }
            s = await read(img, accurate: true)
            lastFrame = (img, s.hits)
            FramePixelCache.drop(); Blackbox.add(img, s.hits)
            if s.collectButton != nil && (s.rarity == nil || s.title == nil) && EventScreen.read(s.hits) == nil { snapshot("card-unreadable") }
            lastDetailRead = Date()
            updateTopBar(s)
            // A balance that jumps far from the last one is usually a misread (2,409,552 read as "20" stopped a run):
            // it's only believed once a second read agrees.
            var readBalance = s.balance
            if let b0 = s.balance, let old = balance {
                let fell = old - b0, rose = b0 - old
                if fell > max(1000, 3 * (pendingPrice ?? 100)) || rose > max(5000, old / 2) {
                    if let sus = balanceSuspect, abs(sus - b0) <= max(5, b0 / 50) { balanceSuspect = nil }
                    else { balanceSuspect = b0; healthMisreads += 1; Debug.log("balance read \(b0) looks wrong (was \(old)) — waiting for a second read"); readBalance = nil }
                } else { balanceSuspect = nil }
            }
            if let b = readBalance {
                if startBalance == nil { startBalance = b; note("Starting balance: \(fmt(b)) coins") }
                if let before = balanceBeforeOpen, case .searching = phase, b != before {
                    let actual = before - b + pendingSale
                    if let p = pendingPrice, p != actual {
                        if actual < 0 || actual > p * 3 {
                            // Coins came in from elsewhere (an event prize, a sale) or the number was misread: not a price.
                            Debug.log("balance change \(actual) doesn't fit a \(p)-coin drop — not counted")
                        } else {
                            note("⚠︎ Balance says that drop cost \(fmt(actual)), button said \(fmt(p))")
                            // Count what was really paid, so the budget stays right.
                            if actual > p { spent += actual - p; lifeSpent += actual - p }
                        }
                    }
                    balanceBeforeOpen = nil; pendingPrice = nil; pendingSale = 0
                }
                balance = b
            }
            // Fast read can be fooled; trust the accurate one for buttons.
            if s.openButton == nil && s.collectButton == nil && phase == .searching { return }
        }

        let now = Date()
        if await handlePopup(s.hits, img, win) { return }
        if await watchDoubleXP(s.hits, win) { return }
        if await eventRewardTick(s.hits, img, win) { return }
        if holdingOff(now) { return }
        switch phase {

        case .searching:
            if s.collectButton != nil { await handleCard(s, win); return }   // card already up
            // Stop rules (pulls, cooldown, time) — only between drops, never while a paid card may still be coming.
            if now >= holdOpenUntil, let why = dropStopReason(now) { stop(why); return }
            guard s.openButton != nil, needsDetail else { skipSignature = nil; return }
            let o = s.openButton!
            if let reason = skipReason(s) {
                let sig = "\(s.openCost ?? -1)|\(s.rarity ?? "?")|\(s.genre ?? "?")"
                if sig != skipSignature {
                    skipSignature = sig
                    skipped += 1; lifeSkipped += 1
                    note("Skipping drop (\(s.rarity ?? "?") · \(s.genre ?? "?") · \(s.openCost.map(fmt) ?? "?")): \(reason)")
                    dismiss(win)
                }
                return
            }
            skipSignature = nil
            let cost = s.openCost ?? 0
            if budget > 0, spent + cost > budget { stop("Budget reached: spent \(fmt(spent)) of \(fmt(budget))."); return }
            if keepCoins > 0, let b = balance, b - cost < keepCoins {
                stop("Keeping at least \(fmt(keepCoins)) coins: \(fmt(b)) left, this drop costs \(fmt(cost))."); return
            }
            if let b = balance, b < cost { stop("Not enough coins (\(fmt(b)) < \(fmt(cost)))."); return }
            guard now >= holdOpenUntil else { return }   // a paid drop's card may still be coming
            balanceBeforeOpen = balance
            dropOpenedAt = Date()
            pendingPrice = cost
            openCharged = false
            cycleStart = now
            await press(o, in: win)
            note("Opening \(s.rarity ?? "?") · \(s.genre ?? "?") drop for \(fmt(cost)) coins…")
            phase = .opening(since: now, tries: 1)

        case .opening(let since, let tries):
            if s.collectButton != nil && needsDetail {
                spent += pendingPrice ?? 0
                lifeSpent += pendingPrice ?? 0
                await handleCard(s, win); return
            }
            let waited = now.timeIntervalSince(since)
            // Soundmap takes the coins the moment Open is tapped, but the card can take 2–5 s to appear and the
            // Open screen stays up meanwhile. Tapping again then buys a second drop, so only tap again when the
            // balance shows the first tap didn't go through.
            if let o = s.openButton, waited > 2.5, !openCharged {
                let fresh = await read(img, accurate: true)
                guard let b = fresh.balance, let before = balanceBeforeOpen else {
                    if waited > 8 { note("No card appeared and the balance couldn't be read — not tapping Open again."); holdOpenUntil = now.addingTimeInterval(8); phase = .searching }
                    return
                }
                if b < before { openCharged = true; return }        // paid: the card is on its way
                guard b == before else { return }                    // misread: never risk paying twice
                if tries >= 3 { note("Open didn't respond after 3 tries — back to searching."); phase = .searching; return }
                retried(tries)
                await press(o, in: win)
                phase = .opening(since: now, tries: tries + 1)
            } else if waited > (openCharged ? 12 : 8) {
                note(openCharged ? "Paid for the drop but no card appeared yet — waiting before opening another." : "No card appeared — back to searching.")
                if openCharged { holdOpenUntil = now.addingTimeInterval(8) }
                phase = .searching
            }

        case .collecting(let since, let tries), .selling(let since, let tries):
            let isSell: Bool = { if case .selling = phase { return true } else { return false } }()
            // A "Sell?" confirmation popup, if the game shows one.
            if isSell, let confirm = s.hits.first(where: { ["sell", "confirm", "yes", "ok"].contains($0.low) }) {
                await press(confirm, in: win); return
            }
            let target = isSell ? s.sellButton : s.collectButton
            if let t = target {
                guard now.timeIntervalSince(since) > 1.2 else { return }
                if tries >= 3 { note("\(isSell ? "Sell" : "Collect") didn't respond after 3 tries — back to searching."); phase = .searching; return }
                retried(tries)
                await press(t, in: win)
                phase = isSell ? .selling(since: now, tries: tries + 1) : .collecting(since: now, tries: tries + 1)
            } else if s.collectButton == nil {
                if let c = cycleStart {
                    cycleTimes.append(now.timeIntervalSince(c))
                    if cycleTimes.count > 30 { cycleTimes.removeFirst() }
                    cycleStart = nil
                }
                phase = .searching
                if let why = dropStopReason(now) { stop(why) }
            }
        }
    }

    /// A new card is showing: record it, then sell or collect it.
    /// True the first time the bot sees a song by this artist (checked against every song it has recorded).
    func isNewArtist(_ artist: String?) -> Bool {
        guard let a = artist.map(squash), !a.isEmpty else { return false }
        if knownArtists == nil { knownArtists = Set(knownSongs.compactMap { $0.split(separator: "|", omittingEmptySubsequences: false).last.map(String.init) }) }
        return knownArtists!.insert(a).inserted
    }

    private func handleCard(_ s: Screen, _ win: SCWindow) async {
        // An event prize song wasn't paid for: it's not a drop pull.
        if !noteEventSong(s, lastFrame?.0) { drops += 1; lifePulls += 1 }
        let newArtist = isNewArtist(s.artist)
        let r = s.rarity ?? "Unknown"
        let g = s.genre ?? "Unknown"
        rarityCounts[r, default: 0] += 1
        genreCounts[g, default: 0] += 1
        if sinceEpic >= 0 { sinceEpic += 1 }
        if sinceLyric >= 0 { sinceLyric += 1 }
        if r == "Epic" { sinceEpic = 0 }
        if r == "Lyrics" { sinceLyric = 0 }

        let key = songKey(s.title, s.artist)
        let isDupe = key.map { knownSongs.contains($0) } ?? false
        if let key { knownSongs.insert(key) }
        if isDupe { dupes += 1 }
        if isKept(r) { notify(.rare, "★ \(r) pulled!", "\(s.title ?? "?") — \(s.artist ?? "?")") }

        var kept = isKept(r)
        if let img = lastFrame?.0, let chip = s.rarityHit {
            let sc = shinyCheck(chip, in: img)
            if sc == .shiny {
                rememberShiny(s.title, artist: s.artist, where: "drop")
                notify(.rare, "✨ Shiny pulled!", "\(s.title ?? "?") — \(s.artist ?? "?")")
            }
            if sc == .unsure { noteMaybeShiny(s.title, artist: s.artist) }
            if sc != .normal { kept = true }
        }
        if isShinyKnown(s.title, artist: s.artist) { kept = true }
        let pulledShiny = isShinyKnown(s.title, artist: s.artist) && !isMaybeShiny(s.title, artist: s.artist)
        if let img = lastFrame?.0 { addToShowcase(img, s, source: "Drop") }
        let name = "\(kept ? "★ " : "")\(s.title ?? "?") — \(s.artist ?? "?") [\(r) · \(g)]"

        // Never sell kept rarities. Otherwise sell during a cooldown, duplicates, and cards worth enough.
        var sellReason: String?
        if !kept {
            if sellDuringCooldown && onCooldown { sellReason = "cooldown" }
            else if sellDuplicates && isDupe { sellReason = "duplicate" }
            else if autoSell, let v = s.sellValue, v >= sellAt { sellReason = "worth ≥ \(fmt(sellAt))" }
        }

        var action = "collected"
        if let why = sellReason, let sb = s.sellButton {
            let v = s.sellValue ?? 0
            soldCount += 1; soldCoins += v; pendingSale += v
            lifeSold += 1; lifeSoldCoins += v
            if v > bestSale { bestSale = v; bestSaleName = "\(s.title ?? "?") — \(s.artist ?? "?")" }
            note("Selling \(name) for \(fmt(v)) (\(why))")
            action = "sold"
            await press(sb, in: win)
            phase = .selling(since: Date(), tries: 1)
        } else if let c = s.collectButton {
            note("Collecting \(name)\(isDupe ? " (duplicate)" : "")")
            await press(c, in: win)
            phase = .collecting(since: Date(), tries: 1)
        }

        // XP: songs count when collected from a drop (Soundmap's rule), plus a new artist seen.
        if action == "collected" { XPTracker.shared.add(XP.song(r, shiny: pulledShiny), "Drops", "\(pulledShiny ? "Shiny " : "")\(r) song") }
        if newArtist { XPTracker.shared.add(XP.newArtist, "Drops", "New artist: \(s.artist ?? "?")") }
        let p = Pull(t: Date().timeIntervalSince1970, cost: pendingPrice ?? 0, rarity: r, genre: g,
                     title: s.title ?? "", artist: s.artist ?? "", sell: s.sellValue, action: action)
        history.append(p)
        History.append(p)
    }
}

// MARK: - Quests & trades cycle

enum Mode: String, CaseIterable { case drops = "Drops", quests = "Quests" }

enum Goal { case quests, inbox, market }

enum QPhase: Equatable {
    case navigate                                // get to the quest list and pick a quest
    case filling(taps: Int, scrolls: Int)        // adding songs on a quest page
    case confirming(since: Date)                 // tapped Open, waiting for "Are you sure…"
    case afterMerge(since: Date)                 // tapped Let's Go, waiting to come back
    case roundWait(until: Date)                  // every quest checked, nothing doable yet
}

extension Engine {
    func questTick() async {
        let grabbed: (SCWindow, CGImage)?
        do { grabbed = try await grab() } catch { captureFailed(error); return }
        guard let (win, img) = grabbed else { questStatus = "Soundmap window not found"; return }
        let cats = self.cats
        let now = Date()
        // Cheap check first (~10 ms): has the screen stopped moving? Only then do the accurate read.
        let quick = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img, fast: true)) ?? [] }.value
        let quickKey = quick.map { "\(squash($0.text).prefix(14))@\(Int($0.box.midY * 150))" }.joined(separator: "|")
        if quickKey != lastQuickKey {
            lastQuickKey = quickKey; keyChangedAt = now
            if unstableSince == nil { unstableSince = now }
        }
        reviewLastPress(quickKey, now)
        // Patience: after a tap, give the game time to react, then let the new screen finish loading.
        let sinceTap = now.timeIntervalSince(lastTapAt)
        if sinceTap < speed.afterTap { return }
        if quickKey == tapKey && sinceTap < speed.reactWait { return }            // the game hasn't reacted yet
        if now.timeIntervalSince(keyChangedAt) < speed.still,
           now.timeIntervalSince(unstableSince ?? now) < 2.5 { return }            // still loading (a screen that never stops moving gets through after 2.5 s)
        let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img)) ?? [] }.value
        lastFrame = (img, hits)
        FramePixelCache.drop()
        Blackbox.add(img, hits)

        unstableSince = nil

        if await handlePopup(hits, img, win) { return }
        if await watchDoubleXP(hits, win) { return }
        if await eventRewardTick(hits, img, win) { return }
        // "Are you sure to quicksell this song for coins?" (No / Yes) after pressing "Sell for" on a reward card.
        // The game splits the question over two lines, so any line mentioning quicksell / want to sell counts.
        if sellJob == nil, hits.contains(where: { $0.low.contains("quicksell") || $0.low.contains("quick sell")
                                               || $0.low.contains("want to sell") || $0.low.contains("sell this") }) {
            unknownSince = nil
            let yes = hits.first(where: { ["yes", "sell", "confirm"].contains($0.low) && $0.box.midY < 0.8 && $0.box.midY > 0.1 })
            let no = hits.first(where: { ["no", "cancel"].contains($0.low) && $0.box.midY < 0.8 && $0.box.midY > 0.1 })
            let sale = pendingRewardSale
            // Last look before it's final: the song must not be a shiny we know of, and the bot must have asked to sell it.
            let known = sale.map { isShinyKnown($0.title, artist: $0.artist) } ?? true
            if let b = yes, let sale, now.timeIntervalSince(rewardSellAt) < 15, !known {
                pendingRewardSale = nil; rewardSellAt = .distantPast
                note("Confirming the quicksell of \(sale.title ?? "?") — \(sale.artist ?? "?") [\(sale.rarity ?? "?")] for \(fmt(sale.coins)) coins")
                if await press(b, in: win) {
                    soldCount += 1; soldCoins += sale.coins; lifeSold += 1; lifeSoldCoins += sale.coins
                    ArtistBook.shared.rewardSold(sale.artist ?? "")
                    QuestLog.add(["event": "reward-sold", "artist": sale.artist ?? "", "title": sale.title ?? "",
                                  "rarity": sale.rarity ?? "", "coins": sale.coins])
                }
                await settle(); return
            }
            if let b = no {
                note(known && sale != nil ? "⚠︎ That song is a known shiny — not quickselling it" : "Closing a quicksell popup the bot didn't ask for")
                pendingRewardSale = nil; rewardSellAt = .distantPast
                await press(b, in: win); await settle(); return
            }
            return
        }
        if pendingRewardSale != nil, now.timeIntervalSince(rewardSellAt) > 15 { pendingRewardSale = nil }
        if holdingOff(now) { return }

        var moved: Bool?
        if let sc = scrollCheck { moved = checkScroll(before: sc, after: hits); scrollCheck = nil }

        // A song card (merge reward or a song received in a trade): always collect it, then carry on.
        if hits.contains(where: { $0.low == "collect" }) {
            let ol = openLabel, cl = collectLabel
            let s = await Task.detached(priority: .userInitiated) { Screen(hits: hits, image: img, cats: cats, openLabel: ol, collectLabel: cl) }.value
            if let c = s.collectButton {
                unknownSince = nil
                // The card arrives blank and fills in: wait for its price, rarity and artwork, then a little
                // longer for the picture to finish fading in, so the saved picture is complete.
                if cardFirstSeen == nil { cardFirstSeen = now; cardLoadedAt = nil; questStatus = "Waiting for the reward card to load…"; return }
                let waited = now.timeIntervalSince(cardFirstSeen!)
                let textReady = s.rarity != nil && hits.contains { $0.low.hasPrefix("sell for") || $0.low.hasPrefix("sell") }
                let art = await Task.detached(priority: .userInitiated) { cardArtDetail(img) }.value
                let loaded = textReady && (art > 10 || waited > 4)
                if !loaded && waited < 8 { questStatus = "Waiting for the reward picture to load…"; return }
                if cardLoadedAt == nil { cardLoadedAt = now; return }
                if now.timeIntervalSince(cardLoadedAt!) < 0.6 || waited < 1.0 { return }
                if !loaded { note("The reward card didn't fully load after 8 s — collecting it anyway"); snapshot("card-slow") }
                cardFirstSeen = nil; cardLoadedAt = nil; rewardDropAt = .distantPast; dropBest = nil; dropPageSince = nil
                // Already acted on this card a moment ago: the game is still animating it away.
                let cardKey = squash(s.title ?? "") + "|" + squash(s.artist ?? "")
                if cardKey == lastCardKey, now.timeIntervalSince(lastCardAt) < 4 {
                    if now.timeIntervalSince(lastCardAt) > 1.5, lastCardRetries < 2 {
                        lastCardRetries += 1; lastCardAt = now
                        if lastCardSold, let sb = s.sellButton { await press(sb, in: win) } else { await press(c, in: win) }
                    }
                    return
                }
                // A card the bot may sell: look at its chip on 3 frames ≥ 0.4 s apart before deciding (the shiny glow
                // pulses, so one dim frame can look plain). Any frame that isn't clearly plain keeps the card.
                let mightSell = sellFullCatalogRewards && s.sellButton != nil
                    && ["common", "uncommon", "rare"].contains((s.rarity ?? "").lowercased())
                    && (fullCatalog.contains(squash(s.artist ?? "")) || currentQuest.map { fullCatalog.contains(squash($0.artist)) } == true
                        || ArtistBook.shared.nearFull(s.artist ?? "") || currentQuest.map { ArtistBook.shared.nearFull($0.artist) } == true)
                if mightSell {
                    let look: ShinyCheck = s.rarityHit.map { shinyCheck($0, in: img) } ?? .unsure
                    if look == .shiny, !isShinyKnown(s.title, artist: s.artist) { rememberShiny(s.title, artist: s.artist, where: "quest reward (sell check)") }
                    if look == .unsure { noteMaybeShiny(s.title, artist: s.artist) }
                    if sellLooks.key != cardKey { sellLooks = (cardKey, look == .normal ? 1 : -1, now); return }
                    if sellLooks.count >= 1 && sellLooks.count < 3 {
                        if now.timeIntervalSince(sellLooks.at) < 0.4 { return }
                        sellLooks = (cardKey, look == .normal ? sellLooks.count + 1 : -1, now)
                        if sellLooks.count < 3 && sellLooks.count > 0 { return }
                    }
                }
                lastCardKey = cardKey; lastCardAt = now; lastCardRetries = 0; lastCardSold = false
                if s.rarity == nil || s.title == nil { snapshot("card-unreadable") }
                recordReceived(s)
                let artistForShot = currentQuest?.artist
                let cardShiny: ShinyCheck = s.rarityHit.map { shinyCheck($0, in: img) } ?? .unsure
                if cardShiny == .shiny {
                    rememberShiny(s.title, artist: s.artist, where: "quest reward"); note("✨ Shiny reward: \(s.title ?? "?") — keeping it")
                    notify(.rare, "✨ Shiny received!", "\(s.title ?? "?") — \(s.artist ?? "?")")
                }
                // Quest rewards are kept — except, when switched on, a plain Common/Uncommon/Rare from an artist whose
                // catalog is complete: selling it keeps their quests going without a trip to the artist page.
                let cardArtist = squash(s.artist ?? artistForShot ?? "")
                if mightSell, sellLooks.key == cardKey, sellLooks.count < 0, cardShiny != .shiny {
                    note("Keeping \(s.title ?? "?") — its chip didn't look plain on every check (could be a shiny)")
                }
                let sellableRarity = ["common", "uncommon", "rare"].contains((s.rarity ?? "").lowercased()) && !isKept(s.rarity ?? "Epic")
                if sellFullCatalogRewards, !cardArtist.isEmpty, mightSell,
                   sellableRarity, cardShiny == .normal, sellLooks.key == cardKey, sellLooks.count >= 3,
                   !isShinyKnown(s.title, artist: s.artist), let sb = s.sellButton {
                    let v = s.sellValue ?? 0
                    note("Selling \(s.title ?? "?") — \(s.artist ?? "?") [\(s.rarity ?? "?")] for \(fmt(v)) coins (full catalog: keeps their quests going; chip checked plain on 3 frames)")
                    saveRewardShot(img, s, quest: artistForShot, sold: true)
                    lastCardSold = true; rewardSellAt = now
                    pendingRewardSale = (s.title, s.artist, s.rarity, v)
                    await press(sb, in: win)
                } else {
                    saveRewardShot(img, s, quest: artistForShot, sold: false)
                    // Kept a reward from an artist the bot made room for: one free spot fewer.
                    if let a = s.artist ?? artistForShot, let left = ArtistBook.shared.rewardKept(a) {
                        note(left == 0 ? "🧠 \(a)'s catalog is full again — the bot will make room when their next quest finishes"
                                       : "🧠 \(a) is now \(left) song\(left == 1 ? "" : "s") from a full catalog")
                    }
                    await press(c, in: win)
                }
                if currentQuest != nil {
                    switch qphase {
                    case .confirming, .afterMerge: finishQuest()
                    default: break
                    }
                }
                await settle(); return
            }
        }
        cardWaitUntil = nil; cardFirstSeen = nil; cardLoadedAt = nil

        // Soundmap got closed (iPhone home screen): reopen it through Search.
        if isHomeScreen(hits) || hits.contains(where: { $0.low == "soundmap" && $0.box.midY > 0.5 }) && hits.contains(where: { $0.low.contains("search") }) {
            unknownSince = nil
            questStatus = "Reopening Soundmap…"
            if now.timeIntervalSince(lastReopenTry) > 6 {
                lastReopenTry = now
                snapshot("home-screen")
                note("Soundmap was closed — reopening it")
                notify(.closed, "Soundmap was closed", "Reopening it now.")
                await borrowInput(win)
                defer { giveBack() }
                if let app = win.owningApplication.flatMap({ NSRunningApplication(processIdentifier: $0.processID) }) { app.activate() }
                try? await Task.sleep(for: .milliseconds(200))
                if let search = hits.first(where: { $0.low.hasSuffix("search") && $0.box.midY < 0.3 }) {
                    await press(search, in: win)
                } else {
                    pressKey(20, flags: .maskCommand)            // ⌘3 = Spotlight in iPhone Mirroring
                }
                try? await Task.sleep(for: .milliseconds(700))
                typeText("Soundmap")
                try? await Task.sleep(for: .milliseconds(600))
                pressKey(36)                                      // Return opens the top hit
                await settle()
            }
            return
        }

        // A song's detail card ("Request to trade"): swipe it down to close.
        if hits.contains(where: { $0.low == "request to trade" }) {
            unknownSince = nil
            note("Closing a song card")
            let f = win.frame
            let a = CGPoint(x: f.midX, y: f.minY + f.height * 0.3), b = CGPoint(x: f.midX, y: f.minY + f.height * 0.85)
            await borrowInput(win); await bringGameForward(win, force: true); drag(from: a, to: b); giveBack()
            await settle(); return
        }

        // iPhone Mirroring paused because the phone is in use: wait, then press Connect.
        if hits.contains(where: { $0.low.contains("iphone in use") || $0.low.contains("mirroring ended") }) {
            unknownSince = nil
            questStatus = "iPhone in use — waiting to reconnect"
            if now.timeIntervalSince(lastConnectTry) > 15, let c = hits.first(where: { $0.low == "connect" }) {
                lastConnectTry = now
                note("iPhone Mirroring paused — pressing Connect")
                notify(.closed, "iPhone Mirroring paused", "Your iPhone is in use — the bot will reconnect when it's locked.")
                await press(c, in: win)
            }
            return
        }

        // "Error — No track found" while claiming: that artist's whole catalog is collected; rewards can't be given.
        if hits.contains(where: { $0.low.contains("no track found") }), let ok = hits.first(where: { $0.low == "ok" }) {
            unknownSince = nil
            // The same popup read twice (before OK took effect) must not start a second job for another artist.
            let repeatPopup = sellJob != nil || now.timeIntervalSince(lastNoTrackAt) < 5
            lastNoTrackAt = now
            let artist = currentQuest?.artist
            if repeatPopup {
                // already handled — just close it
            } else if let a = artist, a != "Current quest", !a.isEmpty, sellFromCollection {
                fullCatalog.insert(squash(a)); ArtistBook.shared.catalogFull(a)
                QuestLog.add(["event": "catalog-full", "artist": a, "action": "sell 2"])
                note("\(a): full catalog collected (No track found) — selling 2 of their songs to keep the quest going")
                sellJob = SellJob(artist: a, questKey: currentQuest?.key)
                pickedRows = []
            } else if let a = artist, a != "Current quest", !a.isEmpty {
                completeArtists.insert(squash(a)); fullCatalog.insert(squash(a)); ArtistBook.shared.catalogFull(a)
                QuestLog.add(["event": "catalog-full", "artist": a, "action": "skip"])
                note("⚠︎ \(a): full catalog collected (No track found) — skipping their quests from now on")
            } else {
                note("⚠︎ No track found — that artist's catalog is complete")
            }
            if let q = currentQuest, sellJob == nil { claimTried[q.key] = now.addingTimeInterval(6 * 3600); triedAt[q.key] = now.addingTimeInterval(6 * 3600) }
            currentQuest = nil; claimingTrade = false; claimVisit = false; qphase = .navigate
            questTitle = ""; questAdded = 0; questNeeded = 0
            await press(ok, in: win); await settle(); return
        }

        // "Quest updated — changed on the server" popup: press OK, then re-read the (updated) quest straight away.
        if hits.contains(where: { $0.low.contains("quest updated") || $0.low.contains("changed on the server") }),
           let ok = hits.first(where: { $0.low == "ok" }) {
            unknownSince = nil
            note("Quest changed on the server — pressing OK and re-reading it")
            currentQuest = nil; claimingTrade = false; claimVisit = false; claimWaitStart = nil
            qphase = .navigate; questTitle = ""; questAdded = 0; questNeeded = 0
            leftDetailAt = .distantPast            // allow picking the updated quest up right away
            await press(ok, in: win); await settle(); return
        }

        // "Quest unavailable / no longer available" popup: press OK, leave the quest, don't retry it for a while.
        if hits.contains(where: { $0.low.contains("quest unavailable") || $0.low.contains("no longer available") }),
           let ok = hits.first(where: { $0.low == "ok" }) {
            unknownSince = nil
            let blockUntil = now.addingTimeInterval(30 * 60)
            if let q = currentQuest {
                claimTried[q.key] = blockUntil; triedAt[q.key] = blockUntil
                note("\(q.artist)'s quest is no longer available — pressing OK and skipping it for 30 min")
                currentQuest = nil; claimingTrade = false; qphase = .navigate
                questTitle = ""; questAdded = 0; questNeeded = 0
            } else {
                note("Quest no longer available — pressing OK")
            }
            leftDetailAt = now
            await press(ok, in: win); await settle(); return
        }

        // "Lucky quest! Here's a gem for you" → Continue (claims the gem).
        if hits.contains(where: { $0.low.contains("lucky quest") || $0.low.contains("gem for you") }),
           let c = hits.first(where: { $0.low == "continue" }) {
            unknownSince = nil
            luckyGems += 1
            note("💎 Lucky quest gem — claiming it (Continue)")
            await press(c, in: win); await settle(); return
        }

        // "Spin the wheel" (Shiny wheel): a reward that's yours to spin — wait, and tell the user once.
        if hits.contains(where: { $0.low.contains("spin the wheel") }) {
            unknownSince = nil
            questStatus = "Waiting — Spin the wheel is open for you"
            if now.timeIntervalSince(wheelNotified) > 600 {
                wheelNotified = now
                note("⚠︎ A Spin the wheel screen is open — waiting for you to spin or close it")
                notify(.stuck, "Spin the wheel is waiting", "Soundmap is showing a Shiny wheel. Spin or close it to let the bot continue.")
            }
            return
        }
        // Map event banner, e.g. "50% Trade Boost · 05:43:36 Left"
        if let b = hits.first(where: { $0.low.contains("boost") && $0.low.contains("left") }) {
            eventBanner = b.text.replacingOccurrences(of: "·", with: "–")
        }

        // Trader+ popup after tapping Re-roll: "You have unlimited quest re-rolls while super trader booster is active"
        // with a green Re-roll button — that button is what actually re-rolls the quest.
        if let p = Engine.unlimitedRerollPopup(hits) {
            unknownSince = nil
            if traderPlus && !rerollBlocked, let b = p.button {
                unlimitedPopupSince = nil
                if now.timeIntervalSince(lastPopupRerollAt) < 1.0 { questStatus = "Re-rolling…"; return }   // tapped; closing
                if !sawUnlimitedPopup { sawUnlimitedPopup = true; note("✓ Trader+ confirmed by Soundmap (unlimited quest re-rolls) — tapping Re-roll on its popup each time") }
                lastPopupRerollAt = now; lastRerollAt = now; rerollPopupStrikes = 0
                await press(b, in: win); await settle(); return
            }
            // Button not readable yet (popup still sliding in/out): wait for it rather than undo our own re-roll.
            if traderPlus && !rerollBlocked {
                if unlimitedPopupSince == nil { unlimitedPopupSince = now }
                if now.timeIntervalSince(unlimitedPopupSince!) < 3 { questStatus = "Re-rolling…"; return }
                snapshot("reroll-popup-no-button")
            }
            unlimitedPopupSince = nil
            // Trader+ is off in the bot: close it without re-rolling.
            note("Closing the re-roll popup (tapping just outside it)")
            let pt = outsidePopupPoint(hits, anchor: p.text)
            await tapAt(pt.x, pt.y, in: win)
            await settle(); return
        }
        // Re-roll popup ("You have 5 free re-rolls…"): never use a re-roll here — tap outside the box to close it.
        if let box = hits.first(where: { $0.low.contains("free re-roll") || $0.low.contains("re-rolls for all") || $0.low.contains("unlimited re-roll") }) {
            unknownSince = nil
            // Trader+ (Super Trader Boost) holders can still see this popup's text — Soundmap says to ignore the copy,
            // re-rolls stay unlimited. With Trader+ on: use the popup's own free Re-roll button if it has one (never
            // anything with a price, coins or a purchase), and only give up after it keeps blocking re-rolls.
            if traderPlus && !rerollBlocked && now.timeIntervalSince(lastRerollAt) < 6 {
                if rerollPopupStrikes == 0 && rerollPopupTaps == 0 { snapshot("reroll-popup-traderplus") }
                let paid = ["$", "£", "€", "buy", "get ", "subscribe", "upgrade", "boost", "trader", "premium", "pro", "coin", "gem", "price", "month", "week", "year"]
                let button = hits.first { h in
                    let q = squash(h.text)
                    return h.box.midY < box.box.midY && h.box.midY > box.box.midY - 0.35 && h.box.midY > 0.12
                        && (q == "reroll" || q == "rerollquest" || q == "usereroll" || q == "usefreereroll" || q == "confirm" || q == "yes")
                        && !paid.contains { h.low.contains($0) } && !h.text.contains(where: \.isNumber)
                }
                if let b = button, rerollPopupTaps < 3 {
                    rerollPopupTaps += 1
                    note("Re-roll popup: tapping “\(b.text)” (free re-roll with Trader+)")
                    lastRerollAt = now
                    await press(b, in: win); await settle(); return
                }
                rerollPopupStrikes += 1
                if rerollPopupStrikes >= 3 {
                    rerollBlocked = true
                    note("⚠︎ Re-roll keeps opening the free-re-rolls popup — Trader+ doesn't seem active on this account, so re-rolls are paused for this run")
                    notify(.stuck, "Re-rolls paused", "Soundmap keeps showing the free re-rolls popup. Check that Trader+ is active, then restart the bot.")
                }
            }
            // (Trader+ off: never use a re-roll here — just close it.)
            note("Closing the re-roll popup (tapping just outside it)")
            let pt = outsidePopupPoint(hits, anchor: box)
            await tapAt(pt.x, pt.y, in: win)
            await settle(); return
        }

        // Pages we never want: back out with the arrow.
        if let stray = strayPage(hits) {
            unknownSince = nil
            note("On the \(stray) — going back")
            let p = backArrowPoint(hits)
            await tapAt(p.x, p.y, in: win); await settle(); return
        }

        // Quest reward chest: free "Open drop" button (never "Open for <coins>").
        if let od = hits.first(where: { $0.low == "open drop" && $0.box.midY < 0.3 }) {
            unknownSince = nil
            if now.timeIntervalSince(rewardDropAt) < 2.5 { questStatus = "Opening reward…"; return }   // tapped; animating
            // Hold on the drop for 1 s first so the screen is complete before it's opened.
            if dropSeenAt == nil { dropSeenAt = now }
            if now.timeIntervalSince(dropSeenAt!) < 1.0 { questStatus = "Opening the reward in a moment…"; return }
            note("Opening the reward drop")
            questStatus = "Opening reward…"
            rewardDropAt = now; dropSeenAt = nil; dropPageSince = nil; dropBest = nil
            await press(od, in: win); await settle(); return
        }
        dropSeenAt = nil

        let v = await Task.detached(priority: .userInitiated) { QuestView(hits: hits, cats: cats, image: img) }.value
        // Drop opened: the quest page can show again for a moment before the reward card slides in.
        // Don't leave straight away (that skips the card and its picture): wait for the card, but stop waiting
        // once the quest page / list has sat there unchanged for 2.5 s (the game sometimes shows no card).
        if now.timeIntervalSince(rewardDropAt) < 8, v.kind == .detail || v.kind == .list || v.kind == .unknown,
           !hits.contains(where: { ["continue", "ok", "done", "claim"].contains($0.low) }) {
            unknownSince = nil
            if v.kind == .unknown {
                dropPageSince = nil
                // Keep the most detailed in-between frame: the song reveal, if the game shows one.
                let art = await Task.detached(priority: .userInitiated) { cardArtDetail(img) }.value
                if art > (dropBest?.art ?? 10) { dropBest = (img, hits, art) }
            } else if dropPageSince == nil { dropPageSince = now }
            if dropPageSince == nil || now.timeIntervalSince(dropPageSince!) < 2.5 {
                questStatus = "Waiting for the reward card…"
                return
            }
        }
        if rewardDropAt != .distantPast, now.timeIntervalSince(rewardDropAt) >= 2.5, dropPageSince != nil || now.timeIntervalSince(rewardDropAt) >= 8 {
            // The drop was opened but no Collect card came: keep the best frame we saw as the reward picture.
            if let b = dropBest {
                let ol = openLabel, cl = collectLabel
                let s = await Task.detached(priority: .userInitiated) { Screen(hits: b.hits, image: b.img, cats: cats, openLabel: ol, collectLabel: cl) }.value
                saveRewardShot(b.img, s, quest: currentQuest?.artist ?? lastQuestArtist, sold: false)
            }
            if dropShotsTaken < 2 {
                dropShotsTaken += 1
                if let b = dropBest { _ = Debug.snapshot(b.img, hits: b.hits, label: "drop-reveal") } else { snapshot("drop-no-card") }
            }
            dropBest = nil; dropPageSince = nil; rewardDropAt = .distantPast
        }
        if sellJob != nil, await sellJobTick(hits, v, img, win, now) { unknownSince = nil; return }
        if v.kind == .confirm, let sure = hits.first(where: { $0.low.contains("are you sure") }),
           hits.contains(where: { abs($0.box.midY - sure.box.midY) < 0.07 && ($0.low.contains("re-roll") || squash($0.text).contains("reroll")) && $0.box.midY > 0.2 }) {
            // "Are you sure you want to re-roll…?" — this is not a merge popup.
            unknownSince = nil
            let paid = ["$", "£", "€", "buy", "subscribe", "upgrade", "coin", "gem"]
            if traderPlus && !rerollBlocked && now.timeIntervalSince(lastRerollAt) < 6 && rerollPopupTaps < 3,
               let b = hits.first(where: { h in
                   let q = squash(h.text)
                   return h.box.midY < sure.box.midY && h.box.midY > 0.12 && ["reroll", "yes", "confirm", "letsgo"].contains(q)
                       && !paid.contains { h.low.contains($0) } && !h.text.contains(where: \.isNumber) }) {
                rerollPopupTaps += 1; lastRerollAt = now
                note("Confirming the re-roll (“\(b.text)”)")
                await press(b, in: win); await settle(); return
            }
            note("Closing a re-roll popup without re-rolling")
            let pt = outsidePopupPoint(hits, anchor: sure, preferAbove: true)
            await tapAt(pt.x, pt.y, in: win); await settle(); return
        }
        if v.kind == .confirm { unknownSince = nil; await onMergeConfirm(v, win, now); return }

        pickGoal(now)

        if NewOfferView.isNewOffer(hits) {
            unknownSince = nil
            let o = await Task.detached(priority: .userInitiated) { NewOfferView(hits: hits, cats: cats, image: img) }.value
            await onNewOffer(o, win, now, moved); return
        }
        if TradeView.isInbox(hits) {
            unknownSince = nil
            let t = await Task.detached(priority: .userInitiated) { TradeView(hits: hits, image: img, cats: cats) }.value
            await onInbox(t, hits, win, now); return
        }
        if MarketView.isMarket(hits) {
            unknownSince = nil; await onMarket(MarketView(hits: hits), hits, win, now); return
        }

        switch v.kind {
        case .map:
            unknownSince = nil
            await onMap(v, hits, win, now)
        case .list:
            unknownSince = nil
            if goal == .quests { await onQuestList(v, win, now, moved) } else { await leaveQuestList(v, win) }
        case .detail:
            unknownSince = nil
            rowTapAt = nil; rowTapRetries = 0
            if currentQuest == nil && goal == .quests && now.timeIntervalSince(leftDetailAt) > 2.5 {
                // Started (or landed) on a quest page: pick it up and carry on from here.
                let t = v.title ?? "this quest"
                // Right after a claim the old quest's title can still be on screen: wait until it settles.
                if pickupTitle != t { pickupTitle = t; pickupSince = now; questStatus = "Waiting for the next quest to load…"; return }
                if now.timeIntervalSince(pickupSince) < 0.8 { return }
                pickupTitle = nil
                // Soundmap often opens the same artist's next quest right after a claim: keep the artist and tier count.
                let banner = v.hits.first { $0.low.contains("can unlock now") }
                let bannerArtist = banner.flatMap { b in v.hits.first { $0.box.midY > b.box.midY && $0.box.midY < b.box.midY + 0.04 && abs($0.box.minX - b.box.minX) < 0.05 }?.text }
                let recent = now.timeIntervalSince(lastQuestFinishedAt) < 15
                var row = QuestRow(artist: bannerArtist ?? (recent ? (lastQuestArtist ?? "Current quest") : "Current quest"), requirement: t, hit: TextHit(text: t, box: .zero))
                if recent && (bannerArtist == nil || squash(bannerArtist!) == squash(lastQuestArtist ?? "")) { row.moreToTier = lastQuestMore }
                currentQuest = row
                questNeeds = v.required
                rerolls = 0
                qphase = v.openButton != nil ? .filling(taps: v.required ?? 0, scrolls: 0) : .filling(taps: 0, scrolls: 0)
                note("Picking up the quest already open: \(t)\(currentQuest!.artist != "Current quest" ? " (\(currentQuest!.artist)\(currentQuest!.moreToTier.map { ", \($0) to next tier" } ?? ""))" : "")")
            }
            if currentQuest != nil { await onQuestDetail(v, win, now, moved) } else { await goBack(v, win) }
        default:
            if let b = hits.first(where: { $0.low == "continue" && $0.box.midY < 0.3 })
                ?? { if case .afterMerge = qphase { return hits.first(where: { ["done", "claim", "ok", "close", "next", "nice", "awesome", "got it", "great"].contains($0.low) }) }; return nil }() {
                note("Tapping “\(b.text)” on the reward screen")
                await press(b, in: win); await settle(); return
            }
            if now.timeIntervalSince(lastSellAt) < 6,
               let b = hits.first(where: { ["sell", "confirm", "yes"].contains($0.low) && $0.box.midY > 0.15 && $0.box.midY < 0.85 }) {
                note("Confirming the sale"); await press(b, in: win); await settle(); return
            }
            if let ok = hits.first(where: { $0.low == "ok" && $0.box.midY > 0.2 && $0.box.midY < 0.8 }) {
                note("Pressing OK on a popup"); await press(ok, in: win); await settle(); return
            }
            if unknownSince == nil { unknownSince = now; recoverStep = 0; snapshot("unknown-screen") }
            questStatus = "Waiting for a screen I know…"
            // Give reward animations a moment; otherwise back out quickly.
            let patience: Double = { switch qphase { case .afterMerge, .confirming: return 5; default: return 1.5 } }()
            if now.timeIntervalSince(unknownSince!) > patience { await recover(hits, win, now) }
        }
    }

    // MARK: scheduling

    /// Between quests, go check the inbox / post an offer when they're due.
    private func pickGoal(_ now: Date) {
        guard currentQuest == nil, offerStage == 0, goal == .quests else { return }
        // Only the Dashboard controls decide when: "Check inbox every N min" and "Post offers every N min".
        // A shortcut can ask for one visit now, even when that control is off.
        let inboxDue = (inboxOn || forceInbox) && now >= nextInbox
        let marketDue = (listOn || forceMarket) && now >= nextList
        if inboxDue && marketDue { goal = nextList <= nextInbox ? .market : .inbox }   // whichever has waited longer
        else if marketDue { goal = .market }
        else if inboxDue { goal = .inbox }
        if goal == .inbox { forceInbox = false }
        if goal == .market { forceMarket = false }
    }

    private func finishGoal(_ now: Date) {
        goal = .quests
        pickGoal(now)
    }

    private func onMap(_ v: QuestView, _ hits: [TextHit], _ win: SCWindow, _ now: Date) async {
        if case .afterMerge = qphase { finishQuest() }
        listLeaving = 0
        switch goal {
        case .inbox:
            questStatus = "Checking trade offers…"
            if let t = tabButton("inbox", hits) {
                // Twice, to be sure it opened (a second tap on the open tab does no harm).
                await press(t, in: win)
                try? await Task.sleep(for: .milliseconds(600))
                await press(t, in: win); await settle()
                inboxEnteredAt = Date(); inboxStep = 0; inboxSeenSig = ""; inboxButtonScrolls = 0
            }
        case .market:
            questStatus = "Checking your market offers…"
            if let t = tabButton("trade", hits) { await press(t, in: win); await settle() }
        case .quests:
            if case .roundWait(let until) = qphase, now < until {
                questStatus = "All quests checked — next look at \(clock(until))"; return
            }
            if let q = v.questButton {
                questStatus = "Opening quests…"
                await press(q, in: win); await settle()
            }
        }
    }

    /// Unknown screen: tap the top-left back arrow until a known screen shows up
    /// (with the Map tab, a tap outside popups and Esc as occasional alternatives).
    private func recover(_ hits: [TextHit], _ win: SCWindow, _ now: Date) async {
        guard now.timeIntervalSince(lastRecover) > 0.8 else { return }
        lastRecover = now
        recoverStep += 1
        questStatus = "Finding my way back… (try \(recoverStep))"
        if let m = tabButton("map", hits) { note("Recovering: tapping Map"); await press(m, in: win); await settle(); return }
        // Lost for a long time: stop guessing and let you look (guessed taps on an unknown screen can land on a buy button).
        if recoverStep >= 12, !paused {
            snapshot("still-lost"); Blackbox.save(label: "lost")
            paused = true; pausedAt = now
            note("⏸ Paused: I couldn't get back to a screen I know after 12 tries. Go back to the map in the game, then press Resume.")
            notify(.stuck, "Soundmap Stat Tools paused", "It couldn't find its way back to a known screen. Go to the map, then resume.")
            recoverStep = 0; return
        }
        switch recoverStep % 4 {
        case 3: note("Recovering: pressing Esc"); dismiss(win)
        default:
            let p = backArrowPoint(hits)
            note("Recovering: tapping the back arrow")
            await tapAt(p.x, p.y, in: win)
        }
        await settle()
        if recoverStep == 6 { snapshot("still-lost") }
    }

    private func goToMap(_ hits: [TextHit], _ win: SCWindow) async {
        if let m = tabButton("map", hits) { await press(m, in: win); await settle() }
    }

    // MARK: inbox trades

    func unfairReason(_ t: TradeView) -> String? {
        for (title, sc) in zip(t.theirTitles, t.theirShiny) where sc == .shiny { rememberShiny(title, where: "their side of a trade") }
        for (title, sc) in zip(t.myTitles, t.myShiny) where sc == .shiny { rememberShiny(title, where: "your side of a trade") }
        var why = t.unfairReason(cats: cats)
        if let known = t.myTitles.first(where: { isShinyKnown($0) }) { why = "you'd give away \(known), which is a shiny" }
        if let w = why, w.contains("shiny"), protectedOffers.insert(t.signature).inserted { shiniesProtected += 1 }
        return why
    }

    private func onInbox(_ t: TradeView, _ hits: [TextHit], _ win: SCWindow, _ now: Date) async {
        guard goal == .inbox else { await goToMap(hits, win); return }
        let doneHere = {
            self.nextInbox = now.addingTimeInterval(Double(self.inboxEvery) * 60)
            Store.set(now.timeIntervalSince1970, "lastInboxAt")
            self.finishGoal(now)
        }
        // Completed-trade view ("You traded the following songs with X"): count it once.
        if let done = hits.first(where: { $0.low.hasPrefix("you traded the following") }) {
            let name = hits.first { $0.box.midY < done.box.midY && $0.box.midY > done.box.midY - 0.05 }?.text
                .trimmingCharacters(in: CharacterSet(charactersIn: ": ")) ?? "someone"
            let key = "done|" + name + "|" + hits.filter { match($0.text, in: cats.rarities) == nil }.prefix(8).map(\.text).joined()
            if !tradeRecorded.contains(key) { tradeRecorded.insert(key); tradesDone += 1; lifeTrades += 1; if !traders.contains(name) && name != "someone" { XPTracker.shared.add(XP.newTrader, "Trades", "New trader") }; traders.insert(name); note("✓ Trade completed with \(name)"); publishWidget(force: true); notify(.trades, "🤝 Trade completed", "With \(name)") }
        }
        // Trade requests take a few seconds to load after a refresh.
        if now.timeIntervalSince(inboxRefreshAt) < 3 { questStatus = "Waiting for trade requests to load…"; return }
        // Nothing is tapped until the inbox has held still: the same offer (and buttons) in two looks 1.2 s apart.
        // A list that's still loading or refreshing can move a button under the tap — that's how a wrong Decline happens.
        let buttons: [CGPoint?] = [t.accept, t.decline, t.confirm].map { $0.map { CGPoint(x: $0.box.midX, y: $0.box.midY) } }
        let samePlaces = buttons.count == inboxSeenButtons.count && zip(buttons, inboxSeenButtons).allSatisfy { a, b in
            switch (a, b) {
            case (nil, nil): return true
            case let (p?, q?): return abs(p.x - q.x) < 0.012 && abs(p.y - q.y) < 0.012
            default: return false
            }
        }
        if t.signature != inboxSeenSig || !samePlaces {
            inboxSeenSig = t.signature; inboxSeenButtons = buttons; inboxSeenSince = now
            questStatus = "Reading trade offers…"; return
        }
        if now.timeIntervalSince(inboxSeenSince) < 1.2 { return }
        guard let from = t.from else {
            if inboxStep == 0, let a = hits.first(where: { $0.low == "active" && $0.box.midY > 0.8 }) {
                inboxStep = 1; await press(a, in: win); await settle(); return          // make sure we're on Active
            }
            if inboxStep <= 2 {
                // Trade requests can be slow to appear in the game: pull down to refresh (twice if needed).
                inboxStep += 1
                await pullToRefresh(hits, win)
                inboxRefreshAt = Date(); inboxSeenSig = ""; questStatus = "Refreshing trade requests…"; return
            }
            // Give it at least 8 s in the inbox before deciding it's empty.
            if now.timeIntervalSince(inboxEnteredAt) < 8 { questStatus = "Waiting for trade requests to load…"; return }
            note("Inbox: no open trade offers.")
            inboxStep = 0
            doneHere(); await goToMap(hits, win); return
        }
        inboxStep = 0
        let sig = t.signature
        if tradeDone.contains(sig) {            // already handled but still showing: move on
            doneHere(); await goToMap(hits, win); return
        }
        let desc = "\(from)'s offer: their \(t.theirs.joined(separator: "+"))\(t.theirTip > 0 ? " + \(fmt(t.theirTip)) coins" : "") for your \(t.mine.isEmpty ? "nothing" : t.mine.joined(separator: "+"))"
        let why = unfairReason(t)
        questStatus = "Trading with \(from)…"

        if let a = t.accept {
            if why == nil {
                guard let fresh = await steadyTradeButton(\.accept, a, t, win) else { return }
                note("🤝 Accepting \(desc)")
                await press(fresh, in: win); recordTrade(t)
                tradeTried[sig] = now
            } else if declineUnfair, !t.theirs.isEmpty, why != "I can't read what they're offering", !(why ?? "").hasPrefix("not sure"), let d = t.decline {
                guard let fresh = await steadyTradeButton(\.decline, d, t, win) else { return }
                note("Declining \(desc) — \(why!)")
                await press(fresh, in: win); tradeDone.insert(sig)
            } else {
                note("Leaving \(desc) — \(why!)")
                tradeDone.insert(sig); doneHere(); await goToMap(hits, win); return
            }
            await settle(); return
        }
        if let c = t.confirm {
            if why == nil {
                guard let fresh = await steadyTradeButton(\.confirm, c, t, win) else { return }
                note("🤝 Confirming \(desc)")
                await press(fresh, in: win); recordTrade(t); tradeDone.insert(sig)
            } else {
                note("Not confirming \(desc) — \(why!)")
                tradeDone.insert(sig); doneHere(); await goToMap(hits, win); return
            }
            await settle(); return
        }
        if let tried = tradeTried[sig] {
            if now.timeIntervalSince(tried) < 6 { return }          // waiting for Accept/Confirm to show up
            note("Couldn't finish \(desc) — leaving it.")
            tradeDone.insert(sig); doneHere(); await goToMap(hits, win); return
        }
        if why == nil, let hs = t.handshake {
            // Same check as the buttons: the 🤝 must be in the same place on a fresh look of the same offer.
            guard let (fresh, _) = await freshTrade(win), fresh.signature == t.signature, let hs2 = fresh.handshake,
                  hypot(hs2.x - hs.x, hs2.y - hs.y) < 0.012 else {
                Debug.log("inbox moved before the 🤝 tap — not tapping"); inboxSeenSig = ""; return
            }
            note("🤝 Starting \(desc)")
            tradeTried[sig] = now
            await tapAt(hs2.x, hs2.y, in: win); await settle(); return
        }
        // No buttons on screen: leave it (the bot doesn't scroll down in the inbox).
        inboxButtonScrolls = 0
        note("Leaving \(desc)\(why.map { " — \($0)" } ?? "")")
        tradeDone.insert(sig); doneHere(); await goToMap(hits, win)
    }

    /// A fresh look at the inbox, read as a trade.
    private func freshTrade(_ win: SCWindow) async -> (TradeView, [TextHit])? {
        guard let pair = try? await grab() else { return nil }
        let (_, img) = pair
        let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img)) ?? [] }.value
        lastFrame = (img, hits)
        let cats = self.cats
        let t = await Task.detached(priority: .userInitiated) { TradeView(hits: hits, image: img, cats: cats) }.value
        return (t, hits)
    }

    /// Right before tapping Accept, Decline or Confirm: looks again and returns the button only if it's the same
    /// offer with the same button in the same place (within about 1% of the screen). Anything else — the list
    /// refreshed, scrolled, or a different offer slid up — and nothing is tapped this time.
    private func steadyTradeButton(_ which: KeyPath<TradeView, TextHit?>, _ was: TextHit, _ t: TradeView, _ win: SCWindow) async -> TextHit? {
        guard Date().timeIntervalSince(inboxRefreshAt) > 3 else { return nil }
        guard let (fresh, _) = await freshTrade(win), fresh.signature == t.signature, let b = fresh[keyPath: which],
              b.low == was.low, abs(b.box.midX - was.box.midX) < 0.012, abs(b.box.midY - was.box.midY) < 0.012 else {
            Debug.log("inbox moved before tapping \(was.text) — not tapping, reading again")
            inboxSeenSig = ""
            return nil
        }
        return b
    }

    /// Pull-to-refresh in the inbox: a slow drag down from just under the Active/All tabs, started on a spot with
    /// no button under it (so it can't press Accept, Decline or a 🤝 by mistake).
    private func pullToRefresh(_ hits: [TextHit], _ win: SCWindow) async {
        let tabsY = hits.first(where: { ["active", "all"].contains($0.low) && $0.box.midY > 0.75 })?.box.midY ?? 0.85
        let buttons = hits.filter { ["accept", "decline", "confirm", "counter", "trade"].contains($0.low) || $0.text.contains("🤝") }
        // Vision coords (y up). Try the middle, then the edges, and use the first spot well clear of any button.
        let startY = tabsY - 0.06
        let candidates: [CGFloat] = [0.5, 0.12, 0.88]
        guard let sx = candidates.first(where: { x in !buttons.contains { abs($0.box.midY - startY) < 0.07 && abs($0.box.midX - x) < 0.2 } }) else {
            Debug.log("no button-free spot to pull from — refresh skipped"); return
        }
        let f = win.frame
        let from = CGPoint(x: f.minX + sx * f.width, y: f.minY + (1 - startY) * f.height)
        let to = CGPoint(x: from.x, y: from.y + f.height * 0.35)
        await borrowInput(win)
        guard running else { return }
        await bringGameForward(win, force: true)
        let src = CGEventSource(stateID: .hidSystemState)
        func post(_ t: CGEventType, _ p: CGPoint) {
            lastSyntheticAt = Date()
            CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        post(.mouseMoved, from); try? await Task.sleep(for: .milliseconds(40))
        post(.leftMouseDown, from); try? await Task.sleep(for: .milliseconds(80))
        for i in 1...20 {
            let k = CGFloat(i) / 20
            post(.leftMouseDragged, CGPoint(x: from.x, y: from.y + (to.y - from.y) * k))
            try? await Task.sleep(for: .milliseconds(18))
        }
        try? await Task.sleep(for: .milliseconds(300))      // hold past the refresh point, then let go
        post(.leftMouseUp, to)
        giveBack()
        lastScrollAt = Date()
    }

    private func recordTrade(_ t: TradeView) {
        let sig = t.signature
        guard !tradeRecorded.contains(sig) else { return }
        tradeRecorded.insert(sig)
        tradesDone += 1; lifeTrades += 1
        inventoryChangedAt = Date()
        publishWidget(force: true)
        notify(.trades, "🤝 Trade with \(t.from ?? "someone")", "Their \(t.theirs.joined(separator: "+")) for your \(t.mine.isEmpty ? "nothing" : t.mine.joined(separator: "+"))")
        if let f = t.from {
            if !traders.contains(f) { XPTracker.shared.add(XP.newTrader, "Trades", "New trader") }
            traders.insert(f)
        }
    }

    // MARK: market offers

    private func onMarket(_ m: MarketView, _ hits: [TextHit], _ win: SCWindow, _ now: Date) async {
        guard goal == .market else {
            if goal == .inbox, let t = tabButton("inbox", hits) { await press(t, in: win); await settle() }
            else { await goToMap(hits, win) }
            return
        }
        if offerStage == 2 {                   // came back after submitting
            offerStage = 0
            offersPosted += 1; lifeOffers += 1
            offersThisVisit += 1
            publishWidget(force: true)
            note("✓ Offer posted (\(offersThisVisit)/\(offersPerVisit) this visit)\(m.yours.map { " — \($0) open" } ?? "")")
            if offersThisVisit >= offersPerVisit {
                offersThisVisit = 0
                nextList = now.addingTimeInterval(Double(listEvery) * 60); Store.set(now.timeIntervalSince1970, "lastListAt")
                finishGoal(now); await goToMap(hits, win); return
            }
        }
        if let y = m.yours, y >= keepOpen {
            note("Market: you have \(y) offers open (max \(keepOpen)).")
            offersThisVisit = 0
            nextList = now.addingTimeInterval(Double(listEvery) * 60); Store.set(now.timeIntervalSince1970, "lastListAt")
            finishGoal(now); await goToMap(hits, win); return
        }
        guard let n = m.newOffer else {
            note("Market: couldn't find the New Offer button.")
            nextList = now.addingTimeInterval(Double(listEvery) * 60); Store.set(now.timeIntervalSince1970, "lastListAt")
            finishGoal(now); await goToMap(hits, win); return
        }
        questStatus = "Posting offer \(offersThisVisit + 1) of \(offersPerVisit)…"
        offerStage = 1; offerTaps = 0; offerScrolls = 0; offerFixes = 0
        offerOpenedAt = now; offerTapAt = .distantPast
        await press(n, in: win); await settle()
    }

    private func onNewOffer(_ o: NewOfferView, _ win: SCWindow, _ now: Date, _ moved: Bool?) async {
        func leave(_ why: String?) async {
            if let why { note("Market: \(why)") }
            offerStage = 0; offersThisVisit = 0
            nextList = now.addingTimeInterval(Double(listEvery) * 60); Store.set(now.timeIntervalSince1970, "lastListAt")
            finishGoal(now)
            await tapAt(0.05, o.title?.box.midY ?? 0.92, in: win)     // the ⌄ next to "New Offer"
            await settle()
        }
        guard goal == .market, offerStage > 0 else { await leave(nil); return }

        if offerStage == 2 {                   // submitted but still here
            if let s = offerSubmittedAt, now.timeIntervalSince(s) > 8 { await leave("the offer didn't go through.") }
            else { questStatus = "Waiting for the offer to post…" }
            return
        }
        questStatus = "Posting offer \(offersThisVisit + 1) of \(offersPerVisit)…"
        let sinceTap = now.timeIntervalSince(offerTapAt)
        // Wrong songs in the offer (a tap landed on the wrong row, or one was left from before): take them out
        // with their ✕, bottom first, instead of giving up on the visit.
        let wrong = o.selectedChips.enumerated().filter { !listRarities.contains($0.element.rarity) || isKept($0.element.rarity) }
        let extra = o.selectedChips.count - wrong.count > 1
        if !wrong.isEmpty || extra {
            if sinceTap < 1.5 { return }                     // the last ✕ is still being handled
            if offerFixes >= 4 {
                snapshot("offer-unexpected")
                await leave("couldn't take the extra songs out of the offer (\(o.selected.joined(separator: ", "))) — not submitting; trying again shortly.")
                nextList = now.addingTimeInterval(30)
                return
            }
            let chip = wrong.last?.element ?? o.selectedChips.last!
            offerFixes += 1
            note("Offer has \(o.selected.count) songs (\(o.selected.joined(separator: ", "))) — removing the \(chip.rarity)")
            offerTapAt = now
            await tapAt(0.856, chip.y + 0.026, in: win); await settle(); return
        }
        if o.selected.count == 1, let s = o.submit {
            if sinceTap < 0.8 { return }                     // let the added song settle in first
            note("Posting offer: \(offerSongName)")
            offerStage = 2; offerSubmittedAt = now
            await press(s, in: win); await settle(); return
        }
        if offerTaps >= 1 && !o.selectionKnown, let s = o.submit {
            // Added one song while scrolled down, so the offer area isn't visible. Give the game time to add it,
            // then submit without scrolling back up.
            if sinceTap < 1.5 { return }
            note("Posting offer: \(offerSongName)")
            offerStage = 2; offerSubmittedAt = now
            await press(s, in: win); await settle(); return
        }
        // Tapped + but nothing is in the offer yet: wait for the game before tapping again.
        if offerTaps > 0 && o.selected.isEmpty && sinceTap < 2.5 { questStatus = "Adding the song…"; return }
        if offerTaps >= 3 { await leave("adding a song to the offer didn't work."); return }
        if let row = o.rows.first(where: { listRarities.contains($0.rarity) && usable($0) }) {
            offerSongName = "\(row.title) — \(row.artist) [\(row.rarity)]"
            offerTaps += 1; offerTapAt = now
            await tapAt(0.885, row.tapY, in: win); await settle(); return
        }
        // Your songs may still be loading: give the list a few seconds before deciding there's nothing to post.
        if o.rows.isEmpty && offerScrolls == 0 && now.timeIntervalSince(offerOpenedAt) < 4 {
            questStatus = "Waiting for your songs to load…"; return
        }
        if offerScrolls >= 8 || (offerScrolls > 0 && moved == false) {
            await leave("no \(listRarities.sorted().joined(separator: "/")) songs to put up (shinies are never posted)."); return
        }
        offerScrolls += 1
        await scroll(win, down: true); await settle()
    }

    // MARK: quests

    private func onMergeConfirm(_ v: QuestView, _ win: SCWindow, _ now: Date) async {
        // Just got "No track found": the artist's catalog is complete — close this popup instead of merging.
        if now.timeIntervalSince(lastNoTrackAt) < 12 {
            note("Closing the merge popup — this artist's catalog is complete")
            qphase = .navigate
            let pt = outsidePopupPoint(v.hits, anchor: v.hits.first { $0.low.contains("are you sure") }, preferAbove: true)
            await tapAt(pt.x, pt.y, in: win); await settle(); return
        }
        guard let go = v.letsGo else { return }
        let n = v.confirmCount
        let artist = currentQuest?.artist ?? "this quest"

        // Already tapped Let's Go: give it a moment, then tap again if the popup is still there.
        if case .afterMerge(let since) = qphase {
            if now.timeIntervalSince(since) < 1.5 { questStatus = "Merging…"; return }
            if letsGoTaps >= 4 {
                note("⚠︎ Let's Go didn't respond after 4 taps — leaving the popup open")
                snapshot("letsgo-not-responding"); qphase = .navigate; currentQuest = nil; letsGoTaps = 0
                return
            }
            letsGoTaps += 1
            note("Let's Go didn't register — tapping it again (\(letsGoTaps + 1))")
            await press(go, in: win); qphase = .afterMerge(since: now); await settle(); return
        }

        // Only close it when we know the quest and the song count clearly doesn't match.
        if case .confirming = qphase, let need = questNeeds, !claimingTrade, let c = n, c != need, let q = currentQuest {
            note("⚠︎ Popup wants to merge \(c) songs but the quest needs \(need) — closing it without merging.")
            snapshot("merge-count-mismatch")
            refusedPopupAt = now
            abandon(q, "the merge count didn't match")
            let pt = outsidePopupPoint(v.hits, anchor: v.hits.first { $0.low.contains("are you sure") }, preferAbove: true)
            await tapAt(pt.x, pt.y, in: win); await settle(); return
        }

        // We just refused this popup: keep closing it, never merge it.
        if now.timeIntervalSince(refusedPopupAt) < 10 {
            refusedCloseTries += 1
            questStatus = "Closing a popup it shouldn't merge…"
            if refusedCloseTries > 3 { let p = backArrowPoint(v.hits); await tapAt(p.x, p.y, in: win); await settle(); return }
            let pt = outsidePopupPoint(v.hits, anchor: v.hits.first { $0.low.contains("are you sure") }, preferAbove: refusedCloseTries % 2 == 1)
            await tapAt(pt.x, pt.y, in: win); await settle(); return
        }
        refusedCloseTries = 0
        // A popup with no quest behind it is only claimed right after Start (it was open before the bot ran).
        if currentQuest == nil, let started = runStartedAt, now.timeIntervalSince(started) > 20 {
            note("Closing a merge popup the bot didn't open")
            let pt = outsidePopupPoint(v.hits, anchor: v.hits.first { $0.low.contains("are you sure") }, preferAbove: true)
            await tapAt(pt.x, pt.y, in: win); await settle(); return
        }
        // Otherwise claim it — including popups opened before the bot started.
        if currentQuest == nil {
            currentQuest = QuestRow(artist: v.hits.first { $0.box.midY < 0.6 && $0.box.midY > 0.3 && $0.text.count > 1 && $0.low != "let's go!" && !$0.low.contains("let") }?.text ?? "Current quest",
                                    requirement: "Merge \(n.map(String.init) ?? "?") songs", hit: go)
            questNeeds = n
        }
        note(claimingTrade ? "Confirming the quest reward" : "Merging \(n.map(String.init) ?? "") songs for \(currentQuest?.artist ?? artist)…")
        questStatus = "Merging…"
        letsGoTaps = 0
        await press(go, in: win)
        qphase = .afterMerge(since: now)
        await settle()
    }

    /// Only the two special quests at the top of the list are avoided (the word "radiant" under an
    /// artist, e.g. "… more songs to radiant", is just a tier name and doesn't count).
    private func isIgnored(_ q: QuestRow) -> Bool {
        let a = squash(q.artist), r = q.requirement.lowercased()
        return a.contains("radiantartistquest") || a.contains("weeklyshinyquest")
            || r.hasPrefix("evolve shiny") || r.hasPrefix("select a shiny")
    }

    private func onQuestList(_ v: QuestView, _ win: SCWindow, _ now: Date, _ moved: Bool?) async {
        // Just tapped "Claim" on a card: give the reward a moment to come up before counting the quest as done.
        if case .afterMerge(let since) = qphase, claimingTrade, currentQuest?.claimButton != nil, now.timeIntervalSince(since) < 3 {
            questStatus = "Claiming…"; return
        }
        if case .afterMerge = qphase { finishQuest() }
        if case .roundWait(let until) = qphase {
            if now < until { await leaveQuestList(v, win); return }        // idle on the map, not here
            qphase = .navigate
        }
        // Just tapped a quest: the page takes a moment to open — don't move on to another quest meanwhile.
        if let tappedAt = rowTapAt, let q = currentQuest {
            let waited = now.timeIntervalSince(tappedAt)
            if waited < 2.5 { questStatus = "Opening \(q.artist)…"; return }
            if rowTapRetries < 1, let row = v.quests.first(where: { $0.key == q.key }) {
                rowTapRetries += 1; rowTapAt = now
                note("\(q.artist)'s quest didn't open — tapping its › arrow")
                await tapAt(0.87, row.hit.box.midY, in: win); await settle(); return
            }
            note("\(q.artist)'s quest wouldn't open — moving on")
            if q.kind == "acquire" { acquireNoOpen += 1 }
            rowTapAt = nil; rowTapRetries = 0
            claimTried[q.key] = now; triedAt[q.key] = now
            currentQuest = nil; claimVisit = false; qphase = .navigate
        }
        if case .filling = qphase { qphase = .navigate }
        if case .confirming = qphase { qphase = .navigate }
        listLeaving = 0
        // Just scrolled: the list keeps gliding for a moment — tapping now can miss the quest.
        if now.timeIntervalSince(lastScrollAt) < 0.5 { return }

        // Which quests to open: merge quests, and (with Trader+) trade quests that need too many people.
        func wanted(_ q: QuestRow) -> Bool {
            if isIgnored(q) { return false }
            if completeArtists.contains(squash(q.artist)) { return false }
            if q.kind == "merge" { return true }
            if q.kind == "trade" { return traderPlus && !rerollBlocked && !goodTrade(q.requirement) }
            // Trader+: Acquire quests only finish with lucky pulls — re-roll them into trades instead (if they open).
            if q.kind == "acquire" { return traderPlus && !rerollBlocked && q.openable && acquireNoOpen < 2 }
            return false
        }
        for q in v.quests where q.kind == "trade" {
            if q.ready { keptTrades.remove(q.key) } else if goodTrade(q.requirement) { keptTrades.insert(q.key) }
        }
        tradeQuestsOpen = keptTrades.count
        for q in v.quests where !wanted(q) && due(q.key, now) {
            triedAt[q.key] = now
            let why = isIgnored(q) ? "special Radiant / Weekly Shiny quest"
                : q.kind == "acquire" ? "completes when you pull shiny/Epic/Radiant songs — claimed once it shows ✓"
                : q.kind == "trade" ? "trade quest — your trades count toward it" : "not a quest type I handle"
            let group = isIgnored(q) ? "special" : q.kind == "acquire" ? "acquire" : q.kind == "trade" ? "trade" : "other"
            passSkips[group, default: []].insert(q.key)
            if group == "other", passOddExamples.count < 2, !passOddExamples.contains(q.requirement) { passOddExamples.append("\(q.artist): \(q.requirement)") }
            _ = why
        }
        readyQuestsSeen = v.quests.filter { $0.ready && !isIgnored($0) }.count
        passSeen.formUnion(v.quests.map(\.key))
        // Finished quests (green ✓) first: open them and claim the reward.
        // (The quest just finished can still show ✓ for a moment while the list refreshes — skip it for 30 s.)
        if let q = v.quests.first(where: { $0.ready && !isIgnored($0) && !completeArtists.contains(squash($0.artist))
                                           && (falseReady[$0.key].map { now.timeIntervalSince($0) > 1800 } ?? true)
                                           && !(($0.key == lastFinishedKey || squash($0.artist) == squash(lastQuestArtist ?? "")) && now.timeIntervalSince(lastQuestFinishedAt) < 30)
                                           && (claimTried[$0.key].map { now.timeIntervalSince($0) > 60 } ?? true) }) {
            claimTried[q.key] = now
            currentQuest = q
            questNeeds = firstNumber(q.requirement)
            rerolls = 0; listStale = 0
            note("✓ \(q.artist)'s quest is finished — claiming the reward")
            claimVisit = true; claimWaitStart = nil
            questTitle = "\(q.artist) — claiming reward"; questAdded = 0; questNeeded = 0
            questStatus = "Claiming \(q.artist)…"
            rowTapAt = now; rowTapRetries = 0
            if let c = q.claimButton {
                // "Claim" on the card: the reward comes straight up, no quest page in between.
                note("\(q.artist): tapping Claim on the quest card")
                claimVisit = false; claimingTrade = true
                await press(c, in: win)
                qphase = .afterMerge(since: now)
                await settle(); return
            }
            await press(q.hit, in: win)
            qphase = .filling(taps: 0, scrolls: 0)
            await settle(); return
        }
        // (No separate sweep for ✓ quests: any ✓ on screen is claimed above as the bot works down the list.)
        if now.timeIntervalSince(passSummaryAt) > 600 { logPassSummary(now) }
        let candidates = v.quests.filter { wanted($0) && due($0.key, now) }
        if let q = candidates.min(by: { questCost($0) < questCost($1) }) {
            currentQuest = q
            questNeeds = firstNumber(q.requirement)
            rerolls = 0
            listStale = 0
            note("Trying \(q.artist): \(q.requirement)")
            questTitle = "\(q.artist) — \(q.requirement)"; questAdded = 0; questNeeded = questNeeds ?? 0
            questStatus = "Checking \(q.artist)…"
            rowTapAt = now; rowTapRetries = 0
            await press(q.hit, in: win)
            qphase = .filling(taps: 0, scrolls: 0)
            await settle(); return
        }

        if now < listWaitUntil { questStatus = "Waiting for more quests to load…"; return }
        if moved == false || v.signature == lastListSignature { listStale += 1 } else { listStale = 0 }
        lastListSignature = v.signature
        // The list didn't move. Before deciding this is the bottom: give the game time to load more quests
        // (compared again after the wait), then try a drag instead of the scroll wheel. A third still list ends the pass.
        if listStale == 1 { listWaitUntil = now.addingTimeInterval(2.5); questStatus = "Waiting for more quests to load…"; return }
        if listStale >= 3 {
            let constant = questRetryMin == 0
            let until = now.addingTimeInterval(constant ? 2 : Double(questRetryMin) * 60)
            logPassSummary(now)
            let noSongs = skipKind.values.filter { $0 == "nosongs" }.count
            rememberedQuests = triedAt.filter { now.timeIntervalSince($0.value) < 6 * 3600 }.count
            let seen = passSeen.count
            if constant {
                note("Went through all \(seen) quests on the list — starting again from the top (re-check: constant).")
            } else {
                note("Checked all \(seen) quests on the list — nothing doable right now (\(noSongs) need songs you don't have yet; they're re-tried when a new song arrives). Next look at \(clock(until)).")
            }
            qphase = .roundWait(until: until)
            listStale = 0; passSeen = []; passStartedAt = now
            await leaveQuestList(v, win); return
        }
        questStatus = "Looking for a quest I can do… (\(passSeen.count) quests looked at)"
        scrollCheck = (v.hits, true)
        if listStale == 2 { await dragScroll(win, down: true) } else { await scroll(win, down: true, ticks: 11) }
        await settle()
    }

    /// Quest list → map: scroll to the top, then tap the back arrow above the first card.
    private func leaveQuestList(_ v: QuestView, _ win: SCWindow) async {
        listLeaving += 1
        if listLeaving > 6 { snapshot("cant-leave-quest-list"); note("Still on the quest list — trying again."); listLeaving = 0 }
        if listLeaving == 4 { dismiss(win); await settle(); return }        // try Esc
        if let b = v.back { await press(b, in: win); await settle(); return }
        let p = backArrowPoint(v.hits)
        await tapAt(p.x, p.y, in: win)
        await settle()
    }

    /// A trade quest worth keeping (Trader+): "Trade with ≤ X people", and — unless turned off — open to any username.
    /// "Trade with 7 people 69 Trade" → "Trade with 7 people" (drops the next line's text the read picked up).
    func tidyTradeTitle(_ t: String) -> String {
        guard t.lowercased().hasPrefix("trade"), let p = t.range(of: "people", options: .caseInsensitive) else { return t }
        if t.range(of: "whose", options: .caseInsensitive) != nil,
           let open = t.firstIndex(where: { $0 == "\"" || $0 == "“" }),
           let close = t[t.index(after: open)...].firstIndex(where: { $0 == "\"" || $0 == "”" }) {
            return String(t[...close])
        }
        return String(t[..<p.upperBound])
    }

    func goodTrade(_ title: String) -> Bool {
        let l = title.lowercased()
        guard l.hasPrefix("trade"), let n = firstNumber(title), n <= tradeMaxPeople else { return false }
        if tradeAnyName && (l.contains("username") || l.contains("whose") || l.contains("starts with") || l.contains("start with")) { return false }
        return true
    }

    /// Soundmap's Trader+ re-roll popup: "You have unlimited quest re-rolls / while super trader booster is active"
    /// and a green "Re-roll" button right under the text (the quest page's own Re-roll button sits much lower).
    nonisolated static func unlimitedRerollPopup(_ hits: [TextHit]) -> (text: TextHit, button: TextHit?)? {
        let lines = hits.filter { h in
            let q = squash(h.text)
            return q.contains("unlimitedquestre") || q.contains("unlimitedrer") || q.contains("supertrader") || q.contains("boosterisactive")
        }
        guard let top = lines.max(by: { $0.box.midY < $1.box.midY }), let low = lines.min(by: { $0.box.midY < $1.box.midY }) else { return nil }
        let button = hits.filter { h in
            squash(h.text) == "reroll" && h.box.midY < low.box.midY - 0.01 && h.box.midY > low.box.midY - 0.25 && h.box.midY > 0.1
        }.max(by: { $0.box.midY < $1.box.midY })
        return (top, button)
    }

    /// Title of the open quest from a quick read: the top "Merge…/Trade…/Acquire…" line plus its wrapped lines.
    nonisolated static func quickQuestTitle(_ hits: [TextHit]) -> String {
        let starts = ["merge", "trade", "acquire", "collect", "evolve", "select", "pull", "get ", "open ", "claim"]
        guard let t = hits.filter({ h in h.box.midY > 0.7 && h.box.minX < 0.3 && starts.contains { h.low.hasPrefix($0) } })
            .max(by: { $0.box.midY < $1.box.midY }) else { return "" }
        var lines = [t]
        for h in hits.sorted(by: { $0.box.midY > $1.box.midY })
        where h.box.midY < lines.last!.box.midY && h.box.midY > lines.last!.box.midY - 0.04 && h.box.minX < 0.15 && lines.count < 3 {
            lines.append(h)
        }
        return lines.map(\.text).joined(separator: " ")
    }

    /// Trader+: after a re-roll, keep re-rolling with quick reads (~20 ms) while each new quest is clearly not a
    /// keeper, instead of a full screen read per re-roll. Anything else (a keeper, a popup, another page, no change)
    /// goes back to the normal loop, which double-checks with the accurate read.
    private func fastRerolls(_ q: QuestRow, button: TextHit, win: SCWindow, from firstTitle: String) async {
        var last = squash(firstTitle)
        var pending = ""
        var since = Date()
        while running, traderPlus, !rerollBlocked, rerolls < maxRerolls {
            try? await Task.sleep(for: .milliseconds(50))
            guard let (_, img) = try? await grab() else { return }
            let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img, fast: true)) ?? [] }.value
            // Trader+ popup ("unlimited quest re-rolls…"): its green Re-roll button is what re-rolls the quest.
            if let p = Engine.unlimitedRerollPopup(hits) {
                guard let b = p.button else { return }                    // can't see the button: normal loop handles it
                if Date().timeIntervalSince(lastPopupRerollAt) > 0.8 {
                    if !sawUnlimitedPopup { sawUnlimitedPopup = true; note("✓ Trader+ confirmed by Soundmap (unlimited quest re-rolls) — tapping Re-roll on its popup each time") }
                    lastPopupRerollAt = Date(); lastRerollAt = Date(); since = Date()
                    await press(b, in: win)
                }
                continue
            }
            guard hits.contains(where: { squash($0.text).hasSuffix("reroll") && $0.box.midY < 0.2 }) else { return }
            if hits.contains(where: { $0.low.contains("re-rolls") || $0.low.contains("are you sure") || $0.low.contains("unlock now") || $0.low.contains("unlimited") }) { return }
            let t = Engine.quickQuestTitle(hits)
            let k = squash(t)
            if k.isEmpty || k == last {
                pending = ""
                if Date().timeIntervalSince(since) > 2.0 { return }      // didn't change: let the normal loop retry
                continue
            }
            if k != pending { pending = k; continue }                    // read it twice so it has settled
            // A new quest has loaded. Anything that could be a keeper goes back for an accurate read.
            let l = t.lowercased()
            if k.contains("radewith") || l.hasPrefix("trade") {
                let n = firstNumber(t) ?? 0
                let lettered = l.contains("user") || l.contains("whose") || l.contains("start")
                if n == 0 || n <= tradeMaxPeople && !(tradeAnyName && lettered) { return }
            }
            rerolls += 1; rerollsDone += 1; lifeRerolls += 1
            lastRerollAt = Date(); lastRerollTitle = t
            rerollPopupStrikes = 0
            last = k; pending = ""; since = Date()
            if rerolls % 10 == 0 { note("Re-rolling \(q.artist) — \(rerolls)") }
            questStatus = "Re-rolling \(q.artist)… \(rerolls)"
            await press(button, in: win)
        }
    }

    private func reroll(_ v: QuestView, _ q: QuestRow, _ win: SCWindow, _ why: String) async -> Bool {
        guard traderPlus, !rerollBlocked, rerolls < maxRerolls,
              let r = v.hits.first(where: { squash($0.text).hasSuffix("reroll") && $0.box.midY < 0.2 }) else { return false }
        // Same title as the last re-roll's? The new quest hasn't loaded yet — wait for it instead of tapping again.
        let title = v.title ?? ""
        if rerolls > 0, title == lastRerollTitle, Date().timeIntervalSince(lastRerollAt) < 1.5 { return true }
        if rerolls > 0 && title != lastRerollTitle { rerollPopupStrikes = 0 }   // the last re-roll worked
        rerolls += 1; rerollsDone += 1; lifeRerolls += 1
        lastRerollAt = Date(); lastRerollTitle = title; noSongsSeenAt = nil
        if rerolls == 1 || rerolls % 10 == 0 { note("Re-rolling \(q.artist) (\(why)) — \(rerolls)") }
        questStatus = "Re-rolling \(q.artist)… \(rerolls)"
        questNeeds = nil
        await press(r, in: win)
        qphase = .filling(taps: 0, scrolls: 0)
        await fastRerolls(q, button: r, win: win, from: title)
        return true
    }

    /// Trader+ and re-rolls left, but the Re-roll button wasn't read this time: true while it's still worth waiting
    /// (up to 3 s) for it to show, so a doable re-roll isn't given up on.
    private func waitForReroll(_ q: QuestRow, _ now: Date) async -> Bool {
        guard traderPlus, !rerollBlocked, rerolls < maxRerolls else { noSongsSeenAt = nil; return false }
        if noSongsSeenAt == nil { noSongsSeenAt = now }
        if now.timeIntervalSince(noSongsSeenAt!) < 3 { questStatus = "\(q.artist): not enough songs — looking for Re-roll…"; return true }
        snapshot("reroll-not-found")
        note("⚠︎ \(q.artist): couldn't see the Re-roll button for 3 s — leaving the quest for now")
        noSongsSeenAt = nil
        return false
    }

    /// Double XP: the map banner ("DOUBLE XP HOUR · 08:36:44 Left") switches the XP multiplier on for that long, and
    /// the info popup about it ("During the double XP event…") is closed with Got it! True when it pressed something.
    func watchDoubleXP(_ hits: [TextHit], _ win: SCWindow) async -> Bool {
        if hits.contains(where: { $0.low.contains("double xp event") || $0.low.contains("double amount the xp") || $0.low.contains("base level xp") }),
           let ok = hits.first(where: { $0.low.hasPrefix("got it") }) {
            unknownSince = nil
            if !XPTracker.shared.doubleActive { XPTracker.shared.sawDoubleXP(left: nil) }
            note("✴️ Double XP event info — pressing Got it!")
            await press(ok, in: win); await settle(); return true
        }
        if let left = XPTracker.doubleXPBanner(hits) {
            let x = XPTracker.shared
            if x.sawDoubleXP(left: left) {
                planDoubleXPSwitch()
                note("✴️ Double XP is on\(left.map { " for \(Int($0) / 3600) h \(Int($0) % 3600 / 60) min" } ?? "") — XP counts \(x.multiplierText) until it ends")
            }
        }
        return false
    }

    /// Double XP just started: switch modes if you chose that in Settings (switched back when it ends).
    func planDoubleXPSwitch() {
        guard running, doubleXPSwitch != "keep", let target = Mode(rawValue: doubleXPSwitch.capitalized), target != mode else { return }
        let from = mode
        DispatchQueue.main.async { [self] in
            guard running else { return }
            modeBeforeDoubleXP = from
            stop("Double XP: switching from \(from.rawValue) to \(target.rawValue) for the event.")
            mode = target; start()
        }
    }

    /// A song card right after an event's "You found …" screen is that event's prize: save it to Event rewards.
    /// True when it was one (so it isn't counted as a paid drop).
    @discardableResult
    func noteEventSong(_ s: Screen, _ img: CGImage?) -> Bool {
        // Only a card that replaces the event screen itself counts: seen within 4 s of it, with no drop opened since.
        guard let f = eventFound, Date().timeIntervalSince(eventSeenAt) < 4, eventSeenAt > dropOpenedAt, s.title != nil else { return false }
        let name = "\(s.title ?? "?") — \(s.artist ?? "?")"
        let pic = eventPicture ?? img.flatMap { EventRewards.savePicture($0) }
        let r = EventReward(id: UUID().uuidString, date: Date(), event: f.event, found: f.item.isEmpty ? nil : f.item,
                            prize: name, amount: nil, kind: "song", file: pic?.file, tint: pic?.tint ?? "#E0453A")
        eventRewards.insert(r, at: 0); EventRewards.write(eventRewards)
        QuestLog.add(["event": "event-reward", "name": f.event, "found": f.item, "prize": name, "rarity": s.rarity ?? ""])
        note("🎁 \(f.event) event: won a song — \(name) [\(s.rarity ?? "?")] — saved to Stats")
        eventFound = nil; eventPicture = nil
        return true
    }

    /// Seasonal event screens: Continue past "You found …", note the prize and Collect it. True when one was on screen.
    func eventRewardTick(_ quickHits: [TextHit], _ img: CGImage, _ win: SCWindow) async -> Bool {
        guard EventScreen.read(quickHits) != nil else { eventUnknownSince = nil; return false }
        unknownSince = nil
        let now = Date()
        if now.timeIntervalSince(eventPressAt) < 2.5 { return true }       // the last tap is still taking effect
        // Drops reads the screen quickly (and roughly): read an event screen properly before noting the prize.
        let full = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img)) ?? [] }.value
        let hits = full.isEmpty ? quickHits : full
        lastFrame = (img, hits)
        // The prize can be a song: its card fades in over the event screen. Once it's a plain song card, the normal
        // card handling takes it (and it's saved as this event's prize there).
        guard let ev = EventScreen.read(hits) else { return false }
        eventSeenAt = now
        switch ev.page {
        case .found(let item):
            eventUnknownSince = nil
            if eventFound?.item != item || now.timeIntervalSince(eventFound!.at) > 60 {
                note("🎁 \(ev.event) event: found \(item.isEmpty ? "a prize" : item) — continuing")
                eventPicture = EventRewards.savePicture(img)
            }
            eventFound = (ev.event, item, now)
            questStatus = "\(ev.event) event: opening the \(item.isEmpty ? "prize" : item)…"
        case .won(let prize):
            eventUnknownSince = nil
            let name = prize.isEmpty ? "a prize" : prize
            let dup = eventRewards.first.map { $0.prize == name && now.timeIntervalSince($0.date) < 30 } ?? false
            if !dup {
                let pic = eventPicture ?? EventRewards.savePicture(img)
                let found = eventFound.flatMap { now.timeIntervalSince($0.at) < 120 ? $0.item : nil }
                let r = EventReward(id: UUID().uuidString, date: now, event: ev.event, found: found, prize: name,
                                    amount: firstNumber(name), kind: EventScreen.kind(of: name), file: pic?.file, tint: pic?.tint ?? "#E0453A")
                eventRewards.insert(r, at: 0)
                if eventRewards.count > 500 { eventRewards = Array(eventRewards.prefix(500)) }
                EventRewards.write(eventRewards)
                // Coins won here land in the balance: credit them so the next drop's cost check isn't thrown off.
                if r.kind == "coins", let a = r.amount, mode == .drops { pendingSale += a }
                QuestLog.add(["event": "event-reward", "name": ev.event, "found": found ?? "", "prize": name])
                note("🎁 \(ev.event) event: won \(name)\(found.map { " from the \($0)" } ?? "") — saved to Stats, collecting")
                notify(.rare, "🎁 \(ev.event) reward", "You won \(name)")
                eventPicture = nil; eventFound = nil
            }
            questStatus = "\(ev.event) event: collecting \(name)…"
        case .unknown:
            if eventUnknownSince == nil {
                eventUnknownSince = now
                note("🎁 \(ev.event) event screen the bot doesn't know yet — \(ev.button.map { "pressing \($0.text)" } ?? "waiting")")
                snapshot("event-screen")
            }
            if ev.button == nil, now.timeIntervalSince(eventUnknownSince!) > 20 {
                eventUnknownSince = now.addingTimeInterval(600)
                notify(.stuck, "\(ev.event) event screen", "The bot doesn't know this event screen — close it to let it continue.")
            }
        }
        guard let b = ev.button else { return true }
        eventPressAt = now
        if await press(b, in: win) { await settle() }
        return true
    }

    private func onQuestDetail(_ v: QuestView, _ win: SCWindow, _ now: Date, _ moved: Bool?) async {
        guard let q = currentQuest else { await goBack(v, win); return }

        switch qphase {
        case .afterMerge:
            finishQuest()
            await goBack(v, win)

        case .confirming(let since):
            if let o = v.openButton, now.timeIntervalSince(since) > 3 {
                await press(o, in: win); qphase = .confirming(since: now); await settle()
            } else if now.timeIntervalSince(since) > 12 {
                abandon(q, "the merge popup never appeared"); await goBack(v, win)
            }

        case .filling(let taps, let scrolls):
            let title = v.title ?? ""
            let lowTitle = title.lowercased()
            if claimVisit && v.openButton == nil && lowTitle.hasPrefix("merge") && claimWaitStart.map({ now.timeIntervalSince($0) > 1.5 }) == true
                && v.hits.contains(where: { $0.low == "filters" || $0.low.contains("no songs to merge") }) {
                // The ✓ on the list was a misread: this is an ordinary merge quest still waiting for songs. Work it normally.
                note("\(q.artist): not finished after all (the ✓ was misread) — working on the quest instead")
                falseReady[q.key] = now
                claimVisit = false; claimWaitStart = nil; claimScrolled = false
                questTitle = "\(q.artist) — \(title)"; questNeeds = firstNumber(title); questNeeded = questNeeds ?? 0
            }
            if claimVisit && v.openButton == nil {
                // The unlock banner takes a moment to load: wait up to 7 s, scrolling once halfway in case the
                // banner sits below the fold, before giving up on this claim.
                if claimWaitStart == nil { claimWaitStart = now; claimScrolled = false }
                let waited = now.timeIntervalSince(claimWaitStart!)
                if waited > 3.5 && !claimScrolled {
                    claimScrolled = true; questStatus = "Looking further down for \(q.artist)'s unlock button…"
                    await scroll(win, down: true, ticks: 8); await settle(); return
                }
                if waited < 7 { questStatus = "Waiting for \(q.artist)'s reward to load…"; return }
                note("\(q.artist): no unlock button appeared — will check again later")
                snapshot("claim-no-unlock")
                claimVisit = false; claimWaitStart = nil; claimScrolled = false
                abandon(q, "reward not ready yet"); await goBack(v, win); return
            }
            if v.openButton == nil { openSeenAt = nil }
            if let o = v.openButton {
                // Hold for 1 s on the ready-to-unlock page so the screen is complete before opening it.
                if openSeenAt == nil { openSeenAt = now }
                if now.timeIntervalSince(openSeenAt!) < 1.0 { questStatus = "Unlocking \(q.artist) in a moment…"; return }
                openSeenAt = nil
                claimVisit = false; claimWaitStart = nil
                note(lowTitle.hasPrefix("trade") ? "\(q.artist): trade quest complete — unlocking" : "All songs added for \(q.artist) — unlocking")
                if lowTitle.hasPrefix("trade") { claimingTrade = true }
                await press(o, in: win)
                qphase = .confirming(since: now)
                await settle(); return
            }
            if isIgnored(q) || lowTitle.hasPrefix("evolve shiny") || lowTitle.hasPrefix("select a shiny")
                || (q.artist == "Current quest" && lowTitle.contains("shiny songs") && lowTitle.contains("letter")) {
                abandon(q, "it's one of the special Radiant / Weekly Shiny quests"); await goBack(v, win); return
            }
            // Just re-rolled and the page's Re-roll button isn't readable (the popup is opening/closing over it):
            // wait for the new quest instead of giving up on it.
            if traderPlus && !rerollBlocked && now.timeIntervalSince(max(lastRerollAt, lastPopupRerollAt)) < 3,
               !v.hits.contains(where: { squash($0.text).hasSuffix("reroll") && $0.box.midY < 0.2 }) {
                questStatus = "Re-rolling \(q.artist)…"; return
            }
            // Trader+ with "finish doable quests first": a merge quest is tried first. If there turn out to be
            // too few songs, it's marked and re-rolled on the next visit.
            lastDetailTitle = title
            let hopeless = QuestStats.shared.hopeless(title)
            if hopeless.0 && traderPlus && lastHopelessNote != q.key {
                lastHopelessNote = q.key
                note("🧠 \(q.artist): you've rarely had songs for “\(title)” (\(hopeless.1) tries) — re-rolling it straight away")
            }
            let finishFirst = traderPlus && traderFinishFirst && lowTitle.hasPrefix("merge") && skipKind[q.key] != "reroll" && !hopeless.0
            if finishFirst && taps == 0 && scrolls == 0 && rerolls == 0 && lastFinishFirstNote != q.key {
                lastFinishFirstNote = q.key
                note("\(q.artist): finishing “\(title)” first (Trader+ re-rolls it only if you don't have the songs)")
            }
            // Trader+: re-roll every quest until it becomes "Trade with ≤ X people".
            if traderPlus && !rerollBlocked && !finishFirst {
                // (Also look at every header line, in case the "whose username starts with" part wrapped away from the title.)
                let lettered = v.hits.contains { $0.box.midY > 0.7 && ($0.low.contains("username") || $0.low.hasPrefix("whose") || $0.low.hasPrefix("starts with")) }
                if goodTrade(title) && !(tradeAnyName && lettered) {
                    keptTrades.insert(QuestKeyBook.canonical(artist: q.artist, requirement: title)); tradeQuestsOpen = keptTrades.count
                    note("✓ \(q.artist): “\(tidyTradeTitle(title))” — kept\(rerolls > 0 ? " after \(rerolls) re-roll\(rerolls == 1 ? "" : "s")" : "")")
                    rerollsStreak = 0
                    abandon(q, "trade quest kept"); await goBack(v, win); return
                }
                if await reroll(v, q, win, "want Trade with ≤ \(tradeMaxPeople) people\(tradeAnyName ? ", any username" : "")") { return }
            }
            // Trade quest (as listed, or after a re-roll)
            if lowTitle.hasPrefix("trade") {
                let n = firstNumber(title) ?? 99
                if n > tradeMaxPeople, await reroll(v, q, win, "needs \(n) people, want ≤ \(tradeMaxPeople)") { return }
                if n <= tradeMaxPeople { note("✓ \(q.artist) is now “\(title)” — your trades will count toward it") }
                abandon(q, n <= tradeMaxPeople ? "trade quest kept" : "trade quest needs \(n) people"); await goBack(v, win); return
            }
            let needs = v.required ?? questNeeds
            questNeeds = needs
            if let r = v.headerRarity, isKept(r) {
                if taps == 0, await reroll(v, q, win, "needs \(r) songs") { return }
                abandon(q, "it uses \(r) songs, which are on your never-sell list"); await goBack(v, win); return
            }
            if v.noSongs {
                if await reroll(v, q, win, "no matching songs") { return }
                // Trader+: one read that missed the Re-roll button (the list still moving, a popup fading) isn't a reason
                // to back out — keep looking for it for a few seconds and re-roll right here.
                if await waitForReroll(q, now) { return }
                if finishFirst { abandon(q, "you don't have matching songs"); skipKind[q.key] = "reroll"; await goBack(v, win); return }
                abandon(q, "you don't have matching songs"); await goBack(v, win); return
            }
            if let o = v.openButton {
                note("All \(needs.map(String.init) ?? "") songs added for \(q.artist) — unlocking")
                await press(o, in: win)
                qphase = .confirming(since: now)
                await settle(); return
            }
            guard let n = needs else { abandon(q, "I couldn't read how many songs it needs"); await goBack(v, win); return }
            if let left = v.toUnlock { questAdded = max(0, n - left); questNeeded = n }
            // Keep going past n taps while the game's own "N more songs to unlock" is still falling.
            let allowance = v.toUnlock.map { taps + $0 + 1 } ?? (n + 2)
            if taps >= max(n + 2, min(allowance, n + 8)) {
                // Not enough songs after all: with Trader+ swap the quest for a new one here instead of leaving it
                // (nothing has been merged — the added songs stay in your collection).
                if await reroll(v, q, win, "not enough songs (\(questAdded) of \(n))") { return }
                if await waitForReroll(q, now) { return }
                snapshot("quest-not-unlocking")
                abandon(q, "not enough eligible songs — \(v.toUnlock.map { "still \($0) more needed" } ?? "it still wasn't ready to unlock") (nothing merged)")
                if finishFirst { skipKind[q.key] = "reroll" }
                await goBack(v, win); return
            }
            if let row = cheapestFirst(v.rows.filter { usable($0) }) {
                questStatus = "\(q.artist): adding songs \(taps + 1)/\(n)"
                questTitle = q.artist == "Current quest" ? q.requirement : "\(q.artist) — \(q.requirement)"
                questAdded = v.toUnlock.map { max(0, n - $0) } ?? (taps + 1); questNeeded = n
                await tapAt(0.885, row.tapY, in: win)
                // Keep adding in a tight loop with quick reads instead of a full cycle per song.
                let done = await fastFill(need: n, taps: taps + 1, win: win)
                qphase = .filling(taps: done, scrolls: 0)
                return
            }
            if scrolls >= 3 || (scrolls > 0 && moved == false) {
                if await reroll(v, q, win, "not enough songs (found \(taps) of \(n))") { return }
                if await waitForReroll(q, now) { return }
                abandon(q, "not enough eligible songs (found \(taps) of \(n))")
                if finishFirst { skipKind[q.key] = "reroll"; note("\(q.artist): will re-roll this quest on the next visit (Trader+)") }
                await goBack(v, win); return
            }
            scrollCheck = (v.hits, true)
            await scroll(win, down: true, ticks: 8)
            qphase = .filling(taps: taps, scrolls: scrolls + 1)
            await settle()

        default:
            await goBack(v, win)
        }
    }

    // MARK: helpers

    private func due(_ key: String, _ now: Date) -> Bool {
        guard let t = triedAt[key] else { return true }
        if skipKind[key] == "reroll" && traderPlus && !rerollBlocked { return now.timeIntervalSince(t) > 3 }   // couldn't finish it: re-roll it now
        if skipKind[key] == "nosongs" {
            // No matching songs last time: only worth another look once a new song has arrived (or after 15 min).
            return inventoryChangedAt > t || now.timeIntervalSince(t) > 15 * 60
        }
        if questRetryMin == 0 { return t < passStartedAt }     // Constant: once per pass through the list
        return now.timeIntervalSince(t) > Double(questRetryMin) * 60
    }

    /// Cheapest quest first: fewest songs to merge, then closest to the artist's next tier, then top of the list.
    /// Trade quests that only get opened to re-roll (Trader+) go after merges.
    func questCost(_ q: QuestRow) -> Double {
        let songs = q.kind == "merge" ? Double(firstNumber(q.requirement) ?? 40) : 60
        let tier = Double(q.moreToTier ?? 20)
        // Kinds of merge quest you rarely have songs for go later in the order (learned from past quests).
        let learned = q.kind == "merge" ? (QuestStats.shared.failRate(q.requirement) ?? 0) * 2500 : 0
        return songs * 100 + tier + learned + Double(1 - q.hit.box.midY)
    }

    private func finishQuest() {
        guard let q = currentQuest else { qphase = .navigate; return }
        if q.artist != "Current quest" { lastQuestArtist = q.artist }
        lastQuestMore = q.moreToTier
        lastQuestFinishedAt = Date(); lastFinishedKey = q.key
        let n = claimingTrade ? 0 : (questNeeds ?? 0)
        questsDone += 1; lifeQuests += 1
        if notifyEveryQuests > 0, lifeQuests % notifyEveryQuests == 0 {
            notify(.milestone, "✓ \(lifeQuests) quests completed", "\(questsDone) this run · \(fmt(lifeMerged)) songs merged in total")
        }
        songsMerged += n; lifeMerged += n
        note(claimingTrade ? "✓ Quest done: claimed \(q.artist)'s reward" : "✓ Quest done: merged \(n) songs for \(q.artist)")
        ArtistBook.shared.questDone(q.artist)
        XPTracker.shared.add(XP.quest, "Quests", "Quest: \(q.artist)")
        QuestLog.add(["event": "done", "artist": q.artist, "quest": q.requirement, "title": lastDetailTitle, "kind": claimingTrade ? "trade" : "merge",
                      "songs": n, "rerolls": rerolls])
        if !claimingTrade && !lastDetailTitle.isEmpty { QuestStats.shared.add(lastDetailTitle, failed: false) }
        lastDetailTitle = ""
        claimingTrade = false
        questTitle = ""; questAdded = 0; questNeeded = 0
        publishWidget(force: true)
        currentQuest = nil
        qphase = .navigate
        if stopAfterQuests > 0 && questsDone >= stopAfterQuests {
            stop("Schedule: finished \(questsDone) quests — stopped.")
        }
    }

    private func abandon(_ q: QuestRow, _ why: String) {
        triedAt[q.key] = Date()
        if why.contains("don't have matching songs") || why.contains("not enough eligible songs") { skipKind[q.key] = "nosongs" }
        else { skipKind[q.key] = nil }
        claimingTrade = false; claimVisit = false; claimWaitStart = nil
        questTitle = ""; questAdded = 0; questNeeded = 0
        if why != "trade quest kept" { questsSkipped += 1; note("Skipping \(q.artist): \(why)") }
        QuestLog.add(["event": why == "trade quest kept" ? "kept-trade" : "skipped", "artist": q.artist, "quest": q.requirement,
                      "title": lastDetailTitle, "why": why, "rerolls": rerolls])
        if QuestStats.isNoSongs(why) && !lastDetailTitle.isEmpty { QuestStats.shared.add(lastDetailTitle, failed: true) }
        lastDetailTitle = ""
        noSongsSeenAt = nil
        currentQuest = nil
        qphase = .navigate
    }

    /// A song card shown after a merge or trade: count it in your collection stats.
    private func recordReceived(_ s: Screen) {
        inventoryChangedAt = Date()
        let r = s.rarity ?? "Unknown", g = s.genre ?? "Unknown"
        rarityCounts[r, default: 0] += 1
        genreCounts[g, default: 0] += 1
        let isKeptR = isKept(r)
        if isNewArtist(s.artist) { XPTracker.shared.add(XP.newArtist, "Quests", "New artist: \(s.artist ?? "?")") }
        noteEventSong(s, lastFrame?.0)
        note("\(isKeptR ? "★ " : "")Collecting \(s.title ?? "?") — \(s.artist ?? "?") [\(r) · \(g)]")
        if isKeptR { notify(.rare, "★ \(r) received!", "\(s.title ?? "?") — \(s.artist ?? "?")") }
        let p = Pull(t: Date().timeIntervalSince1970, cost: 0, rarity: r, genre: g,
                     title: s.title ?? "", artist: s.artist ?? "", sell: s.sellValue, action: "received")
        history.append(p); History.append(p)
        if let k = songKey(s.title, s.artist) { knownSongs.insert(k) }
        // An artist skipped because nothing of theirs could be sold now has a Common/Uncommon song: their quests
        // are back on (the bot can sell it to make room when the catalog is full).
        if let a = s.artist, ["common", "uncommon"].contains(r.lowercased()), completeArtists.contains(squash(a)),
           ArtistBook.shared.note(a)?.noSellableAt != nil {
            completeArtists.remove(squash(a))
            note("🧠 \(a): got a \(r) song they can spare — their quests are back on")
        }
    }

    func goBackPublic(_ v: QuestView, _ win: SCWindow) async { await goBack(v, win) }

    /// Adds songs one after another using quick reads (~10 ms each). Waits for the list to stop
    /// moving between taps (the "Filters" row settles), only taps rows below Filters whose rarity is
    /// readable and not on the never-sell list, and stops as soon as the quest can be unlocked.
    func fastFill(need: Int, taps start: Int, win: SCWindow) async -> Int {
        var taps = start
        var lastY: CGFloat = -1
        var lastTapRow: CGFloat = -1
        let deadline = Date().addingTimeInterval(max(8, Double(need) * 0.9))
        try? await Task.sleep(for: .milliseconds(90))
        while running && taps < need + 8 && Date() < deadline {
            guard let (_, img) = try? await grab() else { break }
            let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img, fast: true)) ?? [] }.value
            if hits.contains(where: { $0.low.contains("unlock now") || $0.low.contains("are you sure") || $0.low.contains("no songs") }) { break }
            guard let f = hits.first(where: { $0.low == "filters" }) else { break }
            var bannerLeft: Int?
            if let h = hits.first(where: { $0.low.contains("more song") && $0.low.contains("unlock") }), let left = firstNumber(h.text) {
                bannerLeft = left
                questAdded = max(0, need - left)
                if left == 0 { break }
            }
            if abs(f.box.midY - lastY) > 0.002 {                 // still moving: look again
                lastY = f.box.midY
                try? await Task.sleep(for: .milliseconds(35)); continue
            }
            // Accurate read of just the song list (below and including Filters) — exact chips for the shiny check.
            let roi = CGRect(x: 0, y: 0.04, width: 1, height: max(0.05, min(f.box.maxY + 0.02, 0.95) - 0.04))
            let listHits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img, region: roi)) ?? [] }.value
            let catsCopy = self.cats
            let found = await Task.detached(priority: .userInitiated) { addableRows(listHits, cats: catsCopy, image: img) }.value
            let rows = found.filter { usable($0) }
            // Autoclick: tap several songs in one burst. Every one was just read and checked (rarity, never-sell,
            // shiny chip, remembered shinies). They're tapped top to bottom: an added song moves up above Filters,
            // which only shifts the rows above it, so the rows still to tap stay where they were read.
            // Never more than both the game's own count and need − taps (taps ≥ songs really added), so a burst can't overshoot.
            let left = min(bannerLeft ?? Int.max, need - taps)
            if autoAddSongs, rows.count >= 2, left >= 2 {
                let rank = ["common": 0, "uncommon": 1, "rare": 2]
                let pick = rows.sorted { a, b in
                    let ra = rank[a.rarity.lowercased()] ?? 3, rb = rank[b.rarity.lowercased()] ?? 3
                    return ra != rb ? ra < rb : a.tapY > b.tapY
                }.prefix(min(left, 6)).sorted { $0.tapY > $1.tapY }
                for (i, r) in pick.enumerated() {
                    if i > 0 { try? await Task.sleep(for: .milliseconds(clickSpeed.burstGap)) }
                    guard running else { break }
                    await tapAt(0.885, r.tapY, in: win)
                    taps += 1
                    questStatus = "Adding songs \(min(taps, need))/\(need) (autoclick)"
                }
                lastTapRow = -1; lastY = -1
                try? await Task.sleep(for: .milliseconds(max(120, clickSpeed.burstGap)))
                continue
            }
            guard let row = cheapestFirst(rows) else { break }
            // Same spot as the last tap and the list hasn't changed yet: give it a moment.
            if abs(row.tapY - lastTapRow) < 0.004, abs(f.box.midY - lastY) < 0.002, taps > start {
                lastTapRow = -1; try? await Task.sleep(for: .milliseconds(60)); continue
            }
            await tapAt(0.885, row.tapY, in: win)
            taps += 1
            questStatus = "Adding songs \(min(taps, need))/\(need)"
            lastTapRow = row.tapY; lastY = -1
            try? await Task.sleep(for: .milliseconds(80))
        }
        return taps
    }

    private func goBack(_ v: QuestView, _ win: SCWindow) async {
        leftDetailAt = Date()
        if let b = v.back { await press(b, in: win) }
        else if let t = v.trade { await tapAt(0.045, t.box.midY, in: win) }   // back arrow sits on the Trade row
        else { let p = backArrowPoint(v.hits); await tapAt(p.x, p.y, in: win) }
        await settle()
    }

    /// Give the game time to finish its animation before the next read (so we never tap a stale position).
    func settle() async { try? await Task.sleep(for: .milliseconds(speed.settleMs)) }

    func tapAt(_ x: CGFloat, _ y: CGFloat, in win: SCWindow) async {
        await press(TextHit(text: "", box: CGRect(x: x, y: y, width: 0, height: 0)), in: win)
    }

    /// Scroll the game window. Direction self-corrects if the system flips it.
    func scroll(_ win: SCWindow, down: Bool, ticks: Int = 4) async {
        lastScrollAt = Date(); lastTapAt = Date(); tapKey = lastQuickKey
        // Scroll-wheel events go to whatever window is under the pointer, so the game has to be in front
        // (a tap already brings it forward; a scroll used to land on this app's window instead).
        let f = win.frame
        let p = CGPoint(x: f.midX, y: f.minY + f.height * 0.55)
        let step = Int32(45 * (down ? scrollSign : -scrollSign))
        // iPhone Mirroring ignores scrolls and swipes sent in the background (only taps work), so these always use
        // the real mouse — after waiting for a pause in your own use when "Share the mouse" is on.
        await borrowInput(win)
        guard running || !shareMouse else { return }
        await bringGameForward(win, force: true)
        lastSyntheticAt = Date()
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        for _ in 0..<ticks {
            lastSyntheticAt = Date()
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(16))
        }
        giveBack()
    }

    /// The game's process when input should go to it directly (background clicks on and working).
    func bgPid(_ win: SCWindow) -> pid_t? {
        backgroundClicks && !bgFailed && BackgroundInput.available ? win.owningApplication?.processID : nil
    }
    func bgTarget(_ win: SCWindow) -> BackgroundInput.Target? {
        guard let pid = bgPid(win) else { return nil }
        return .init(pid: pid, window: win.windowID, origin: win.frame.origin)
    }
    /// For the split second the game is active it receives the keyboard: hold off while you're typing.
    func waitForTypingPause() async {
        while running && CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) < 0.5 {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Before the bot uses the real mouse/keyboard: wait until you pause (0.8 s without moving, clicking or typing),
    /// and remember where your pointer was and which app you were in. `giveBack()` returns both.
    func borrowInput(_ win: SCWindow) async {
        guard shareMouse else { return }
        giveBackTask?.cancel(); giveBackTask = nil
        while running && userIdleSeconds() < 0.8 {
            if waitingForYouSince == nil {
                waitingForYouSince = Date()
                waitingForYou = true
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        waitingForYouSince = nil
        if waitingForYou { waitingForYou = false }
        guard running, borrowed == nil else { return }
        let gamePid = win.owningApplication?.processID
        let front = NSWorkspace.shared.frontmostApplication
        borrowed = (CGEvent(source: nil)?.location ?? .zero, front?.processIdentifier == gamePid ? nil : front)
    }

    /// After the bot's input: the pointer goes straight back; your app comes back to the front once the bot has
    /// paused for a moment (or at once if you start using the Mac), so a burst of taps doesn't flicker.
    func giveBack() {
        guard shareMouse, let b = borrowed else { return }
        CGWarpMouseCursorPosition(b.point)
        CGAssociateMouseAndMouseCursorPosition(1)
        giveBackTask?.cancel()
        giveBackTask = Task { @MainActor [weak self] in
            for _ in 0..<8 {
                if Task.isCancelled { return }
                if userIdleSeconds() < 0.2 { break }        // you're back: hand over now
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, let self, let b = self.borrowed else { return }
            self.borrowed = nil
            if let app = b.app, !app.isTerminated, !app.isActive { app.activate() }
        }
    }

    /// Makes the game the frontmost app (and waits a moment) when it isn't already.
    func bringGameForward(_ win: SCWindow, force: Bool = false) async {
        guard force || bgPid(win) == nil else { return }     // background mode: leave your front app alone
        guard let pid = win.owningApplication?.processID,
              let app = NSRunningApplication(processIdentifier: pid), !app.isActive else { return }
        app.activate()
        try? await Task.sleep(for: .milliseconds(200))
    }

    /// A finger-style drag on the game (used when the scroll wheel doesn't move a list).
    func dragScroll(_ win: SCWindow, down: Bool) async {
        lastScrollAt = Date(); lastTapAt = Date(); tapKey = lastQuickKey
        await bringGameForward(win)
        // The finger goes down at 22% from the bottom: check that spot like a tap first.
        guard let (img, hits) = lastFrame else { return }
        let start = TextHit(text: "", box: CGRect(x: 0.5, y: down ? 0.22 : 0.68, width: 0, height: 0))
        if let why = SpendGuard.blockReason(tap: start, hits: hits, image: img, allowCoins: mode == .drops) { spendBlocked(why, hit: start); return }
        let f = win.frame
        let top = CGPoint(x: f.midX, y: f.minY + f.height * 0.32), bottom = CGPoint(x: f.midX, y: f.minY + f.height * 0.78)
        await borrowInput(win); guard running || !shareMouse else { return }
        await bringGameForward(win, force: true)
        if down { drag(from: bottom, to: top) } else { drag(from: top, to: bottom) }
        giveBack()
    }

    /// Did the content move after a scroll? (Used to notice the end of a list.)
    private func checkScroll(before: (hits: [TextHit], down: Bool), after: [TextHit]) -> Bool {
        // Only lines that appear exactly once on both screens: a list full of identical "Trade with 9 people"
        // rows otherwise matches a row to a different row at the same height and looks like it didn't move.
        func once(_ hs: [TextHit]) -> [String: TextHit] {
            var c: [String: Int] = [:], m: [String: TextHit] = [:]
            for h in hs where h.text.count >= 4 && h.box.midY < 0.88 && h.box.midY > 0.1 { c[h.text, default: 0] += 1; m[h.text] = h }
            return m.filter { c[$0.key] == 1 }
        }
        let b0 = once(before.hits), a0 = once(after)
        var deltas: [CGFloat] = []
        for (t, a) in a0 { if let b = b0[t] { deltas.append(a.box.midY - b.box.midY) } }
        guard !deltas.isEmpty else { return true }
        let d = deltas.sorted()[deltas.count / 2]
        if abs(d) < 0.01 { return false }
        return true
    }

    private func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
}

// MARK: - Sell from Collection (keeps an artist's quests going once their catalog is complete)

enum SellStage: String { case findArtist, artistPage, collection, selecting, backOut }

struct SellJob {
    var artist: String
    var questKey: String?
    var want = 2
    var stage: SellStage = .findArtist
    var selected = 0
    var scrolls = 0
    var started = Date()
    var soldCoins = 0
    var allowRare = false     // second pass: plain Rares (only when switched on in Settings)
}

extension Engine {
    /// Runs one step of the sell-from-collection job. Returns true if it handled this screen.
    func sellJobTick(_ hits: [TextHit], _ v: QuestView, _ img: CGImage, _ win: SCWindow, _ now: Date) async -> Bool {
        guard var job = sellJob else { return false }
        if now.timeIntervalSince(job.started) > 180 {
            note("⚠︎ Selling \(job.artist)'s songs took too long — giving up; their quests will be skipped")
            completeArtists.insert(squash(job.artist)); sellJob = nil; return false
        }
        func save() { sellJob = job }
        let top = hits.filter { $0.box.midY > 0.8 }

        // Confirmation: "Are you sure you want to sell N songs for X coins?"
        if let ask = hits.first(where: { $0.low.contains("want to sell") }) {
            let text = hits.filter { abs($0.box.midY - ask.box.midY) < 0.05 }.map(\.text).joined(separator: " ")
            let n = firstNumber(text)
            if n == job.selected, job.selected > 0, let sell = hits.first(where: { $0.low == "sell" }) {
                let coins = number(in: text.components(separatedBy: "for").last ?? "") ?? 0
                note("Selling \(n!) of \(job.artist)'s songs for \(fmt(coins)) coins")
                soldCount += n!; soldCoins += coins; lifeSold += n!; lifeSoldCoins += coins
                job.soldCoins = coins; job.stage = .backOut; save()
                await press(sell, in: win); await settle()
            } else if let cancel = hits.first(where: { $0.low == "cancel" }) {
                note("⚠︎ Sell popup says \(n.map(String.init) ?? "?") songs but I picked \(job.selected) — cancelling")
                job.stage = .backOut; save()
                await press(cancel, in: win); await settle()
            }
            return true
        }
        // A merge popup still open from before: close it (tap just above the box).
        if v.kind == .confirm {
            let pt = outsidePopupPoint(hits, anchor: hits.first { $0.low.contains("are you sure") }, preferAbove: true)
            await tapAt(pt.x, pt.y, in: win); await settle(); return true
        }
        // "Select to sell" popup after the ⚙
        if let sel = hits.first(where: { $0.low.contains("select to sell") }) {
            job.stage = .selecting; job.selected = 0; job.scrolls = 0; save()
            await press(sel, in: win); await settle(); return true
        }
        // Selection mode: tick songs, then "Sell selected Songs"
        if let sellBtn = hits.first(where: { $0.low.contains("sell selected song") }) {
            if job.stage == .backOut {
                // Already sold: leave selection mode.
                if let done = top.first(where: { $0.low == "done" }) { await press(done, in: win) }
                else { let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win) }
                await settle(); return true
            }
            if job.selected >= job.want {
                job.stage = .selecting; save()
                await press(sellBtn, in: win); await settle(); return true
            }
            let order = job.allowRare ? ["Rare"] : ["Common", "Uncommon"]
            let rows = hits.filter { $0.box.midY > sellBtn.box.maxY + 0.02 && $0.box.midY < 0.85 && $0.text.count <= 14 }
                .compactMap { chip -> (TextHit, String)? in match(chip.text, in: cats.rarities).map { (chip, $0) } }
                .filter { pair in sellable(pair.0, pair.1, hits: hits, img: img, order: order, artist: job.artist) }
                .filter { r in !pickedRows.contains(Int(r.0.box.midY * 200)) }
                .sorted { (order.firstIndex(of: $0.1)!, -$0.0.box.midY) < (order.firstIndex(of: $1.1)!, -$1.0.box.midY) }
            if let (chip, rarity) = rows.first {
                pickedRows.insert(Int(chip.box.midY * 200))
                job.selected += 1; save()
                note("Ticking a \(rarity) song to sell (\(job.selected)/\(job.want))")
                await tapAt(min(chip.box.maxX + 0.05, 0.93), chip.box.midY, in: win)
                await settle(); return true
            }
            if job.scrolls < 3 {
                job.scrolls += 1; save()
                pickedRows.removeAll()
                await scroll(win, down: true); await settle(); return true
            }
            if job.selected > 0 { job.want = job.selected; save(); return true }   // sell what we could tick
            if sellRaresFromCollection && !job.allowRare {
                // No Common/Uncommon to spare: look again from the top for plain (never shiny) Rares.
                job.allowRare = true; job.scrolls = 0; save(); pickedRows.removeAll()
                note("No Common/Uncommon songs of \(job.artist) to spare — looking for plain Rares (Settings → Quests)")
                for _ in 0..<4 { await scroll(win, down: false, ticks: 8) }
                await settle(); return true
            }
            note("⚠︎ No \(job.allowRare ? "Common/Uncommon/Rare" : "Common/Uncommon") songs of \(job.artist) to sell — skipping their quests until one arrives")
            completeArtists.insert(squash(job.artist)); ArtistBook.shared.noSellable(job.artist)
            QuestLog.add(["event": "no-sellable", "artist": job.artist])
            job.stage = .backOut; save()
            let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win); await settle(); return true
        }
        // Collection list (Filters / Faves / Non-faves): back out if done, else tap the ⚙ in the top-right
        if let nf = hits.first(where: { $0.low.hasPrefix("non-fave") && $0.box.midY > 0.8 }) {
            if job.stage == .backOut {
                let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win); await settle(); return true
            }
            job.stage = .collection; save()
            note("Opening sell mode in \(job.artist)'s collection")
            await tapAt(0.928, nf.box.midY, in: win); await settle(); return true
        }
        // Artist page (Fans / Badges / Discography / Your Collection)
        let isArtistPage = hits.contains { $0.low.contains("your collection") || $0.low == "discography" || $0.low.contains("top fans") || $0.low == "badges" || $0.low.contains("quests completed") }
        if isArtistPage && tabButton("map", hits) == nil {
            if job.stage == .backOut {
                let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win); await settle(); return true
            }
            job.stage = .artistPage; save()
            if let c = hits.first(where: { $0.low.contains("your collection") }) {
                await press(c, in: win); await settle(); return true
            }
            if job.scrolls < 8 {
                job.scrolls += 1; save()
                await scroll(win, down: true); await settle(); return true
            }
            note("⚠︎ Couldn't find “Your Collection” on \(job.artist)'s page")
            job.stage = .backOut; save()
            let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win); await settle(); return true
        }
        // Quest list: done → retry the claim; otherwise tap the artist's name
        if v.kind == .list {
            if job.stage == .backOut {
                if job.soldCoins > 0 || job.selected > 0 {
                    note("✓ Sold \(job.selected) of \(job.artist)'s songs — claiming their quest again")
                    completeArtists.remove(squash(job.artist)); fullCatalog.insert(squash(job.artist))
                    ArtistBook.shared.madeRoom(job.artist, job.selected)
                    QuestLog.add(["event": "made-room", "artist": job.artist, "sold": job.selected, "coins": job.soldCoins])
                    note(sellFullCatalogRewards
                         ? "🧠 Remembered: \(job.artist) is \(job.selected) song\(job.selected == 1 ? "" : "s") from a full catalog — their plain Common/Uncommon/Rare quest rewards will be sold from now on"
                         : "🧠 Remembered: \(job.artist) is \(job.selected) song\(job.selected == 1 ? "" : "s") from a full catalog")
                    if let k = job.questKey { claimTried[k] = nil; triedAt[k] = nil }
                    lastClaimScan = .distantPast
                }
                sellJob = nil; pickedRows.removeAll(); return false
            }
            if let row = v.quests.first(where: { squash($0.artist) == squash(job.artist) }), let a = row.artistHit {
                job.stage = .artistPage; job.scrolls = 0; save()
                note("Opening \(job.artist)'s artist page to sell 2 songs")
                await press(a, in: win); await settle(); return true
            }
            if job.scrolls < 10 {
                job.scrolls += 1; save()
                scrollCheck = (v.hits, true); await scroll(win, down: true); await settle(); return true
            }
            note("⚠︎ Couldn't find \(job.artist) on the quest list — skipping their quests")
            completeArtists.insert(squash(job.artist)); sellJob = nil; return false
        }
        // Quest page (where "No track found" appeared) or map: head back to the quest list
        if v.kind == .detail { await goBackPublic(v, win); return true }
        if v.kind == .map, let q = v.questButton { await press(q, in: win); await settle(); return true }
        return false
    }
}

func fmt(_ n: Int) -> String {
    let f = NumberFormatter(); f.numberStyle = .decimal
    return f.string(from: NSNumber(value: n)) ?? "\(n)"
}

extension Color {
    init(hex: String?) {
        guard let hex, let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), radix: 16) else {
            self = .gray; return
        }
        self = Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

// MARK: - Theme (design tokens)

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

enum Theme {
    // Soundmap's own look: near-black, white rounded type, bright green pills.
    static let base = Color(nsColor: NSColor(hex: 0x0F1013))
    static let panel = Color(nsColor: NSColor(hex: 0x1A1C20))
    static let ink = Color(nsColor: NSColor(hex: 0xF4F5F7))
    static let muted = Color(nsColor: NSColor(hex: 0x9AA1AB))
    static let hairline = Color.white.opacity(0.09)
    static let accent = Color(nsColor: NSColor(hex: 0x5BD16E))
    static let stop = Color(nsColor: NSColor(hex: 0xF0574F))
    static let pause = Color(nsColor: NSColor(hex: 0xF5C542))

    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .rounded) }
    static let heading = Font.system(size: 17, weight: .bold, design: .rounded)
    static let figure = Font.system(size: 16, weight: .bold, design: .rounded)
}

/// Reward pictures are read from disk once, not on every redraw of the Dashboard.
enum ThumbCache {
    private static let cache = NSCache<NSURL, NSImage>()
    static func image(_ url: URL) -> NSImage? {
        if let i = cache.object(forKey: url as NSURL) { return i }
        guard let i = NSImage(contentsOf: url) else { return nil }
        cache.setObject(i, forKey: url as NSURL); return i
    }
}

/// One quest reward picture with its song, artist and rarity.
struct RewardThumb: View {
    let shot: RewardShot
    let color: Color
    var size: CGFloat = 128
    var onDelete: (() -> Void)? = nil
    @State private var hover = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { NSWorkspace.shared.open(shot.url) } label: {
                Group {
                    if let img = ThumbCache.image(shot.url) { Image(nsImage: img).resizable().scaledToFill() }
                    else { Color.white.opacity(0.05) }
                }
                .frame(width: size, height: size * 1.17)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topLeading) {
                if shot.sold {
                    Text("Sold").font(.system(size: 11, weight: .bold, design: .rounded))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Theme.accent)).foregroundStyle(.black).padding(7)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let onDelete, hover {
                    Button(action: onDelete) {
                        Image(systemName: "trash").font(.system(size: 12, weight: .semibold))
                            .frame(width: 28, height: 28).background(Circle().fill(.black.opacity(0.65))).foregroundStyle(.white)
                    }
                    .buttonStyle(.plain).padding(7).help("Delete this picture")
                }
            }
            Text(shot.title).font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(Theme.ink).lineLimit(1)
            // Rarity and time on their own lines, so narrow tiles never break words ("Com-mon", "1:24 P M").
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(shot.rarity).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.75)
            }
            Text(shot.date.formatted(date: .omitted, time: .shortened)).font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.muted.opacity(0.8)).lineLimit(1).fixedSize()
        }
        .frame(width: size, alignment: .leading)
        .onHover { hover = $0 }
        .help("\(shot.title) — \(shot.artist)")
    }
}

// MARK: - Soundmap-style building blocks (dark, rounded, green pills, Liquid Glass)

/// Soft green and purple glows behind the glass panels, like Soundmap's quest cards.
struct AppBackground: View {
    /// Falling snow (during the snow theme); off on the Settings page.
    var snow = true
    @ObservedObject var np = NowPlayingWatcher.shared
    @AppStorage("snowTheme") private var snowTheme = true
    var body: some View {
        ZStack {
            Theme.base
            RadialGradient(colors: [Theme.accent.opacity(0.16), .clear], center: .topLeading, startRadius: 20, endRadius: 520)
            RadialGradient(colors: [Color(red: 0.55, green: 0.32, blue: 0.95).opacity(0.14), .clear], center: .bottomTrailing, startRadius: 20, endRadius: 560)
            // Settings → Advanced → Now playing background (off unless switched on).
            if np.enabled && !np.colors.isEmpty {
                NowPlayingBackdrop(colors: np.colors).transition(.opacity)
            }
            if snow && SnowTheme.on(snowTheme) { Snowfall() }
        }
        .animation(.easeInOut(duration: 1.2), value: np.colors.isEmpty)
        .ignoresSafeArea()
    }
}

/// Soundmap's green pill: black rounded text on bright green (red when it stops something).
struct PillButtonStyle: ButtonStyle {
    var fill: Color = Theme.accent
    var ink: Color = .black
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .bold, design: .rounded))
            .foregroundStyle(ink)
            .lineLimit(1).fixedSize()      // never squeezed into a tall pill or "St / op" when the window is narrow
            .padding(.horizontal, 22).padding(.vertical, 10)
            .background(Capsule().fill(fill.opacity(configuration.isPressed ? 0.8 : 1)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A row of choices shown as pills; the chosen one is green.
struct OptionPills<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String
    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.self) { o in
                let on = o == selection
                Button { selection = o } label: {
                    Text(label(o))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(1).fixedSize()
                        .foregroundStyle(on ? Color.black : Theme.ink)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(on ? Theme.accent : Color.white.opacity(0.07)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// Chip-style toggle for rarity / genre lists: on = tinted with a tick, off = outlined and dimmed.
struct ChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: configuration.isOn ? "checkmark" : "plus").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(configuration.isOn ? Theme.ink : Theme.muted)
                configuration.label.font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(Capsule().fill(configuration.isOn ? Color.white.opacity(0.12) : Color.clear))
            .overlay(Capsule().strokeBorder(Color.white.opacity(configuration.isOn ? 0.18 : 0.10)))
            .opacity(configuration.isOn ? 1 : 0.55)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// Settings → Advanced → Self-check: re-read the saved screenshots with this build and show what changed.
struct SelfCheckView: View {
    @ObservedObject var e: Engine
    @State private var running = false
    @State private var done = 0
    @State private var total = 0
    @State private var results: [SelfCheck.Result] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Re-reads the saved game screenshots (\(SelfCheck.keep) at most, collected from debug/) with this version and compares each with the last accepted reading — so a change that breaks screen reading shows up here, not in a live run. It also runs after every build.")
                .font(.caption).subtle()
            HStack {
                Button(running ? "Checking \(done) of \(total)…" : "Run self-check") { run() }.disabled(running)
                if running { ProgressView(value: Double(done), total: Double(max(1, total))).frame(width: 140) }
                Spacer()
                let changed = results.filter(\.changed)
                if !results.isEmpty {
                    Text(changed.isEmpty ? "✓ \(results.count) screenshots read the same" : "\(changed.count) of \(results.count) read differently")
                        .font(.callout.weight(.semibold)).foregroundStyle(changed.isEmpty ? Theme.accent : .orange)
                }
                if !changed.isEmpty { Button("Accept as correct") { SelfCheck.accept(results); results = results.map { SelfCheck.Result(file: $0.file, now: $0.now, before: $0.now) } } }
                Button { NSWorkspace.shared.open(SelfCheck.folder) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help("Show the screenshots")
            }
            ForEach(results.filter(\.changed)) { r in
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.file).font(.caption.weight(.bold))
                    Text("Before: " + (r.before ?? "").replacingOccurrences(of: "\n", with: " · ")).font(.caption2).foregroundStyle(Theme.muted)
                    Text("Now: " + r.now.replacingOccurrences(of: "\n", with: " · ")).font(.caption2).foregroundStyle(.orange)
                }
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
            }
        }
    }
    private func run() {
        running = true; done = 0; total = 0
        let cats = e.cats, ol = e.openLabel, cl = e.collectLabel
        Task.detached(priority: .userInitiated) {
            let r = SelfCheck.run(cats: cats, openLabel: ol, collectLabel: cl) { d, t in
                DispatchQueue.main.async { done = d; total = t }
            }
            // First time (nothing accepted yet): these readings become the baseline.
            if !r.contains(where: \.changed) { SelfCheck.accept(r) }
            await MainActor.run { results = r; running = false }
        }
    }
}

/// Settings → Advanced → Snow theme (shown only until it ends).
struct SnowThemeSettings: View {
    @AppStorage("snowTheme") private var snowTheme = true
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Snow on the cards, Christmas lights and falling snow", isOn: $snowTheme)
            Text("Switches itself off on January 1, 2027. Snow stops falling and the lights stop twinkling when Reduce Motion is on.")
                .font(.caption).subtle()
        }
    }
}

/// Settings → Advanced → Now playing background.
struct NowPlayingSettings: View {
    @ObservedObject var np = NowPlayingWatcher.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Colour the background from the song you're playing", isOn: $np.enabled)
            Picker("Source", selection: $np.source) {
                ForEach(MusicSource.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(!np.enabled)
            if np.enabled {
                HStack(spacing: 8) {
                    ForEach(Array(np.colors.enumerated()), id: \.offset) { _, c in
                        Circle().fill(c).frame(width: 14, height: 14).overlay(Circle().strokeBorder(.white.opacity(0.2)))
                    }
                    Text(np.status).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            Text("Picks colours from the cover art and lets them drift, blurred, behind the app. A paused song keeps its colours while it's still loaded in the player. Now Playing uses whatever macOS reports, then Music or Spotify. Music and Spotify are only checked while they're open, and the first time macOS asks to let this app control them. For Spotify, the cover is loaded from Spotify's image server. When a player doesn't share its cover (streamed Apple Music songs), the song title and artist are looked up in Apple's iTunes search to find it. Nothing else is sent anywhere.")
                .font(.caption).subtle()
        }
    }
}

/// Settings → Alerts → Phone alerts.
struct PhoneAlertSettings: View {
    @ObservedObject var e: Engine
    @State private var test: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Also send alerts to my phone", isOn: $e.phoneOn)
            HStack {
                TextField("ntfy topic (a long, private name you make up)", text: $e.phoneTopic).textFieldStyle(.roundedBorder)
                Button("Send test") {
                    test = "Sending…"
                    PhoneAlert.send(e.phoneTopic, "Soundmap Stat Tools", "Phone alerts are working ✓") { ok in
                        test = ok ? "Sent ✓ — check your phone" : "Couldn't send. Check the topic and your connection."
                    }
                }
                .disabled(PhoneAlert.url(e.phoneTopic) == nil)
            }
            .disabled(!e.phoneOn)
            if let t = test { Text(t).font(.caption).foregroundStyle(Theme.muted) }
            Text("Install the free **ntfy** app on your phone and subscribe to the same topic. The alerts you switch on above (Epics, shinies, the bot stopping, being stuck…) are sent there too. Anyone who knows the topic name can read them, so make it hard to guess; nothing is sent while this is off.")
                .font(.caption).subtle()
        }
    }
}

/// Settings → Advanced → Backups.
struct BackupSettings: View {
    @State private var status: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Back up now") { run(nil) }
                Button("Export backup…") {
                    let p = NSSavePanel(); p.allowedContentTypes = [.zip]
                    p.nameFieldStringValue = "Soundmap Stat Tools backup \(DayStats.key(Date())).zip"
                    if p.runModal() == .OK, let u = p.url { run(u) }
                }
                Button { try? FileManager.default.createDirectory(at: Backup.folder, withIntermediateDirectories: true); NSWorkspace.shared.open(Backup.folder) } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless).help("Show backups in Finder")
                Spacer()
                if let s = status { Text(s).font(.caption).foregroundStyle(Theme.muted) }
            }
            Text("Zips your stats, showcase, XP, artist memory, event prizes and settings (not the debug screenshots). A backup is also made automatically the first time a new version opens; the newest 5 are kept.")
                .font(.caption).subtle()
        }
    }
    private func run(_ dest: URL?) {
        status = "Backing up…"
        DispatchQueue.global(qos: .userInitiated).async {
            let u = Backup.make(to: dest)
            DispatchQueue.main.async { status = u.map { "Saved \($0.lastPathComponent)" } ?? "Backup failed" }
        }
    }
}

enum SettingsCategory: String, CaseIterable, Identifiable {
    case quests = "Quests", trading = "Trading", drops = "Drops", selling = "Selling", alerts = "Alerts", shortcuts = "Shortcuts", advanced = "Advanced"
    var id: String { rawValue }
}

/// One action's shortcut: click it, then press the keys. ⌫ clears it.
struct ShortcutRow: View {
    @ObservedObject var e: Engine
    let action: HotkeyAction
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hint: String?

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                Text(hint ?? action.detail).font(.caption).foregroundStyle(hint == nil ? Theme.muted : Theme.pause)
            }
            Spacer()
            if Hotkeys.shared.failed.contains(action) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help("Another app already uses this shortcut. Pick a different one.")
            }
            Button(recording ? "Press keys…" : (e.shortcuts[action]?.label ?? "Not set")) {
                recording ? finish() : begin()
            }
            .buttonStyle(PillButtonStyle(fill: recording ? Theme.pause : Color.white.opacity(0.12), ink: recording ? .black : Theme.ink))
            if e.shortcuts[action] != nil && !recording {
                Button { e.setShortcut(nil, for: action) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted).help("Remove this shortcut")
            }
        }
        .onDisappear { finish() }
    }

    private func begin() {
        recording = true; hint = nil
        Hotkeys.shared.unregisterAll()          // so the keys already in use can be pressed and recorded
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ev in
            if ev.keyCode == 51 && ev.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                e.setShortcut(nil, for: action); finish(); return nil                     // Delete clears it
            }
            let sc = Shortcut(event: ev)
            if sc.needsModifier { hint = "Add ⌘, ⌥ or ⌃ — a plain key would stop it typing in other apps."; return nil }
            e.setShortcut(sc, for: action); finish(); return nil
        }
    }

    private func finish() {
        recording = false
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        e.refreshHotkeys()
    }
}

/// Every quest reward picture, newest first, with delete.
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
                            Text(s.1).font(.caption).foregroundStyle(Theme.muted)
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
            Circle().fill(Theme.panel)
                .shadow(color: tint.opacity(breathe && !reduceMotion ? 0.45 : 0.25), radius: hover || dropTarget ? 12 : 8)
                .animation(reduceMotion ? nil : .easeInOut(duration: 2.4).repeatForever(autoreverses: true), value: breathe)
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
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || (!fx.animated && !hover))) { t in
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
                    Text(title).font(.headline)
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
                Text(label).font(.subheadline.weight(.medium)).subtle()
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
    @State private var pulse = false
    var body: some View {
        ZStack {
            if on && !paused {
                Circle().fill(Color.green.opacity(0.35)).frame(width: 16, height: 16)
                    .scaleEffect(pulse ? 1.4 : 0.8).opacity(pulse ? 0 : 1)
                    .animation(.easeOut(duration: 1.2).repeatForever(autoreverses: false), value: pulse)
            }
            Circle().fill(paused ? Theme.pause : on ? Color.green : Color.secondary).frame(width: 9, height: 9)
        }
        .frame(width: 16, height: 16)
        .onAppear { pulse = true }
    }
}

// MARK: - UI

enum Page: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard", stats = "Stats", activity = "Activity", rewards = "Rewards", collection = "Collection", guide = "Guide", settings = "Settings"
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .dashboard: return .green
        case .activity: return .blue
        case .collection: return .purple
        case .guide: return .teal
        case .rewards: return .pink
        case .stats: return .orange
        case .settings: return .gray
        }
    }
    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.67percent"
        case .activity: return "list.bullet.rectangle.portrait"
        case .collection: return "square.grid.2x2"
        case .guide: return "book.fill"
        case .rewards: return "photo.on.rectangle.angled"
        case .stats: return "sparkles.rectangle.stack"
        case .settings: return "gearshape"
        }
    }
}

enum LogFilter: String, CaseIterable { case all = "All", quests = "Quests", trades = "Trades", drops = "Drops", problems = "Problems" }

struct ContentView: View {
    @ObservedObject var e = Engine.shared
    @AppStorage("lastPage") var lastPage = Page.dashboard.rawValue
    var page: Page? { Page(rawValue: lastPage) ?? .dashboard }
    var pageBinding: Binding<Page?> { Binding(get: { Page(rawValue: lastPage) ?? .dashboard }, set: { lastPage = ($0 ?? .dashboard).rawValue }) }
    @State var showAccount = false
    @State var logFilter: LogFilter = .all
    @State var settingsQuery = ""
    @State var headerWidth: CGFloat = 0
    @AppStorage("snowTheme") var snowTheme = true
    @State var settingsCategory: SettingsCategory = .quests
    @State var showSetup = false
    @State var showDev = false
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: pageBinding) { p in
                Label {
                    Text(p.rawValue)
                } icon: {
                    IconTile(icon: p.icon, color: p.color, size: 22)
                }
                .tag(p)
            }
            .safeAreaInset(edge: .bottom) { sidebarFooter }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            Group {
                switch page ?? .dashboard {
                case .dashboard: dashboard
                case .activity: activity
                case .collection: collection
                case .guide: GuidePage()
                case .rewards: RewardsPage(e: e)
                case .stats: StatsPage(e: e)
                case .settings: settings.searchable(text: $settingsQuery, placement: .toolbar, prompt: "Search settings")
                }
            }
            // One background behind every page, edge to edge (pages narrower than the window used to show bands).
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppBackground(snow: page != .settings))
            .navigationTitle((page ?? .dashboard).rawValue)
            .toolbar {
                if e.running {
                    ToolbarItem(placement: .primaryAction) {
                        Button { e.togglePause() } label: {
                            Label(e.paused ? "Resume" : "Pause", systemImage: e.paused ? "playpause.fill" : "pause.fill")
                        }
                        .help(e.paused ? "Resume" : "Pause\(e.shortcuts[.pause].map { " (\($0.label))" } ?? "")")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { e.toggle() } label: {
                        Label(e.running ? "Stop" : "Start", systemImage: e.running ? "stop.fill" : "play.fill")
                    }
                    .help(e.running ? "Stop\(e.shortcuts[.stop].map { " (\($0.label))" } ?? "")" : "Start")
                }
            }
        }
        .frame(minWidth: 880, minHeight: 640)
        .uiPolish(e: e, page: lastPage)        // polish.swift (does nothing if that file is removed)
        // First launch on a fresh install: the setup guide (also from Settings → Advanced).
        .sheet(isPresented: $showSetup) { SetupGuide(e: e) { showSetup = false } }
        .sheet(isPresented: $showDev) { DevModeView(e: e) { showDev = false } }
        .onAppear { if !Store.bool("setupDone", false) && e.lifeQuests == 0 { showSetup = true } }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            e.refreshPermissions()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if !(e.screenOK && e.axOK) { e.refreshPermissions() }
            e.pruneRewards()
            e.scheduleTick()
            if Int(Date().timeIntervalSince1970) % 3600 < 2 { Task { await e.checkForUpdate() } }
        }
        .onAppear { e.publishWidget(force: true); e.checkNotifyPermission(); e.refreshHotkeys(); Task { await e.checkForUpdate() } }
    }

    // MARK: sidebar footer (account)

    var sidebarFooter: some View {
        Button { showAccount.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.fill").font(.system(size: 28)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Statistics").font(.callout.weight(.semibold))
                    Text("\(fmt(e.lifeQuests)) quests").font(.caption).subtle()
                }
                Spacer()
                Image(systemName: "chevron.up").font(.caption).subtle()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(contrast == .increased ? 0.12 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10).padding(.top, 10)
        .popover(isPresented: $showAccount, arrowEdge: .trailing) { account }
        .safeAreaInset(edge: .top) {
            if let u = e.updateAvailable {
                Button { NSWorkspace.shared.open(u.url) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(.black)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Version \(u.version) is out").font(.callout.weight(.semibold)).foregroundStyle(.black)
                            Text("Download from GitHub").font(.caption).foregroundStyle(.black.opacity(0.7))
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10).padding(.top, 8)
                .help("Opens the release page. Install it the same way as before; your settings and permissions are kept.")
            }
        }
        .safeAreaInset(edge: .bottom) {
            Text(appVersionText).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.bottom, 8).padding(.top, 4)
                .textSelection(.enabled)
                .help("Installed build — changes every time the app is updated")
        }
    }

    var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        // build is yyyyMMdd.HHmm → show it as a readable release time
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd.HHmm"
        if let d = f.date(from: b) {
            return "Version \(v) · \(d.formatted(.dateTime.month(.abbreviated).day().hour().minute()))"
        }
        return "Version \(v) (\(b))"
    }

    // MARK: dashboard

    /// Fits the window without scrolling: status and the live quest on top, totals and controls in the
    /// middle (that part alone scrolls if the window is very small), reward pictures pinned at the bottom.
    var dashboard: some View {
        VStack(alignment: .leading, spacing: 14) {
            header.zIndex(5)
            if SnowTheme.on(snowTheme) { LightString().padding(.top, -8).padding(.bottom, -2) }
            if !(e.screenOK && e.axOK) { permissionBanner }
            nowStrip
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 14) {
                            (e.mode == .quests ? AnyView(questTotals) : AnyView(dropTotals)).frame(minWidth: 300, maxWidth: .infinity)
                            (e.mode == .quests ? AnyView(controls) : AnyView(nextUp)).frame(minWidth: 380, maxWidth: .infinity)
                        }
                        VStack(spacing: 14) {
                            (e.mode == .quests ? AnyView(questTiles) : AnyView(dropTotals))
                            (e.mode == .quests ? AnyView(controls) : AnyView(nextUp))
                        }
                    }
                    if e.mode == .drops { dropControlsCard }
                    if !e.running, let r = e.runs.last { lastRunCard(r) }
                    ribbon
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity)
            rewardsStrip
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .frame(maxWidth: 1100, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
    }

    // MARK: now — what the bot is doing, how far the quest is, and when the next action happens

    var nowStrip: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(alignment: .center, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(nowTitle).font(Theme.display(19)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.tail)
                        if e.mode == .quests, e.running, e.questStep >= 2, e.questNeeded > 0 {
                            Text("\(min(e.questAdded, e.questNeeded)) of \(e.questNeeded) songs")
                                .font(.callout.monospacedDigit()).foregroundStyle(Theme.muted).lineLimit(1).fixedSize().layoutPriority(1)
                        }
                    }
                    if e.mode == .quests { questSteps } else {
                        Text(e.running ? e.phaseText : "Press Start to open drops").font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Rectangle().fill(Theme.hairline).frame(width: 1, height: 58)
                countdowns(ctx.date).frame(width: 250, alignment: .leading)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .surface()
        }
    }

    /// Narrow windows: the quest totals as one row of figures instead of a tall card.
    var questTiles: some View {
        let tiles: [(String, Int, Int)] = [("Quests", e.lifeQuests, e.questsDone), ("Per hour", e.questsPerHour ?? -1, 0), ("Merged", e.lifeMerged, e.songsMerged),
                                          ("Trades", e.lifeTrades, e.tradesDone), ("Offers", e.lifeOffers, e.offersPosted),
                                          ("Sold", e.lifeSold, 0)] + (e.traderPlus ? [("Re-rolls", e.lifeRerolls, e.rerollsDone)] : [])
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(tiles, id: \.0) { t in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.1 < 0 ? "–" : fmt(t.1)).font(Theme.display(t.0 == "Quests" ? 30 : 22)).monospacedDigit().foregroundStyle(Theme.ink)
                            .lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
                        HStack(spacing: 4) {
                            Text(t.0).foregroundStyle(Theme.muted)
                            if t.2 > 0 { Text("+\(t.2)").foregroundStyle(Theme.accent).monospacedDigit() }
                        }
                        .font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(rateText).font(.caption).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .surface()
    }

    var nowTitle: String {
        guard e.running else { return "Not running" }
        if e.mode == .quests, !e.questTitle.isEmpty, e.questStep > 0 { return e.questTitle }
        return e.mode == .quests ? e.questStatus : e.phaseText
    }

    /// Open → Add songs → Unlock → Merge, with the songs bar filling inside "Add songs".
    var questSteps: some View {
        let names = ["Open quest", "Add songs", "Unlock", "Merge"]
        let step = e.running ? e.questStep : 0
        let songs = e.questNeeded > 0 ? Double(min(e.questAdded, e.questNeeded)) / Double(e.questNeeded) : 0
        return HStack(spacing: 6) {
            ForEach(0..<names.count, id: \.self) { i in
                let n = i + 1
                let fill: Double = step > n ? 1 : (step == n ? (n == 2 ? max(songs, 0.08) : 0.5) : 0)
                VStack(alignment: .leading, spacing: 5) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule().fill(Theme.accent).frame(width: g.size.width * fill)
                                .animation(.easeOut(duration: 0.25), value: fill)
                        }
                    }
                    .frame(height: 6)
                    Text(names[i]).font(.caption.weight(step == n ? .bold : .regular))
                        .foregroundStyle(step >= n ? Theme.ink : Theme.muted).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step == 0 ? "No quest in progress" : "Quest step \(step) of 4: \(names[step - 1])")
    }

    /// The soonest scheduled action in big type, with the other timers under it.
    func countdowns(_ now: Date) -> some View {
        let timers = e.scheduledActions()
        let next = e.running ? timers.filter { $0.at > now }.min { $0.at < $1.at } : nil
        return VStack(alignment: .leading, spacing: 4) {
            Text(next.map { "Next: \($0.name.lowercased())" } ?? (e.running ? "Next action" : "Next action when running"))
                .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            Text(next.map { clock($0.at.timeIntervalSince(now)) } ?? (e.running ? "Now" : "--:--"))
                .font(Theme.display(28)).monospacedDigit().foregroundStyle(next == nil && e.running ? Theme.accent : Theme.ink)
                .lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText(countsDown: true))
            let others = timers.filter { $0.name != next?.name }
            let label = { (t: (name: String, at: Date)) in
                e.running ? "\(t.name) \(t.at <= now ? "due" : clock(t.at.timeIntervalSince(now)))" : idleTimerText(t.name) }
            // One line when it fits, otherwise one timer per line (never cut off at the card's edge).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { ForEach(others, id: \.name) { t in Text(label(t)).lineLimit(1).fixedSize() } }
                VStack(alignment: .leading, spacing: 2) { ForEach(others, id: \.name) { t in Text(label(t)).lineLimit(1).minimumScaleFactor(0.8) } }
            }
            .font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
        }
    }

    func idleTimerText(_ name: String) -> String {
        switch name {
        case "Inbox": return "Inbox every \(e.inboxEvery) min"
        case "Offers": return "Offers every \(e.listEvery) min"
        default: return name
        }
    }

    func clock(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded(.up)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Status on the left, mode and the one primary action on the right. No card around it.
    /// The header in one row when there's room; on a narrow window the controls move to a second row so
    /// the status text, XP circle and buttons keep their size.
    var header: some View {
        Group {
            // Room needed for one row grows with what's showing: Pause/Resume while running, the Double XP timer.
            let oneRow: CGFloat = 900 + (e.running ? 120 : 0) + (XPTracker.shared.doubleActive ? 170 : 0) + (e.mode == .drops ? 110 : 0)
            if headerWidth >= oneRow || headerWidth == 0 {
                HStack(alignment: .center, spacing: 14) { headerStatus; Spacer(minLength: 8); XPSphere(); headerControls }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 14) { headerStatus; Spacer(minLength: 8); XPSphere() }
                        .zIndex(1)      // the hover card opens over the controls row, not under it
                    HStack(spacing: 10) {
                        if headerWidth < 600 { headerControls } else { Spacer(minLength: 0); headerControls }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
    }

    private var headerStatus: some View {
        HStack(alignment: .center, spacing: 14) {
            StatusDot(on: e.running, paused: e.paused)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.paused ? "Paused" : e.running ? "Running" : "Stopped")
                    .font(Theme.display(26)).foregroundStyle(e.paused ? Theme.pause : Theme.ink).lineLimit(1).fixedSize()
                Text(e.running ? e.phaseText : "\(e.mode.rawValue) mode, ready to start\(e.shortcuts[.stop].map { " · \($0.label) stops" } ?? "")\(e.shortcuts[.pause].map { ", \($0.label) pauses" } ?? "")")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
                    .help(e.running ? e.phaseText : "")
            }
        }
        .layoutPriority(1)
    }

    @ViewBuilder private var headerControls: some View {
            OptionPills(options: Mode.allCases, selection: $e.mode) { $0.rawValue }
                .padding(4).glassEffect(.regular, in: Capsule())
                .snowCap(20)
                .disabled(e.running).opacity(e.running ? 0.6 : 1)
            if e.mode == .drops {
                Button("Test scan") { e.testScan() }.buttonStyle(PillButtonStyle(fill: Color.white.opacity(0.12), ink: Theme.ink)).disabled(e.running)
                    .lineLimit(1).fixedSize()
            }
            if e.running {
                Button(e.paused ? "Resume" : "Pause") { e.togglePause() }
                    .buttonStyle(PillButtonStyle(fill: e.paused ? Theme.accent : Theme.pause, ink: .black))
                    .help(e.shortcuts[.pause].map { "Pause or resume (\($0.label))" } ?? "Pause or resume")
            }
            Button(e.running ? "Stop" : "Start") { e.toggle() }
                .buttonStyle(PillButtonStyle(fill: e.running ? Theme.stop : Theme.accent, ink: e.running ? .white : .black))
                .snowCap(20)
                .keyboardShortcut(.defaultAction)
    }

    var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Screen Recording and Accessibility need to be allowed for Soundmap Stat Tools.")
                Spacer()
                Button("Open Settings") { e.requestPermissions() }
                Button("Relaunch") { e.relaunch() }
            }
            if e.runningFromDownloads {
                Text("This copy is running from Downloads, so macOS won't keep its permissions. Quit it, move Soundmap Stat Tools to your Applications folder, and open it from there.")
                    .font(.callout).foregroundStyle(.orange)
            } else {
                HStack(spacing: 12) {
                    Text("Already switched on in Settings? macOS may be remembering an older copy of the app.")
                        .font(.callout).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Reset and ask again") { e.resetPermissions() }
                }
            }
        }
        .padding(14)
        .surface()
    }

    // MARK: quick controls

    var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Controls").font(Theme.heading).foregroundStyle(Theme.ink)
            controlRow("Check inbox") {
                OptionPills(options: [0, 1, 3, 5, 10, 15, 30],
                            selection: Binding(get: { e.inboxOn ? e.inboxEvery : 0 },
                                               set: { v in if v == 0 { e.inboxOn = false } else { e.inboxOn = true; e.inboxEvery = v } })) { $0 == 0 ? "Off" : "\($0) min" }
            }
            controlRow("Post offers") {
                OptionPills(options: [0, 2, 4, 10, 20, 30],
                            selection: Binding(get: { e.listOn ? e.listEvery : 0 },
                                               set: { v in if v == 0 { e.listOn = false } else { e.listOn = true; e.listEvery = v } })) { $0 == 0 ? "Off" : "\($0) min" }
            }
            controlRow("Offers per visit") {
                OptionPills(options: Array(Set([1, 2, 3, 5, 10, 15, 20, e.offersPerVisit])).sorted(), selection: $e.offersPerVisit) { "\($0)" }
            }
            controlRow("Re-check quests") {
                OptionPills(options: Array(Set([0, 1, 3, 5, 10, 30, e.questRetryMin])).sorted(), selection: $e.questRetryMin) { $0 == 0 ? "Constant" : "\($0) min" }
            }
            controlRow("Patience") {
                OptionPills(options: Speed.allCases, selection: $e.speed) { $0.rawValue }
                Text(e.speed == .rapid ? "Barely waits — best on a fast phone and connection" : e.speed == .fast ? "Quick, for a fast connection" : e.speed == .balanced ? "Waits for each screen to load" : "Extra time for a slow connection")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
            }
            controlRow("Clicks") {
                OptionPills(options: ClickSpeed.allCases, selection: $e.clickSpeed) { $0.rawValue }
                Text(e.clickSpeed == .instant ? "Jumps and taps at once" : e.clickSpeed == .quick ? "Jumps and taps in ~35 ms" : "Original speed (~130 ms a tap)")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
            }
            controlRow("Autoclick songs") {
                OptionPills(options: [false, true], selection: $e.autoAddSongs) { $0 ? "On" : "Off" }
                Text(e.autoAddSongs ? "Adds several checked songs to a quest in one burst" : "One song per look at the list")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
            }
            controlRow("Trader+") {
                OptionPills(options: [false, true], selection: $e.traderPlus) { $0 ? "On" : "Off" }
                if e.traderPlus {
                    Text("Re-roll until Trade with").foregroundStyle(Theme.muted).padding(.leading, 8)
                    OptionPills(options: Array(Set([3, 4, 5, 8, 10, e.tradeMaxPeople])).sorted(), selection: $e.tradeMaxPeople) { "\($0)" }
                }
            }
            if e.traderPlus {
                controlRow("Finish first") {
                    OptionPills(options: [false, true], selection: $e.traderFinishFirst) { $0 ? "On" : "Off" }
                    Text(e.traderFinishFirst ? "Merges quests you have the songs for, re-rolls the rest" : "Re-rolls every quest straight away")
                        .font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
                }
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(spacing: 18) {
                Label(e.readyQuestsSeen == 0 ? "No quests ready" : "\(e.readyQuestsSeen) ready to claim", systemImage: "checkmark.circle")
                if e.rememberedQuests > 0 { Label("\(e.rememberedQuests) quests remembered", systemImage: "brain") }
                Label(e.shinySongs.isEmpty ? "No shinies seen" : "\(e.shinySongs.count) shinies protected", systemImage: "sparkles")
                if !e.tapFixes.isEmpty { Label("\(e.tapFixes.count) tap fix\(e.tapFixes.count == 1 ? "" : "es") learned", systemImage: "brain.head.profile") }
                if e.popupsHandled > 0 { Label("\(e.popupsHandled) error popup\(e.popupsHandled == 1 ? "" : "s") handled", systemImage: "exclamationmark.bubble") }
                if let ev = e.eventBanner { Label(ev, systemImage: "calendar") }
            }
            .font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
            if e.running, let w = e.waitUntil {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Label("\(e.waitReason) \(max(0, Int(w.timeIntervalSince(ctx.date).rounded(.up)))) s left", systemImage: "wifi.exclamationmark")
                        .font(.callout).foregroundStyle(Theme.pause).lineLimit(1)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
    }

    /// Drops-only quick controls: when the run ends, price limit, coin reserve and time limit.
    @ViewBuilder var dropControls: some View {
        controlRow("Stop") {
            OptionPills(options: DropStop.allCases, selection: $e.dropStop) { $0.short }
        }
        if e.dropStop != .never {
            controlRow(e.dropStop == .cooldown ? "Pulls left" : "Pulls") {
                OptionPills(options: Array(Set([10, 25, 50, 100, 250] + (e.maxDrops > 0 ? [e.maxDrops] : []))).sorted(), selection: $e.maxDrops) { "\($0)" }
                Stepper("Pulls", value: $e.maxDrops, in: 1...10_000).labelsHidden()
                Text(dropStopNote).font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
            }
        }
        controlRow("Price limit") {
            OptionPills(options: Array(Set([100, 250, 500, 1_000, 2_500, e.maxCost])).sorted(), selection: $e.maxCost) { fmt($0) }
            Text("coins a drop").font(.callout).foregroundStyle(Theme.muted).padding(.leading, 6)
        }
        controlRow("Keep coins") {
            OptionPills(options: Array(Set([0, 1_000, 5_000, 10_000, 25_000, e.keepCoins])).sorted(), selection: $e.keepCoins) { $0 == 0 ? "Off" : fmt($0) }
            Text(e.keepCoins == 0 ? "Can spend down to 0" : "Stops before going below this").font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
        }
        controlRow("Time limit") {
            OptionPills(options: Array(Set([0, 15, 30, 60, 120, e.dropMinutes])).sorted(), selection: $e.dropMinutes) { $0 == 0 ? "Off" : $0 >= 60 && $0 % 60 == 0 ? "\($0 / 60) h" : "\($0) min" }
        }
    }

    var dropControlsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Controls").font(Theme.heading).foregroundStyle(Theme.ink)
            dropControls
            controlRow("Patience") {
                OptionPills(options: Speed.allCases, selection: $e.speed) { $0.rawValue }
            }
            controlRow("Clicks") {
                OptionPills(options: ClickSpeed.allCases, selection: $e.clickSpeed) { $0.rawValue }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
    }

    var dropStopNote: String {
        if e.dropStop == .pulls { return e.running ? "\(e.dropsThisRun) of \(e.maxDrops) pulled" : "Stops after \(e.maxDrops) pulls" }
        if let c = e.gameCooldown, c > 0 { return "Filled in from the hourglass: \(c) left" }
        return e.gameCooldown == nil ? "Filled in from the hourglass once Drops starts" : "No cooldown running right now"
    }

    func controlRow<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(label).foregroundStyle(Theme.muted).lineLimit(1).frame(width: 120, alignment: .leading)
                content()
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(label).foregroundStyle(Theme.muted).lineLimit(1)
                FlowLayout(spacing: 8) { content() }
            }
        }
    }

    // MARK: activity ribbon — the one bold element: every action as a tick on a 15-minute timeline

    /// What the last run did, shown while stopped.
    func lastRunCard(_ r: RunSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Last run").font(Theme.heading).foregroundStyle(Theme.ink)
                Text("\(r.mode) · \(r.start.formatted(date: .abbreviated, time: .shortened)) · \(r.durationText)")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
                if r.perHour > 0 { Text("\(fmt(r.perHour)) quests/hour").font(.callout.monospacedDigit()).foregroundStyle(Theme.muted) }
            }
            if r.parts.isEmpty {
                Text("Nothing was done in that run.").font(.callout).foregroundStyle(Theme.muted)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 22) { ForEach(r.parts, id: \.0) { runStat($0.1, $0.0) } }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)], alignment: .leading, spacing: 10) {
                        ForEach(r.parts, id: \.0) { runStat($0.1, $0.0) }
                    }
                }
            }
            HStack(spacing: 10) {
                Text(r.why).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
                if let h = r.health, let t = r.healthText {
                    HStack(spacing: 5) {
                        Circle().fill(h >= 85 ? Theme.accent : h >= 60 ? Theme.pause : Theme.stop).frame(width: 7, height: 7)
                        Text(t).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    .help("100 is a clean run. Misreads, unknown screens, refused taps and recoveries lower it, per hour of running.")
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
    }

    func runStat(_ n: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(fmt(n)).font(Theme.display(22)).foregroundStyle(Theme.ink).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
        }
    }

    var ribbon: some View {
        TimelineView(.periodic(from: .now, by: 3)) { ctx in
            let span: TimeInterval = 15 * 60
            let start = ctx.date.addingTimeInterval(-span)
            let recent = e.events.filter { $0.date >= start }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Last 15 minutes").font(Theme.heading).foregroundStyle(Theme.ink)
                    Spacer()
                    Text(recent.isEmpty ? "Nothing yet" : "\(recent.count) actions")
                        .font(.callout.monospacedDigit()).foregroundStyle(Theme.muted)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                        ForEach(recent) { ev in
                            let x = CGFloat(ev.date.timeIntervalSince(start) / span) * g.size.width
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(ev.kind.color)
                                .frame(width: 3, height: ev.kind == .skip || ev.kind == .other ? 12 : (ev.kind == .problem ? 30 : 22))
                                .position(x: min(max(x, 2), g.size.width - 2), y: g.size.height / 2)
                                .help(ev.text)
                        }
                    }
                }
                .frame(height: 34)
                HStack(spacing: 16) {
                    ForEach([EventKind.claim, .merge, .trade, .offer, .sell, .reroll, .skip, .problem], id: \.self) { k in
                        HStack(spacing: 5) {
                            Circle().fill(k.color).frame(width: 7, height: 7)
                            Text(k.rawValue).font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    Spacer()
                    Text("now").font(.caption).foregroundStyle(Theme.muted)
                }
            }
            .padding(18)
            .surface()
        }
    }

    // MARK: totals (left column)

    var questTotals: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Quests completed").font(Theme.heading).foregroundStyle(Theme.ink)
            Text(fmt(e.lifeQuests))
                .font(Theme.display(42)).monospacedDigit().foregroundStyle(Theme.ink)
                .lineLimit(1).minimumScaleFactor(0.5)
                .contentTransition(.numericText()).animation(.spring, value: e.lifeQuests)
                .padding(.top, 6)
            Text(rateText).font(.callout).foregroundStyle(Theme.muted).padding(.bottom, 8)
            row("Quests per hour", e.questsPerHour.map(fmt) ?? "–", e.questsPerHour == nil && e.running ? "after the first quest" : nil)
            row("Songs merged", fmt(e.lifeMerged), e.songsMerged > 0 ? "+\(e.songsMerged)" : nil)
            row("Trades", fmt(e.lifeTrades), e.tradesDone > 0 ? "+\(e.tradesDone)" : nil)
            row("Offers posted", fmt(e.lifeOffers), e.offersPosted > 0 ? "+\(e.offersPosted)" : nil)
            row("Rewards sold", fmt(e.lifeSold), nil)
            if e.traderPlus { row("Re-rolls", fmt(e.lifeRerolls), e.rerollsDone > 0 ? "+\(e.rerollsDone)" : nil) }
            row("Quests skipped this run", "\(e.questsSkipped)", nil, last: true)
        }
        .padding(18)
        .surface()
    }

    var rateText: String {
        guard e.running, let started = e.runStartedAt, e.questsDone > 0 else {
            return e.questsDone > 0 ? "\(e.questsDone) this run" : "None yet this run"
        }
        let hours = max(Date().timeIntervalSince(started) / 3600, 1.0 / 60)
        return "\(e.questsDone) this run, about \(Int((Double(e.questsDone) / hours).rounded())) an hour"
    }

    var dropTotals: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Coins").font(Theme.heading).foregroundStyle(Theme.ink)
            Text(e.balance.map(fmt) ?? "Read after the first scan")
                .font(e.balance == nil ? .title3 : Theme.display(48)).monospacedDigit()
                .foregroundStyle(e.balance == nil ? Theme.muted : Theme.ink).padding(.top, 6)
            Text(e.diamonds.map { "\(fmt($0)) diamonds" } ?? " ").font(.callout).foregroundStyle(Theme.muted).padding(.bottom, 14)
            row("Spent this run", fmt(e.spent), e.budget > 0 ? "of \(fmt(e.budget))" : nil)
            row("Pulls this run", "\(e.drops)", e.avgCycle.map { String(format: "%.1f s each", $0) })
            row("Sold this run", "+\(fmt(e.soldCoins))", "\(e.soldCount) cards")
            row("Cooldown", cooldownValue, nil, last: true)
        }
        .padding(18)
        .surface()
    }

    var cooldownValue: String {
        switch e.cooldownSource {
        case .game: return e.gameCooldown.map { $0 > 0 ? "\($0) left" : "None" } ?? "Unknown"
        case .counters: return e.onCooldown ? "On cooldown" : "None"
        }
    }

    func row(_ label: String, _ value: String, _ extra: String?, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 8)
                if let extra { Text(extra).font(.callout.monospacedDigit()).foregroundStyle(Theme.accent).lineLimit(1).fixedSize() }
                Text(value).font(Theme.figure).monospacedDigit().foregroundStyle(Theme.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .frame(minWidth: 56, alignment: .trailing).layoutPriority(1)
            }
            .padding(.vertical, 7)
            if !last { Rectangle().fill(Theme.hairline).frame(height: 1) }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: next up (right column)

    var nextUp: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: 0) {
                Text("Next up").font(Theme.heading).foregroundStyle(Theme.ink).padding(.bottom, 10)
                nextRow("Now", e.running ? (e.questTitle.isEmpty ? e.phaseText : e.questTitle) : "Idle",
                        progress: e.questNeeded > 0 ? Double(min(e.questAdded, e.questNeeded)) / Double(e.questNeeded) : nil)
                if e.mode == .quests {
                    nextRow("Ready to claim", e.readyQuestsSeen == 0 ? "None seen" : "\(e.readyQuestsSeen) quests")
                    nextRow("Inbox check", timer(e.inboxOn, e.nextInbox, ctx.date))
                    nextRow("Market offers", timer(e.listOn, e.nextList, ctx.date))
                    if e.traderPlus { nextRow("Trader+", e.rerollBlocked ? "Paused — the free re-rolls popup kept appearing" : "Re-rolls to Trade with \(e.tradeMaxPeople) or fewer\(e.tradeQuestsOpen > 0 ? " · \(e.tradeQuestsOpen) trade quests open" : "")") }
                } else {
                    nextRow("Price limit", "\(fmt(e.maxCost)) coins per drop")
                    nextRow("Selling", e.autoSell ? "Cards worth \(fmt(e.sellAt)) or more" : "Off")
                }
                nextRow("Shinies protected", e.shinySongs.isEmpty ? "None seen yet" : "\(e.shinySongs.count) remembered, \(e.shiniesProtected) kept out of trades")
                nextRow("Event", e.eventBanner ?? "None seen", last: true)
            }
            .padding(18)
            .surface()
        }
    }

    func timer(_ on: Bool, _ at: Date, _ now: Date) -> String {
        if !on { return "Off" }
        if !e.running { return "When running" }
        if at <= now { return "Due now" }
        let s = Int(at.timeIntervalSince(now))
        return String(format: "In %d:%02d", s / 60, s % 60)
    }

    func nextRow(_ label: String, _ value: String, progress: Double? = nil, last: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.85)
                    .frame(width: 140, alignment: .leading)
                Text(value).foregroundStyle(Theme.ink).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 9)
            if let progress { ProgressView(value: progress).tint(Theme.accent).padding(.bottom, 8) }
            if !last { Rectangle().fill(Theme.hairline).frame(height: 1) }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: rewards strip

    var rewardsStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Quest rewards").font(Theme.heading).foregroundStyle(Theme.ink)
                Spacer()
                if !e.rewardShots.isEmpty {
                    Button("See all \(e.rewardShots.count)") { lastPage = Page.rewards.rawValue }.buttonStyle(.link)
                }
            }
            if e.rewardShots.isEmpty {
                Text("Pictures of the songs you get from quests appear here. They're kept until the app quits.")
                    .font(.callout).foregroundStyle(Theme.muted)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(e.rewardShots.prefix(20)) { shot in
                            RewardThumb(shot: shot, color: e.color(rarity: shot.rarity), size: 96) { e.deleteReward(shot) }
                        }
                    }
                }
            }
        }
        .padding(18)
        .surface()
    }

    var counterText: String {
        func part(_ n: String, _ since: Int, _ len: Int) -> String {
            since < 0 ? "\(n): none yet" : since >= len ? "\(n): ready" : "\(n): \(len - since) left"
        }
        return part("Epic", e.sinceEpic, e.epicCooldown) + ", " + part("Lyrics", e.sinceLyric, e.lyricCooldown)
    }

    // MARK: activity

    func kind(_ line: String) -> (String, Color) {
        let l = line.lowercased()
        if line.contains("⚠︎") || l.contains("recovering") || l.contains("error") || l.contains("couldn't") { return ("exclamationmark.triangle.fill", .orange) }
        if line.contains("✓") { return ("checkmark.circle.fill", .green) }
        if line.contains("★") { return ("star.fill", .pink) }
        if line.contains("🤝") || l.contains("trade") || l.contains("offer") || l.contains("inbox") || l.contains("market") { return ("arrow.left.arrow.right.circle.fill", .blue) }
        if l.contains("quest") || l.contains("merg") || l.contains("re-roll") { return ("list.clipboard.fill", .purple) }
        if l.contains("drop") || l.contains("collect") || l.contains("sell") { return ("music.note", .teal) }
        if line.contains("⌛") { return ("hourglass", .purple) }
        return ("circle.fill", .gray)
    }

    func logRow(_ line: String) -> some View {
        let (icon, color) = kind(line)
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color.readable(scheme, contrast)).frame(width: 18)
            Text(parts.first ?? "").font(.caption.monospacedDigit()).subtle()
            Text(parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "").font(.callout)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    func matches(_ line: String) -> Bool {
        let l = line.lowercased()
        switch logFilter {
        case .all: return true
        case .quests: return l.contains("quest") || l.contains("merg") || l.contains("re-roll") || l.contains("skipping")
        case .trades: return line.contains("🤝") || l.contains("trade") || l.contains("offer") || l.contains("inbox") || l.contains("market")
        case .drops: return l.contains("drop") || l.contains("collect") || l.contains("sell") || l.contains("balance")
        case .problems: return kind(line).0 == "exclamationmark.triangle.fill"
        }
    }

    var activity: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                OptionPills(options: LogFilter.allCases, selection: $logFilter) { $0.rawValue }
                    .padding(4).glassEffect(.regular, in: Capsule())
                Spacer()
                RoundIconButton(icon: "doc.text", label: "Open the log file") { NSWorkspace.shared.open(Debug.logURL) }
                RoundIconButton(icon: "photo.on.rectangle", label: "Snapshots: screens the bot saved when something went wrong") { NSWorkspace.shared.open(Debug.folder) }
                RoundIconButton(icon: "trash", label: "Clear the activity list") { e.log.removeAll() }
            }
            let lines = e.log.filter(matches)
            Group {
                if lines.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "list.bullet.rectangle.portrait").font(.system(size: 34)).foregroundStyle(Theme.muted)
                        Text("No activity yet").font(Theme.display(22)).foregroundStyle(Theme.ink)
                        Text("Press Start, or choose another filter.").foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(lines.prefix(400).enumerated()), id: \.offset) { i, line in
                                logRow(line).padding(.vertical, 7).padding(.horizontal, 16)
                                if i < min(lines.count, 400) - 1 { Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 44) }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .surface()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: account popover

    var account: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.fill").font(.system(size: 40)).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Statistics").font(.headline)
                    Text("Since \(Date(timeIntervalSince1970: e.lifeSince).formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).subtle()
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                GridRow { stat("Quests completed", fmt(e.lifeQuests)); stat("Songs merged", fmt(e.lifeMerged)) }
                GridRow { stat("Trades done", fmt(e.lifeTrades)); stat("People traded with", fmt(e.traders.count)) }
                GridRow { stat("Offers posted", fmt(e.lifeOffers)); stat("Quest re-rolls", fmt(e.lifeRerolls)) }
                GridRow { stat("Lucky gems claimed", fmt(e.luckyGems)); stat("Sold from quests", fmt(e.lifeSold)) }
                GridRow { stat("Songs pulled", fmt(e.lifePulls)); stat("Total spent", fmt(e.lifeSpent)) }
                GridRow { stat("Cards sold", fmt(e.lifeSold)); stat("Coins from selling", "+" + fmt(e.lifeSoldCoins)) }
                GridRow {
                    stat("Net coins", (e.lifeSoldCoins - e.lifeSpent >= 0 ? "+" : "") + fmt(e.lifeSoldCoins - e.lifeSpent))
                    stat("Unique songs", fmt(Set(e.history.compactMap { songKey($0.title, $0.artist) }).count))
                }
            }
            if e.bestSale > 0 {
                Text("Best sale: \(fmt(e.bestSale)) — \(e.bestSaleName)").font(.caption).subtle()
            }
            let keptTotal = e.cats.rarities.filter { $0.keep == true }.reduce(0) { $0 + (e.rarityCounts[$1.name] ?? 0) }
            Text("Rare finds: \(keptTotal)").font(.callout.weight(.semibold))
            FlowChips(items: e.cats.rarities.map(\.name).filter { (e.rarityCounts[$0] ?? 0) > 0 }) { r in
                Chip(text: r, color: e.color(rarity: r), count: e.rarityCounts[r], icon: "diamond.fill")
            }
        }
        .padding(18).frame(width: 400)
    }

    func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).subtle()
            Text(value).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
        }
    }

    // MARK: collection

    var collection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HistoryCard(e: e)
                ArtistMetersCard()
                // Side by side when there's room, stacked on a narrow window.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        RecentRunsCard(runs: e.runs).frame(minWidth: 320)
                        ValuableSongsCard(e: e).frame(minWidth: 320)
                    }
                    VStack(spacing: 16) {
                        RecentRunsCard(runs: e.runs)
                        ValuableSongsCard(e: e)
                    }
                }
                economicsCard
                HStack(alignment: .top, spacing: 16) {
                    breakdown("Rarity", e.cats.rarities.map(\.name), e.rarityCounts, icon: "diamond.fill") { e.color(rarity: $0) }
                    breakdown("Genre", e.cats.genres.map(\.name), e.genreCounts, icon: "music.note") { e.color(genre: $0) }
                }
                HStack {
                    Text("Rarities and genres come from a list you can edit.").font(.caption).subtle()
                    Spacer()
                    Button("Edit list…") { e.editCategories() }
                    Button("Reload") { e.reloadCategories() }
                }
            }
            .padding(20)
        }
    }

    var economicsCard: some View {
        Card(title: "Coin economics", icon: "coin", tint: .yellow) {
            if e.economics.isEmpty {
                Text("Fills in as the bot pulls. Shows what each rarity costs and sells for, so you can see which drops lose coins.")
                    .font(.caption).subtle()
            } else {
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 8) {
                    GridRow {
                        ForEach(["Rarity", "Pulls", "Avg cost", "Avg sell", "Net if sold"], id: \.self) {
                            Text($0).font(.caption.weight(.semibold)).subtle()
                        }
                    }
                    Divider().gridCellColumns(5)
                    ForEach(e.economics) { row in
                        GridRow {
                            Chip(text: row.rarity, color: e.color(rarity: row.rarity), icon: "diamond.fill")
                            Text("\(row.pulls)").monospacedDigit()
                            Text(row.avgCost.map(fmt) ?? "—").monospacedDigit()
                            Text(row.avgSell.map(fmt) ?? "—").monospacedDigit()
                            Text(row.net.map { ($0 >= 0 ? "+" : "") + fmt($0) } ?? "—").monospacedDigit().bold()
                                .foregroundStyle(((row.net ?? 0) >= 0 ? Color.green : Color.red).readable(scheme, contrast))
                        }
                    }
                }
                Text("from \(fmt(e.history.count)) recorded pulls").font(.caption).subtle()
            }
        }
    }

    func breakdown(_ title: String, _ names: [String], _ counts: [String: Int], icon: String, color: @escaping (String) -> Color) -> some View {
        let all = names + (counts["Unknown"].map { _ in ["Unknown"] } ?? [])
        let sum = all.reduce(0) { $0 + (counts[$1] ?? 0) }
        let total = max(1, sum)
        let top = all.map { counts[$0] ?? 0 }.max() ?? 0
        return Card(title: title, icon: icon, tint: .accentColor) {
            Text("\(fmt(sum)) songs").font(.caption).subtle()
            ForEach(all, id: \.self) { n in
                let c = counts[n] ?? 0
                HStack(spacing: 10) {
                    Chip(text: n, color: color(n), icon: icon).frame(width: 170, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.06))
                            Capsule().fill(color(n).readable(scheme, contrast))
                                .frame(width: top > 0 ? max(c > 0 ? 4 : 0, g.size.width * CGFloat(c) / CGFloat(top)) : 0)
                        }
                    }.frame(height: 8)
                    Text("\(c)").monospacedDigit().bold().frame(width: 40, alignment: .trailing)
                    Text("\(Int((Double(c) / Double(total) * 100).rounded()))%").font(.caption).subtle()
                        .frame(width: 34, alignment: .trailing)
                }
            }
        }
    }

    func show(_ keywords: String, _ cat: SettingsCategory = .advanced) -> Bool {
        let q = settingsQuery.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return cat == settingsCategory }
        return keywords.lowercased().contains(q)
    }

    var settings: some View {
        VStack(spacing: 0) {
            if settingsQuery.isEmpty {
                OptionPills(options: SettingsCategory.allCases, selection: $settingsCategory) { $0.rawValue }
                    .padding(5).glassEffect(.regular, in: Capsule())
                    .padding(.top, 18).padding(.bottom, 4)
            }
            settingsForm
        }
    }

    var settingsForm: some View {
        Form {
            if show("shortcuts keyboard hotkeys command key pause resume stop start quests drops inbox offers esc", .shortcuts) {
                Section {
                    ForEach(HotkeyAction.allCases) { a in ShortcutRow(e: e, action: a) }
                    HStack {
                        Text("Shortcuts work from any app. Pausing holds the run where it is; Stop ends it.")
                            .font(.caption).subtle()
                        Spacer()
                        Button("Reset to defaults") { e.resetShortcuts() }
                    }
                } header: { Text("Keyboard shortcuts") }
            }
            if show("game window read from soundmap iphone mirroring drops check every seconds live screen feed background click mouse", .advanced) {
                Section("Updates") {
                    Toggle("Check GitHub for new versions", isOn: $e.checkUpdates)
                    HStack {
                        Text(e.updateStatus.isEmpty ? "You have version \(Engine.appVersion)." : e.updateStatus).font(.callout).subtle()
                        Spacer()
                        if let u = e.updateAvailable { Button("Download \(u.version)") { NSWorkspace.shared.open(u.url) } }
                        Button("Check now") { Task { await e.checkForUpdate(manual: true) } }
                    }
                }
                Section("Menu bar") {
                    Toggle("Show Soundmap Stat Tools in the menu bar", isOn: $e.menuBarIcon)
                    Text("Start, pause and stop from the menu bar, and see what the bot is doing, without opening this window.").font(.caption).subtle()
                }
                Section("Learned tap positions") {
                    HStack {
                        Text(e.tapFixes.isEmpty ? "Nothing learned yet. When a button doesn't respond, the bot tries a little higher or lower and remembers what worked."
                             : "Learned for: " + e.tapFixes.keys.sorted().joined(separator: ", "))
                            .font(.callout).subtle()
                        Spacer()
                        Button("Forget") { e.tapFixes = [:] }.disabled(e.tapFixes.isEmpty)
                    }
                }
                Section("Game window") {
                    Picker("Read from", selection: $e.targetApp) {
                        Text("Soundmap (Mac app)").tag("Soundmap")
                        Text("iPhone Mirroring").tag("iPhone Mirroring")
                    }.disabled(e.running)
                    DecimalStepper(label: "Check for new drops every", value: $e.interval, range: 0.1...10, step: 0.1, suffix: "s", tint: .teal)
                    Toggle("Live screen feed", isOn: $e.liveFeed)
                    Toggle("Share the mouse with me", isOn: $e.shareMouse)
                    Text("So you can use your Mac while the bot runs: it waits until you stop moving the mouse or typing for a moment, taps, then puts your pointer back and returns you to your app.")
                        .font(.caption).subtle()
                    Toggle("Background clicks (experimental)", isOn: $e.backgroundClicks)
                    Text(e.backgroundClicks
                         ? "Taps go straight to iPhone Mirroring while it stays behind your other windows: your pointer doesn't move and your app stays in front. Scrolls and swipes can't be sent that way, so they still use the mouse (after waiting for you to pause, with “Share the mouse”). The bot holds taps while you're typing, and switches to normal clicks if the game ignores them."
                         : "Taps go straight to iPhone Mirroring in the background, so most of the bot's work never touches your pointer. Scrolls and swipes still use the mouse.")
                        .font(.caption).subtle()
                }
            }
            if show("what to open drops rarities genres pay unreadable lose coins loss", .drops) {
                Section("What to open (Drops)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Rarities to pay for")
                        FlowChips(items: e.cats.rarities.map(\.name)) { r in
                            Toggle(isOn: Binding(get: { !e.skipRarities.contains(r) },
                                                 set: { on in if on { e.skipRarities.remove(r) } else { e.skipRarities.insert(r) } })) {
                                Text(r).foregroundStyle(e.color(rarity: r))
                            }.toggleStyle(ChipToggleStyle())
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Genres to pay for")
                        FlowChips(items: e.cats.genres.map(\.name)) { g in
                            Toggle(isOn: Binding(get: { !e.skipGenres.contains(g) },
                                                 set: { on in if on { e.skipGenres.remove(g) } else { e.skipGenres.insert(g) } })) {
                                Text(g).foregroundStyle(e.color(genre: g))
                            }.toggleStyle(ChipToggleStyle())
                        }
                    }
                    Toggle("Open drops with unreadable rarity", isOn: $e.openUnreadable)
                    Toggle("Skip drops that usually lose coins", isOn: $e.lossLimitOn)
                    NumStepper(label: "…losing more than", value: $e.maxLoss, range: 0...10_000, step: 10, suffix: "coins", tint: .red)
                        .disabled(!e.lossLimitOn)
                    Text("Based on your pull history (5+ pulls per rarity).").font(.caption).subtle()
                }
            }
            if show("schedule start stop automatically hour time after quests", .quests) {
                Section("Schedule") {
                    NumStepper(label: "Stop after", value: $e.stopAfterQuests, range: 0...5000, step: 10, suffix: "quests", zeroText: "Never")
                    HStack {
                        Toggle("Start automatically at", isOn: $e.startAtOn)
                        Spacer()
                        Picker("", selection: $e.startAtHour) { ForEach(0..<24, id: \.self) { Text(e.hourText($0)).tag($0) } }
                            .labelsHidden().frame(width: 110).disabled(!e.startAtOn)
                    }
                    HStack {
                        Toggle("Stop at", isOn: $e.stopAtOn)
                        Spacer()
                        Picker("", selection: $e.stopAtHour) { ForEach(0..<24, id: \.self) { Text(e.hourText($0)).tag($0) } }
                            .labelsHidden().frame(width: 110).disabled(!e.stopAtOn)
                    }
                    Picker("Start in", selection: $e.scheduleMode) {
                        Text("The mode chosen on the Dashboard").tag("dashboard")
                        Text("Quests").tag("quests")
                        Text("Drops (spends coins)").tag("drops")
                    }
                    .disabled(!e.startAtOn)
                    Picker("During Double XP", selection: $e.doubleXPSwitch) {
                        Text("Keep the current mode").tag("keep")
                        Text("Switch to Quests").tag("quests")
                        Text("Switch to Drops (spends coins)").tag("drops")
                    }
                    Text("Starting needs this app open (it can be in the menu bar) and Soundmap on screen. During Double XP the bot can switch modes while the event runs and switch back when it ends — only while it's running.").font(.caption).subtle()
                }
            }
            if show("quests re-check skipped minutes merge reward sell tier trader+ re-roll reroll people username inbox offers", .quests) {
                Section("Quests") {
                    NumStepper(label: "Re-check skipped quests after", value: $e.questRetryMin, range: 0...240, suffix: "min", zeroText: "Constant", tint: .green)
                    Text("Constant: as soon as the bot reaches the bottom of the quest list it starts again from the top, trying each quest once per pass. Quests that need songs you don't have are re-tried when a new song arrives.").font(.caption).subtle()
                    Text("Claims finished quests first, then completes merge quests. Radiant Artist and Weekly Shiny quests are skipped.")
                        .font(.caption).subtle()
                    Toggle("Sell 2 songs when an artist's catalog is complete", isOn: $e.sellFromCollection)
                    Toggle("Then sell that artist's quest rewards with “Sell for”", isOn: $e.sellFullCatalogRewards)
                    Toggle("If they have no Common/Uncommon to spare, sell plain Rares", isOn: $e.sellRaresFromCollection)
                        .disabled(!e.sellFromCollection)
                    if e.sellRaresFromCollection {
                        Text("Sales can't be undone. Only Rares whose chip looks plain on every check are ticked — never a shiny, a song it isn't sure about, or a rarity on your keep list.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Text("Only Common, Uncommon and Rare rewards. Never a shiny, an Epic or another kept rarity, or a song it isn't sure about. Artists marked complete: \(e.fullCatalog.count) · remembered as full or 2 songs from full: \(ArtistBook.shared.nearFullCount).")
                        .font(.caption).subtle()
                    if !e.completeArtists.isEmpty {
                        HStack {
                            Text("Artists with full catalogs (skipped): \(e.completeArtists.count)")
                            Spacer()
                            Button("Clear list") { e.completeArtists = [] }
                        }
                    }
                    Toggle("Trader+ re-rolls", isOn: $e.traderPlus)
                if !e.traderPlus {
                    Text("Re-Roll is never used while this is off.").font(.caption).subtle()
                }
                    if e.traderPlus {
                        NumStepper(label: "Re-roll until “Trade with” ≤", value: $e.tradeMaxPeople, range: 1...50, suffix: "people", tint: .purple)
                        NumStepper(label: "Max re-rolls per quest", value: $e.maxRerolls, range: 1...200, step: 5, tint: .purple)
                        Toggle("Only keep trades open to any username", isOn: $e.tradeAnyName)
                        Toggle("Finish merge quests I have the songs for before re-rolling", isOn: $e.traderFinishFirst)
                        Text("Completes quests like “Merge 6 Hip-Hop songs” when you own enough matching songs, so the artist moves on toward a “Trade with” quest. A quest you can't finish is re-rolled on the next visit.").font(.caption).subtle()
                        Text("Re-rolls every quest, Acquire quests included, until it becomes Trade with your chosen number of people or fewer. Trades that need usernames starting with a certain letter are re-rolled too unless you turn that off. Requires Trader+.").font(.caption).subtle()
                    }
                }
            }
            if show("trading inbox check every minutes decline unfair fair offers market post rarities yours open offers", .trading) {
                Section("Trading") {
                    Toggle("Check inbox", isOn: $e.inboxOn)
                    NumStepper(label: "Check the inbox every", value: $e.inboxEvery, range: 1...120, suffix: "min", tint: .blue)
                        .disabled(!e.inboxOn)
                    Toggle("Decline unfair offers", isOn: $e.declineUnfair).disabled(!e.inboxOn)
                    Text("Accepts trades where you receive at least as many songs of equal or higher rarity.")
                        .font(.caption).subtle()
                    Toggle("Post offers", isOn: $e.listOn)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Rarities to post")
                        FlowChips(items: e.cats.rarities.map(\.name).filter { !e.isKept($0) }) { r in
                            Toggle(isOn: Binding(get: { e.listRarities.contains(r) },
                                                 set: { on in if on { e.listRarities.insert(r) } else { e.listRarities.remove(r) } })) {
                                Text(r).foregroundStyle(e.color(rarity: r))
                            }.toggleStyle(ChipToggleStyle())
                        }
                    }.disabled(!e.listOn)
                    NumStepper(label: "Offers to post per visit", value: $e.offersPerVisit, range: 1...20, tint: .orange).disabled(!e.listOn)
                    NumStepper(label: "Visit the market every", value: $e.listEvery, range: 1...240, suffix: "min", tint: .orange).disabled(!e.listOn)
                    NumStepper(label: "Stop posting at", value: $e.keepOpen, range: 1...100, suffix: "open offers", tint: .orange).disabled(!e.listOn)
                }
            }
            if show("notifications notify alerts mac stuck closed rare epic milestone quests stopped trades test", .alerts) {
                Section("Notifications") {
                    Toggle("Mac notifications", isOn: $e.notifyOn)
                    if e.notifyOn && !e.notifyAllowed {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text("Notifications are turned off for Soundmap Stat Tools in System Settings.")
                            Spacer()
                            Button("Open Settings") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                            }
                        }
                    }
                    ForEach(NotifyKind.allCases) { k in
                        Toggle(isOn: Binding(get: { e.notifyKinds.contains(k.rawValue) },
                                             set: { on in if on { e.notifyKinds.insert(k.rawValue) } else { e.notifyKinds.remove(k.rawValue) } })) {
                            HStack(spacing: 10) {
                                IconTile(icon: k.icon, color: k.color, size: 22)
                                Text(k.label)
                            }
                        }
                        .disabled(!e.notifyOn)
                    }
                    NumStepper(label: "Milestone every", value: $e.notifyEveryQuests, range: 1...500, suffix: "quests", tint: .green)
                        .disabled(!e.notifyOn || !e.notifyKinds.contains(NotifyKind.milestone.rawValue))
                    Button {
                        Notify.requestPermission { ok in
                            e.notifyAllowed = ok
                            Notify.send("Soundmap Stat Tools", "Notifications are working ✓")
                        }
                    } label: { Label("Send test notification", systemImage: "bell.badge") }
                    .disabled(!e.notifyOn)
                }
            }
            if show("phone ntfy push iphone alerts topic notifications away", .alerts) {
                Section("Phone alerts") {
                    PhoneAlertSettings(e: e)
                }
            }
            if show("spending budget skip drops costing stop after pulls coins cooldown ends keep reserve time limit", .drops) {
                Section("Spending (Drops)") {
                    NumStepper(label: "Skip drops costing more than", value: $e.maxCost, range: 0...100_000, step: 10, suffix: "coins", tint: .yellow)
                    NumStepper(label: "Session budget", value: $e.budget, range: 0...10_000_000, step: 500, suffix: "coins", zeroText: "no limit", tint: .yellow)
                    Picker("End the run", selection: $e.dropStop) { ForEach(DropStop.allCases) { Text($0.rawValue).tag($0) } }
                    if e.dropStop != .never {
                        NumStepper(label: e.dropStop == .cooldown ? "Pulls left (filled in from the hourglass)" : "Stop after", value: $e.maxDrops,
                                   range: 1...10_000, step: 5, suffix: "pulls", tint: .yellow)
                    }
                    NumStepper(label: "Keep at least", value: $e.keepCoins, range: 0...10_000_000, step: 500, suffix: "coins", zeroText: "off", tint: .yellow)
                    NumStepper(label: "Time limit", value: $e.dropMinutes, range: 0...1_440, step: 15, suffix: "min", zeroText: "off", tint: .yellow)
                }
            }
            if show("selling sell worth coins cooldown duplicates never sell rarities keep", .selling) {
                Section("Selling") {
                    Toggle("Sell cards above a value", isOn: $e.autoSell)
                    NumStepper(label: "Sell if worth at least", value: $e.sellAt, range: 1...100_000, step: 5, suffix: "coins", tint: .green)
                        .disabled(!e.autoSell)
                    Toggle("Sell everything during a cooldown", isOn: $e.sellDuringCooldown)
                    Toggle("Sell duplicates", isOn: $e.sellDuplicates)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Never sell these rarities")
                        FlowChips(items: e.cats.rarities.map(\.name)) { r in
                            Toggle(isOn: Binding(get: { e.isKept(r) }, set: { e.setKept(r, $0) })) {
                                Text(r).foregroundStyle(e.color(rarity: r))
                            }.toggleStyle(ChipToggleStyle())
                        }
                    }
                }
            }
            if show("cooldown hourglass epic lyrics songs counters", .drops) {
                Section("Cooldown") {
                    Picker("Cooldown comes from", selection: $e.cooldownSource) {
                        ForEach(CooldownSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if e.cooldownSource == .counters {
                        NumStepper(label: "Epic cooldown", value: $e.epicCooldown, range: 0...5_000, step: 10, suffix: "songs", tint: .pink)
                        NumStepper(label: "Lyrics cooldown", value: $e.lyricCooldown, range: 0...5_000, step: 10, suffix: "songs", tint: .brown)
                    }
                }
            }
            if show("self-check test screenshots regression screen reading baseline accept", .advanced) {
                Section("Self-check") { SelfCheckView(e: e) }
            }
            if show("recover recovery pause refused tap resume automatically by itself", .advanced) {
                Section("Recovery") {
                    Toggle("Close a refused screen and carry on by itself", isOn: $e.autoRecover)
                    Text("After a refused tap pauses the run, the bot closes the screen (a Cancel/No/X button, else the back arrow) after 12 s and resumes — at most 3 times in 10 minutes. Shop and payment screens are always left to you.")
                        .font(.caption).subtle()
                }
            }
            if SnowTheme.inSeason && show("snow theme christmas holiday lights winter festive seasonal", .advanced) {
                Section("Snow theme") { SnowThemeSettings() }
            }
            if show("now playing music spotify apple background colors album art blur animated media", .advanced) {
                Section("Now playing background") { NowPlayingSettings() }
            }
            if show("setup guide first run welcome permissions start again help", .advanced) {
                Section("Setup guide") {
                    HStack {
                        Text("The step-by-step guide that opens on a new install.").font(.callout).subtle()
                        Spacer()
                        Button("Run setup guide") { showSetup = true }
                    }
                }
            }
            if show("developer dev mode password test events simulate", .advanced) {
                Section("Developer mode") {
                    HStack {
                        Text("Test how the bot reads event screens and popups, without touching the game. Needs a password.").font(.callout).subtle()
                        Spacer()
                        Button("Open developer mode…") { showDev = true }
                    }
                }
            }
            if show("backup back up export restore data zip save", .advanced) {
                Section("Backups") { BackupSettings() }
            }
            if show("stats reset session lifetime history clear", .advanced) {
                Section("Stats") {
                    HStack {
                        Button("Reset session stats") { e.resetSession() }
                        Button("Reset lifetime stats", role: .destructive) { e.resetLifetime() }
                        Button("Clear pull history", role: .destructive) { e.clearHistory() }
                    }
                }
            }
            if show("button text open collect labels game changes", .advanced) {
                Section("Button labels") {
                    TextField("Open button", text: $e.openLabel)
                    TextField("Collect button", text: $e.collectLabel)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .overlay {
            if !settingsQuery.isEmpty && !anySettingMatches {
                ContentUnavailableView.search(text: settingsQuery)
            }
        }
    }

    var anySettingMatches: Bool {
        ["game window read from soundmap iphone mirroring drops check every seconds live screen feed background click mouse",
         "what to open drops rarities genres pay unreadable lose coins loss",
         "quests re-check skipped minutes merge reward sell tier trader+ re-roll reroll people username inbox offers",
         "trading inbox check every minutes decline unfair fair offers market post rarities yours open offers",
         "spending budget skip drops costing stop after pulls coins cooldown ends keep reserve time limit",
         "notifications notify alerts mac stuck closed rare epic milestone quests stopped trades test",
         "selling sell worth coins cooldown duplicates never sell rarities keep",
         "cooldown hourglass epic lyrics songs counters", "stats reset session lifetime history clear",
         "screen memory screens knows " + screenMemory.map { $0.0 + " " + $0.1 }.joined(separator: " "),
         "button text open collect labels game changes"].contains { show($0) }
    }
}

/// Stepper whose number is shown as a highlighted pill that pulses when it changes.
struct NumStepper: View {
    let label: String
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step: Int = 1
    var suffix: String = ""
    var zeroText: String? = nil
    var tint: Color = .accentColor
    var body: some View {
        Stepper(value: $value, in: range, step: step) {
            HStack(spacing: 8) {
                Text(label)
                ValuePill(text: (value == 0 && zeroText != nil) ? zeroText! : fmt(value), suffix: zeroText != nil && value == 0 ? "" : suffix,
                          tint: tint, trigger: Double(value))
            }
        }
        .accessibilityValue("\(value) \(suffix)")
    }
}

struct DecimalStepper: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 0.1
    var suffix: String = ""
    var tint: Color = .accentColor
    var body: some View {
        Stepper(value: $value, in: range, step: step) {
            HStack(spacing: 8) {
                Text(label)
                ValuePill(text: String(format: "%.1f", value), suffix: suffix, tint: tint, trigger: value)
            }
        }
        .accessibilityValue(String(format: "%.1f %@", value, suffix))
    }
}

/// The highlighted number: tinted pill, flashes solid and pops briefly whenever the value changes.
struct ValuePill: View {
    let text: String
    let suffix: String
    let tint: Color
    let trigger: Double
    @State private var flash = false
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        let c = tint.readable(scheme, contrast)
        HStack(spacing: 3) {
            Text(text).font(.body.monospacedDigit().weight(.bold))
                .contentTransition(.numericText())
            if !suffix.isEmpty { Text(suffix).font(.callout.weight(.medium)) }
        }
        .foregroundStyle(flash ? Color.white : c)
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(flash ? c : c.opacity(contrast == .increased ? 0.28 : 0.15)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(c.opacity(contrast == .increased ? 0.9 : 0.35)))
        .scaleEffect(flash ? 1.1 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: flash)
        .animation(.easeOut(duration: 0.2), value: trigger)
        .onChange(of: trigger) {
            flash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { flash = false }
        }
    }
}


// MARK: - Guide (how the game works and how the bot handles it)

struct GuideSection: Identifiable {
    let id = UUID()
    let title: String
    let icon: String
    let color: Color
    let items: [(String, String)]
}

let soundmapGuide: [GuideSection] = [
    GuideSection(title: "Getting started", icon: "play.circle.fill", color: .green, items: [
        ("Setup", "Open Soundmap through iPhone Mirroring and keep its window visible. In Settings → Game window, choose iPhone Mirroring."),
        ("Permissions", "Soundmap Stat Tools needs Screen Recording and Accessibility. If the banner appears, grant both and relaunch."),
        ("Starting", "Choose a mode and press Start. You can start from the map, the quest list or any quest page — the bot works out where it is."),
        ("Stopping and pausing", "Press Stop or Esc anywhere to end a run, or Pause (⌘9) to hold it where it is and carry on later. Change the shortcuts in Settings → Shortcuts. Settings can be changed while it runs."),
    ]),
    GuideSection(title: "Modes", icon: "switch.2", color: .blue, items: [
        ("Quests", "Claims finished quests, completes merge quests, checks the inbox for trades and posts offers on a schedule."),
        ("Drops", "Opens map drops that pass your price, rarity and genre filters, then collects or sells the card."),
    ]),
    GuideSection(title: "The quest list", icon: "list.clipboard.fill", color: .purple, items: [
        ("Card layout", "Each card shows the artist, the quest (one or two lines) and a progress line such as “2 more songs to silver”, “10 more radiants to radiant”, “Acquire shiny, epics or radiants” or “More levels soon”. The bot reads cards by this layout, so any wording or symbol works."),
        ("Merge quests", "“Merge 5 Rock songs that start with letter M”. The bot opens them, adds the listed songs with +, checks the count and merges."),
        ("Trade quests", "“Trade with 4 people whose username starts with \"x\"”. They progress as you trade; the bot claims them when finished."),
        ("Acquire quests", "“Acquire shiny, epics or radiants”. They have no › arrow and can't be opened; they complete as you pull Shiny, Epic or Radiant songs. Claimed when they show ✓."),
        ("Finished quests", "A green ✓ on the right of a card. The bot claims every ✓ it comes across while working through the quests one by one."),
        ("Undoable quests", "A quest with no matching songs isn't opened again until a new song arrives (quest reward, trade or drop), or after 15 minutes."),
        ("Artist tiers", "Bronze 5 songs, Silver 20, Gold 50, Platinum is the full catalog, then Diamond, Legendary, VIP, Shiny and Radiant need shinies on top. Quests come from your Fav Artists."),
        ("Trader+", "With Trader+ on, every quest (Acquire quests included) is re-rolled until it becomes “Trade with” your chosen number of people or fewer, open to any username. Re-rolls run in a fast loop, tapping Re-roll on Soundmap's “unlimited quest re-rolls” popup each time. The inbox and market offers follow only your Dashboard controls. Without Trader+ the game allows 5 free re-rolls a day, and the bot never uses them."),
        ("Reward pictures", "A picture of every quest reward is kept on the Dashboard until the app quits."),
        ("Skipped", "Only the two special quests at the top: Radiant Artist Quest and Weekly Shiny Quest."),
        ("Hidden rows", "Rows behind the floating “Add a new quest” button are ignored until scrolled into view."),
    ]),
    GuideSection(title: "Quest pages", icon: "doc.text.fill", color: .indigo, items: [
        ("Merge page", "Title, rarity/genre chips, the dashed box of selected songs, then Filters and the songs you can add (with +). Songs in the box show an X and are never touched."),
        ("No songs", "“No songs to merge” below Filters means you don't have enough matching songs; the quest is skipped and re-checked later."),
        ("Unlocking", "“You can unlock now!” with Open appears at the bottom when a quest is ready. The bot waits up to 4 s for it to load."),
        ("Bottom bar", "The artist bar at the bottom can show a Re-roll button. It is never pressed unless Trader+ is on."),
        ("Merge popup", "“Are you sure you want to merge these N songs?” — Let's Go! is pressed only if N matches the quest."),
        ("Rewards", "After unlocking: an “Open drop” chest, a “Lucky quest! Here's a gem” screen (Continue), or a song card (Collect)."),
    ]),
    GuideSection(title: "Rarities and variants", icon: "sparkles", color: .pink, items: [
        ("How to read a chip", "Every song shows a small capsule (chip) with an icon and its rarity in that rarity's colour. The chip is the only reliable way to tell variants apart; album art and titles are not."),
        ("Common", "Green chip with a green gem. Plain, no glow. The bot merges, posts and sells these."),
        ("Uncommon", "Purple chip with a purple gem. Plain, no glow. Merged, posted and sold like Commons."),
        ("Rare", "Orange chip reading RARE. Merged when a quest asks for it; never posted by default."),
        ("Shiny", "Any rarity whose chip has a soft glow in its own colour around it — e.g. a green Common chip with a green halo (like Marilyn Monroe's). A shiny is a special copy of the song, worth far more than the plain one. The filter list also has a separate white “Shiny” label."),
        ("How the bot spots a shiny", "It measures the halo just outside the chip and compares it to the chip's own colour: plain chips score 0, shinies about 0.4. Clear shinies are protected; anything in between counts as unsure and is left alone."),
        ("Shiny rules", "A shiny is never traded away, merged, posted on the market or sold — not by quests, cooldown selling, duplicates, auto-sell or the collection sell. Offers that would take one of your shinies are refused; offers where the bot can't tell are left for you. Receiving a shiny in a trade is fine."),
        ("Shiny memory", "Once a song is seen as shiny, its title is remembered for as long as the app is open, so it stays protected even on screens where the glow can't be seen. The Dashboard shows how many are remembered."),
        ("Epic", "Pink and white gradient chip with a white diamond. Never sold or traded by default."),
        ("Radiant", "Iridescent chip with a glowing border, purple and blue. The rarest variant; never touched."),
        ("Moment", "Black chip with a red badge. Never touched."),
        ("Lyrics", "Dark bronze chip with a gold badge. Never touched; starts the Lyrics cooldown."),
        ("Exclusive", "Grey chip with a gold diamond. Never touched."),
        ("Unsure", "If a rarity can't be read, or a shiny glow is borderline, the bot does nothing with that song."),
    ]),
    GuideSection(title: "Selling", icon: "coin", color: .yellow, items: [
        ("Quest rewards", "Always collected and kept. The bot never sells a song it got from a quest."),
        ("Full catalog", "“Error — No track found” means you own the artist's whole catalog. The bot opens the artist page → Your Collection → ⚙ → Select to sell, ticks 2 Commons/Uncommons, sells them and claims again."),
        ("Never sold", "Epic, Radiant, Moment, Lyrics and Exclusive (editable), and every shiny (a chip with a glow around it)."),
    ]),
    GuideSection(title: "Trading", icon: "arrow.left.arrow.right", color: .blue, items: [
        ("Inbox", "Offers read “X requests for a trade and is offering:” or “X wants to trade with you…”, then “You're giving away:”. The bot switches to Active and refreshes before reading."),
        ("Fair trades", "Accepted when you receive at least as many songs, each of equal or higher rarity (e.g. 2 Commons for 1). Tips from them are fine."),
        ("Declined", "Only when both sides are readable and clearly unfair (you'd give more songs, a higher rarity, coins or a never-sell rarity)."),
        ("Steps", "Accept or 🤝, then Confirm. A song card with “Request to trade” is swiped closed."),
    ]),
    GuideSection(title: "Market offers", icon: "tag.fill", color: .orange, items: [
        ("Posting", "Trade tab → New Offer → one Common or Uncommon (+) → Submit Offer. Several per visit, on your schedule."),
        ("Limit", "Stops when “Yours” reaches your limit. Your offers page (Open / Pending / Auctions) is never edited — Remove is never pressed."),
        ("When idle", "Once every quest has been checked, the bot tops up the market about once a minute."),
    ]),
    GuideSection(title: "Popups and recovery", icon: "lifepreserver.fill", color: .red, items: [
        ("OK popups", "“Quest unavailable” (skipped 30 min), “Quest updated” (re-read), “No track found” (sell 2 songs)."),
        ("Error popups", "“Error — Network request failed”, “There was an issue”, “Something went wrong” and similar: the bot reads the message, presses only a button that just closes it (OK, Understood, Close, Try again…), and never one that spends, sells, trades or signs in."),
        ("Connection trouble", "After a network error the bot waits before carrying on: 3 s, then 8, 20, 45, 90 s if errors keep coming. After 8 in 5 minutes it pauses and notifies you."),
        ("Needs you", "An update, sign-in or maintenance popup pauses the run and notifies you instead of guessing."),
        ("Speed", "Dashboard → Speed. Every tap waits for the game to react and for the next screen to finish loading. Patient gives a slow connection more time; Fast is for a quick one."),
        ("Re-roll popup", "“You have 5 free re-rolls” — closed by tapping just outside the box."),
        ("Trader+ re-roll popup", "“You have unlimited quest re-rolls while super trader booster is active” — its green Re-roll button is what re-rolls the quest, so with Trader+ on the bot taps it every time."),
        ("Lost", "On an unknown screen the bot presses OK if offered, otherwise taps the back arrow until it recognises the screen, and saves a snapshot."),
        ("App closed", "If the iPhone home screen appears, it opens Search, types Soundmap and presses Return."),
        ("Phone in use", "“iPhone in Use” — waits and presses Connect."),
        ("Safe zones", "Never taps the bottom 6.5% (home bar) or the top bezel."),
    ]),
    GuideSection(title: "Troubleshooting", icon: "wrench.and.screwdriver.fill", color: .gray, items: [
        ("Activity", "Every action is listed in Activity, with a Problems filter."),
        ("Log file", "Activity → Log file opens the full history."),
        ("Snapshots", "Activity → Snapshots shows screens the bot couldn't handle, with the text it read."),
        ("Version", "The bottom of the sidebar shows the installed version and build time."),
    ]),
]

struct GuidePage: View {
    @State private var query = ""
    var guide: [GuideSection] {
        soundmapGuide + [GuideSection(title: "Every screen the bot knows", icon: "rectangle.stack.fill", color: .gray, items: screenMemory)]
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(guide.filter { sec in query.isEmpty || sec.title.localizedCaseInsensitiveContains(query) || sec.items.contains { ($0.0 + " " + $0.1).localizedCaseInsensitiveContains(query) } }) { sec in
                    Card(title: sec.title, icon: sec.icon, tint: sec.color) {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(sec.items.enumerated()).filter { query.isEmpty || sec.title.localizedCaseInsensitiveContains(query) || ($0.element.0 + " " + $0.element.1).localizedCaseInsensitiveContains(query) }, id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(item.0).font(.callout.weight(.semibold)).frame(width: 130, alignment: .leading)
                                    Text(item.1).font(.callout).subtle().fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search guide")
    }
}

/// Every screen the bot recognises and what it does there (shown in Settings).
let screenMemory: [(String, String)] = [
    ("Map", "Taps Quest (or the Inbox / Trade tab when a check is due)."),
    ("Drop popup “Open for N”", "Drops mode: opens it if the price, rarity and genre pass your filters."),
    ("Song card (Collect)", "A quest reward is always collected. Other cards follow your selling rules (cooldown, duplicates, worth ≥ X). Never sells never-sell rarities."),
    ("Quest list", "Claims any ✓ finished quest it comes across while working down the list; tries merge quests (cheapest first); skips only the two special quests at the top (Radiant Artist Quest, Weekly Shiny Quest); ignores rows behind “Add a new quest”."),
    ("Quest page (merge)", "Adds songs with + below Filters (never removes), taps Open when ready; skips if no songs."),
    ("Quest page (trade)", "Taps Open when “You can unlock now!”; with Trader+ re-rolls to ≤ X people."),
    ("“Merge these N songs?”", "Taps Let's Go! only if N matches the quest. To close it without merging, taps just above the box (over the quest title)."),
    ("“Open drop” reward", "Taps Open drop."),
    ("“Lucky quest! Here's a gem”", "Taps Continue to claim the gem."),
    ("“Quest unavailable” popup", "Presses OK and skips that quest for 30 min."),
    ("“Quest updated” popup", "Presses OK and re-reads the changed quest straight away."),
    ("“Error — No track found”", "Presses OK, then: artist name → Your Collection → ⚙ → Select to sell → ticks 2 Commons/Uncommons (never never-sell or shiny) → Sell selected Songs → Sell (only if the count matches) → back → claims again."),
    ("Artist page", "Only during a sell: scrolls to “Your Collection” and opens it. Never taps Shiny Loot Box or Market."),
    ("Inbox trade offer", "Accepts / confirms fair trades incl. 2-for-1 (🤝, Accept, Confirm); declines only clearly unfair ones it can fully read — never one it can't read."),
    ("Trade market (Yours N)", "On schedule: New Offer → one Common/Uncommon song → Submit Offer, several per visit, up to your “Yours” limit."),
    ("New Offer page", "Waits for your songs to load, adds one song with + (never a shiny, never a never-sell rarity), waits until it shows in the offer, takes out any extra song with its ✕, then taps Submit Offer."),
    ("Error popup (“Network request failed”, “There was an issue”…)", "Presses OK / Understood / Close, then waits longer after each connection error. Update, sign-in and maintenance popups pause the run."),
    ("Add-new-artist page", "Taps the back arrow."),
    ("Shiny song (chip with a glow)", "Remembered for the session; never traded, merged, posted or sold. Unsure glow = left alone."),
    ("“Acquire shiny, epics or radiants” quest", "Can't be opened (no ›); completes passively. Claimed when it shows ✓."),
    ("Inbox offer wording", "“X requests for a trade and is offering:” and “X wants to trade with you…” are both recognised."),
    ("Profile tab", "Nothing to do here — taps Map."),
    ("Re-roll popup (“5 free re-rolls”)", "Taps outside the box to close it — never uses a re-roll."),
    ("Trader+ popup (“unlimited quest re-rolls”)", "With Trader+ on: taps its green Re-roll button (that's what re-rolls the quest). Off: closes it."),
    ("iPhone home screen", "Soundmap was closed: opens Search, types Soundmap, presses Return."),
    ("Spin the wheel", "Left for you to spin or close. The bot waits and sends a notification."),
    ("Event banner on the map", "e.g. “50% Trade Boost, 05:43:36 left” — shown under Next up on the Dashboard."),
    ("Fav Artists page", "Taps the back arrow."),
    ("Offer to someone else's listing (“X is offering”)", "Taps the back arrow — never changed."),
    ("Song card “Request to trade”", "Swipes it down to close."),
    ("“iPhone in Use” (Mirroring paused)", "Waits and presses Connect every 15 s."),
    ("Your offers (Open / Pending)", "Taps the back arrow — never Remove."),
]

/// Simple wrapping row of views.
struct FlowChips<V: View>: View {
    let items: [String]
    @ViewBuilder let content: (String) -> V
    var body: some View {
        FlowLayout(spacing: 6) { ForEach(items, id: \.self) { content($0) } }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW { y += row + spacing; x = 0; row = 0 }
            x += sz.width + spacing; row = max(row, sz.height); widest = max(widest, x)
        }
        return CGSize(width: min(maxW, widest), height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing; row = max(row, sz.height)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        if Store.bool("notifyOn", true) { Notify.requestPermission() }
        Backup.autoIfUpdated()
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}

struct SoundMapToolsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    // The App must not observe the Engine: every change would rebuild the scenes, and MenuBarExtra writes its
    // isInserted binding back while rebuilding, which published again — an endless loop that froze the window.
    @AppStorage("menuBarIcon") var menuBarIcon = true
    var body: some Scene {
        Window("Soundmap Stat Tools", id: "main") { ContentView() }
            .defaultSize(width: 1040, height: 760)
            .windowResizability(.contentMinSize)
        MenuBarExtra(isInserted: $menuBarIcon) {
            MenuBarMenu(e: Engine.shared)
        } label: {
            MenuBarLabel(e: Engine.shared)
        }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var e: Engine
    var body: some View {
        Image(systemName: e.paused ? "pause.circle.fill" : e.running ? "play.circle.fill" : "music.note.list")
    }
}

/// The menu bar menu: status, start / pause / stop, and a way back to the window.
struct MenuBarMenu: View {
    @ObservedObject var e: Engine
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Text(e.paused ? "Paused" : e.running ? e.phaseText : "Stopped — \(e.mode.rawValue) mode")
        if e.running { Text("\(e.questsDone) quests this run") }
        Divider()
        Button(e.running ? "Stop" : "Start \(e.mode.rawValue)") { e.toggle() }
        if e.running { Button(e.paused ? "Resume" : "Pause") { e.togglePause() } }
        if let u = e.updateAvailable {
            Divider()
            Button("Download version \(u.version)…") { NSWorkspace.shared.open(u.url) }
        }
        Divider()
        Button("Open Soundmap Stat Tools") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

// MARK: - History, runs and valuable songs (Collection page)

struct HistoryCard: View {
    @ObservedObject var e: Engine
    @State private var metric = 0
    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let points: [(day: Date, value: Int)] = (0..<14).reversed().compactMap { back in
            guard let d = cal.date(byAdding: .day, value: -back, to: today) else { return nil }
            return (d, e.days[DayStats.key(d)]?.value(metric) ?? 0)
        }
        let total = points.reduce(0) { $0 + $1.value }
        return Card(title: "History", icon: "chart.bar.fill", tint: .green) {
            HStack {
                Picker("", selection: $metric) {
                    ForEach(DayStats.metrics.indices, id: \.self) { Text(DayStats.metrics[$0]).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 520)
                Spacer()
                Text("\(fmt(total)) in 14 days").font(.callout.monospacedDigit()).subtle()
            }
            if total == 0 {
                Text("Fills in day by day while the bot runs.").font(.caption).subtle()
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart(points, id: \.day) { p in
                    BarMark(x: .value("Day", p.day, unit: .day), y: .value(DayStats.metrics[metric], p.value))
                        .foregroundStyle(Theme.accent.gradient)
                        .cornerRadius(4)
                }
                .chartXAxis { AxisMarks(values: .stride(by: .day, count: 2)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
                .frame(height: 160)
            }
        }
    }
}

struct RecentRunsCard: View {
    let runs: [RunSummary]
    var body: some View {
        Card(title: "Recent runs", icon: "clock.arrow.circlepath", tint: .blue) {
            if runs.isEmpty {
                Text("Each run is summed up here when it stops.").font(.caption).subtle()
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(runs.suffix(8).reversed()) { r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(r.start.formatted(date: .abbreviated, time: .shortened)) · \(r.mode)").font(.callout.weight(.semibold))
                            Text(r.line).font(.caption).subtle().lineLimit(2)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

struct ValuableSongsCard: View {
    @ObservedObject var e: Engine
    var body: some View {
        let special = e.history.filter { e.isKept($0.rarity) }.suffix(12).reversed()
        Card(title: "Shinies and rare songs", icon: "sparkles", tint: .yellow) {
            if e.shinySongs.isEmpty && special.isEmpty {
                Text("Shinies and Epic, Lyrics, Radiant, Moment and Exclusive songs you receive are listed here. The bot never trades, merges, posts or sells them.").font(.caption).subtle()
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(e.shinySongs.map { e.shinyDisplayName($0) }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }, id: \.self) { t in
                        Label { Text(t) } icon: { Image(systemName: "sparkles").foregroundStyle(.yellow) }.font(.callout).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(special.enumerated()), id: \.offset) { _, p in
                        HStack(spacing: 6) {
                            Circle().fill(e.color(rarity: p.rarity)).frame(width: 7, height: 7)
                            Text("\(p.title) — \(p.artist)").font(.callout).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(p.rarity).font(.caption).subtle()
                        }
                    }
                    if !e.shinySongs.isEmpty {
                        HStack {
                            Text("Shinies are remembered by title, between runs.").font(.caption2).subtle()
                            Spacer()
                            Button("Forget shinies") { e.shinySongs = []; e.shinyNames = [:] }.controlSize(.small)
                                .help("Clears the remembered list. Shinies are still recognised by their glow.")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: - Entry (CLI test mode: SoundMapTools --scan-image file.png [--topbar])

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--quick-title"), i + 1 < args.count {
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        let t0 = Date()
        let hits = (try? recognizeText(in: img, fast: true)) ?? []
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        for (name, hs) in [("quick", hits), ("full", (try? recognizeText(in: img)) ?? [])] {
            if let p = Engine.unlimitedRerollPopup(hs) {
                print("  Trader+ popup (\(name) read): “\(p.text.text)” → button \(p.button.map { String(format: "“%@” at y=%.3f", $0.text, $0.box.midY) } ?? "not found")")
            }
        }
        print("\(ms) ms  quick title: “\(Engine.quickQuestTitle(hits))”  re-roll button: \(hits.contains { squash($0.text).hasSuffix("reroll") && $0.box.midY < 0.2 })  \((path as NSString).lastPathComponent)")
    }
    exit(0)
}
if let i = args.firstIndex(of: "--card-art"), i + 1 < args.count {
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        print(String(format: "art detail %5.1f  %@", cardArtDetail(img), (path as NSString).lastPathComponent))
    }
    exit(0)
}
if let i = args.firstIndex(of: "--guard"), i + 1 < args.count {
    // For checking the spend guard: every text on the given screenshots that it would refuse to tap, and why.
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        let hits = (try? recognizeText(in: img)) ?? []
        for h in hits where h.box.midY > 0.065 && h.box.midY < 0.9 {
            if let why = SpendGuard.blockReason(tap: h, hits: hits, image: img, allowCoins: false) {
                print("\((path as NSString).lastPathComponent)\t\(h.text)\t\(why)")
            }
        }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--event"), i + 1 < args.count {
    // For checking event screens: how each screenshot is read, and what spend guard says about its button.
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        let hits = (try? recognizeText(in: img)) ?? []
        guard let ev = EventScreen.read(hits) else { print("\((path as NSString).lastPathComponent)\tnot an event screen"); continue }
        let guardSays = ev.button.flatMap { SpendGuard.blockReason(tap: $0, hits: hits, image: img, allowCoins: false) } ?? "ok"
        print("\((path as NSString).lastPathComponent)\t\(ev.event)\t\(ev.page)\tbutton: \(ev.button?.text ?? "-")\tguard: \(guardSays)")
    }
    exit(0)
}
if let i = args.firstIndex(of: "--xp-read"), i + 1 < args.count {
    // For checking the Level & Rank screenshot reader.
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        if let s = XPTracker.read(img) {
            print("\((path as NSString).lastPathComponent)\tlevel \(s.level)\tto go \(s.xpToLevel)\tbar \(String(format: "%.3f", s.progress))\tlevel size \(s.levelSize.map(String.init) ?? "-")")
        } else { print("\((path as NSString).lastPathComponent)\tnot a Level & Rank screen") }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--bg-test") {
    // --bg-test pid window x y wx wy (tap|down|up): one background tap or scroll, using the bot's own code.
    let a = Array(args[(i + 1)...])
    let t = BackgroundInput.Target(pid: pid_t(a[0])!, window: UInt32(a[1])!, origin: CGPoint(x: Double(a[4])!, y: Double(a[5])!))
    let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
    print("available:", BackgroundInput.available)
    Task { @MainActor in
        switch a[6] {
        case "tap": await BackgroundInput.click(t, at: p, hold: 25)
        default: print("only tap is supported")
        }
        usleep(100_000); print("signed:", BackgroundInput.signedCount); exit(0)
    }
    dispatchMain()
}
if let i = args.firstIndex(of: "--dev-test") {
    // Developer mode's screen tester from the command line: what the bot reads on each screenshot.
    for f in args[(i + 1)...] where !f.hasPrefix("--") {
        print("== \(URL(fileURLWithPath: f).lastPathComponent)")
        for (k, v) in DevModeView.readScreen(URL(fileURLWithPath: f), cats: Categories.defaults, openLabel: "Open for", collectLabel: "Collect") { print("  \(k): \(v)") }
    }
    exit(0)
}
if args.contains("--now-playing") {
    // Prints what each source reads and the colours the background would use.
    for src in MusicSource.allCases {
        guard let r = NowPlayingWatcher.read(src, skipArtFor: "") else { print("\(src.rawValue): nothing playing"); continue }
        var img = r.art
        var u = r.artURL
        if img == nil && u == nil {
            var c = URLComponents(string: "https://itunes.apple.com/search")!
            c.queryItems = [.init(name: "term", value: "\(r.title) \(r.artist)"), .init(name: "media", value: "music"), .init(name: "entity", value: "song"), .init(name: "limit", value: "1")]
            if let d = try? Data(contentsOf: c.url!), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let s = (o["results"] as? [[String: Any]])?.first?["artworkUrl100"] as? String { u = URL(string: s.replacingOccurrences(of: "100x100bb", with: "600x600bb")) }
        }
        if img == nil, let u, let d = try? Data(contentsOf: u) { img = NSImage(data: d)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        let cols = img.map { ArtColors.extract($0).map { c -> String in
            let n = NSColor(c).usingColorSpace(.sRGB)!
            return String(format: "#%02X%02X%02X", Int(n.redComponent * 255), Int(n.greenComponent * 255), Int(n.blueComponent * 255)) } } ?? []
        print("\(src.rawValue): \(r.playing ? "playing" : "paused") \(r.title) — \(r.artist) · art \(img == nil ? "none" : "\(img!.width)px") · colours \(cols.joined(separator: " "))")
    }
    exit(0)
}
if args.contains("--selfcheck") {
    // Re-reads the saved screenshots and compares with the accepted results. --accept saves this run as the new baseline.
    let extra = args.drop { $0 != "--selfcheck" }.dropFirst().filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
    SelfCheck.collect(extra: extra)
    let cats = Categories.load()
    let results = SelfCheck.run(cats: cats, openLabel: Store.str("openLabel", "Open for"), collectLabel: Store.str("collectLabel", "Collect"))
    let changed = results.filter(\.changed), fresh = results.filter(\.isNew)
    for r in changed { print("CHANGED \(r.file)\n  before: \(r.before!.replacingOccurrences(of: "\n", with: " ‖ "))\n  now:    \(r.now.replacingOccurrences(of: "\n", with: " ‖ "))") }
    print("Self-check: \(results.count) screenshots · \(changed.count) changed · \(fresh.count) new")
    if args.contains("--accept") || (changed.isEmpty && !fresh.isEmpty) { SelfCheck.accept(results) }
    exit(changed.isEmpty ? 0 : 3)
}
if let i = args.firstIndex(of: "--double-xp"), i + 1 < args.count {
    // For checking Double XP detection on screenshots.
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        for fast in [false, true] {
            let hits = (try? recognizeText(in: img, fast: fast)) ?? []
            let popup = hits.contains { $0.low.contains("double xp event") || $0.low.contains("double amount the xp") || $0.low.contains("base level xp") }
                && hits.contains { $0.low.hasPrefix("got it") }
            let b = XPTracker.doubleXPBanner(hits)
            let banner = b.map { $0.map { "banner, \(Int($0)) s left" } ?? "banner, no time" } ?? "no banner"
            print("\((path as NSString).lastPathComponent)\t\(fast ? "fast" : "accurate")\t\(banner)\t\(popup ? "info popup → Got it" : "")")
        }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--xp-import"), i + 1 < args.count {
    // Starts XP tracking from a Level & Rank screenshot (same as uploading it in the app).
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let snap = XPTracker.read(img) else { print("couldn't read it"); exit(1) }
    MainActor.assumeIsolated { XPTracker.shared.use(snap) }
    print("level \(snap.level), \(snap.xpToLevel) to go, bar \(snap.progress)")
    exit(0)
}
if let i = args.firstIndex(of: "--render-xp"), i + 1 < args.count {
    // For checking the XP sphere and card look (uses the saved XP state; --double shows a Double XP event, and saves it).
    if args.contains("--double") { _ = MainActor.assumeIsolated { XPTracker.shared.sawDoubleXP(left: 31004) } }
    let img: CGImage? = MainActor.assumeIsolated {
        let v = HStack(alignment: .top, spacing: 40) {
            VStack(spacing: 40) { XPSphere().padding(20); XPSphereEmptyPreview() }
            XPCard(xp: XPTracker.shared)
        }.padding(40).background(AppBackground()).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: v); r.scale = 2; return r.cgImage
    }
    if let img, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    exit(0)
}
if let i = args.firstIndex(of: "--render-event"), i + 2 < args.count {
    // For checking the event prize card's look: crops the prize from a screenshot, renders a card, then removes the crop.
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil),
          let shot = CGImageSourceCreateImageAtIndex(src, 0, nil), let pic = EventRewards.savePicture(shot) else { exit(1) }
    let a = EventReward(id: "a", date: Date(), event: "Christmas", found: "Ornament", prize: "100 coins", amount: 100, kind: "coins", file: pic.file, tint: pic.tint)
    var b = a; b.id = "b"; b.prize = "5 gems"; b.kind = "gems"; b.file = nil; b.tint = "#3AB0E0"
    let v = HStack(spacing: 30) { EventRewardCard(reward: a); EventRewardCard(reward: b) }.padding(50).background(AppBackground())
    let img: CGImage? = MainActor.assumeIsolated { let r = ImageRenderer(content: v); r.scale = 2; return r.cgImage }
    if let img, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[i + 2]) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    if let u = a.url { try? FileManager.default.removeItem(at: u) }
    exit(0)
}
if let i = args.firstIndex(of: "--render-week"), i + 1 < args.count {
    // Renders the "Your week" card from the saved stats to a PNG (read only; used for promo images).
    let img: CGImage? = MainActor.assumeIsolated {
        let v = WeekRecapCard(r: WeekRecap.make(Engine.shared)).frame(width: 900).padding(28)
            .background(Theme.base).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: v); r.scale = 2; return r.cgImage
    }
    if let img, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    exit(0)
}
if let i = args.firstIndex(of: "--render-showcase"), i + 1 < args.count {
    // For checking the showcase look: renders the saved showcase cards (read only).
    let items = Showcase.load()
    let img: CGImage? = MainActor.assumeIsolated {
        let v = HStack(alignment: .center, spacing: 34) {
            ForEach(items) { it in ShowcaseCard(item: it, color: Engine.shared.color(rarity: it.rarity), width: 210) }
        }.padding(60).background(AppBackground()).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: v); r.scale = 1.5; return r.cgImage
    }
    if let img, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    exit(0)
}
if let i = args.firstIndex(of: "--render-cards"), i + 2 < args.count {
    // For checking the showcase look: renders sample cards (one plain, one shiny) from a picture to a PNG.
    let a = ShowcaseItem(id: "a", file: args[i + 1], title: "Sample song", artist: "Sample artist", rarity: "Epic", genre: "", date: Date(), source: "Test", shiny: false, tint: "#A070FF")
    var b = a; b.id = "b"; b.rarity = "Lyrics"; b.shiny = true; b.tint = "#FFB040"
    let v = HStack(spacing: 40) { ShowcaseCard(item: a, color: .purple, width: 210); ShowcaseCard(item: b, color: .orange, width: 210) }
        .padding(50).background(AppBackground())
    let img: CGImage? = MainActor.assumeIsolated { let r = ImageRenderer(content: v); r.scale = 2; return r.cgImage }
    if let img, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[i + 2]) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    exit(0)
}
if let i = args.firstIndex(of: "--shiny-refs-eval"), i + 1 < args.count {
    // For checking the picture memory: fingerprints every chip in the given screenshots, labels the certain ones
    // by the ring check, then asks the picture memory about each chip with that chip left out.
    var all: [(String, String, Int, [Float])] = []
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        for h in (try? recognizeText(in: img)) ?? [] where h.text.count <= 14 {
            guard match(h.text, in: Categories.defaults.rarities) != nil, let fp = ShinyRefs.fingerprint(h, in: img) else { continue }
            all.append(((path as NSString).lastPathComponent, h.text, chipRingVotes(h, in: img), fp))
        }
    }
    var wrong = 0, sure = 0
    for (k, c) in all.enumerated() {
        let others = all.enumerated().filter { $0.offset != k && ($0.element.2 >= 5 || $0.element.2 == 0) }.map { ShinyRefs.Ref(v: $0.element.3, shiny: $0.element.2 >= 5) }
        let n = ShinyRefs.nearest(c.3, in: others)
        let says = n.shiny < n.plain * 0.8 && n.shiny < 2.2
        if c.2 >= 5 || c.2 == 0 { sure += 1; if says != (c.2 >= 5) { wrong += 1 } }
        print(String(format: "%@\t%@\tvotes %d\tshiny %.2f plain %.2f\t%@", c.0, c.1, c.2, n.shiny, n.plain, says ? "LOOKS SHINY" : "plain"))
    }
    print("certain chips: \(sure), picture memory disagreed on \(wrong)")
    exit(0)
}
if let i = args.firstIndex(of: "--chips"), i + 1 < args.count {
    // For tuning shiny detection: every rarity chip in the given screenshots, with its scores and box.
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        for h in (try? recognizeText(in: img)) ?? [] where h.text.count <= 14 {
            guard let r = match(h.text, in: Categories.defaults.rarities) else { continue }
            print(String(format: "%@\t%@\t%.3f\t%.4f\t%.4f\t%.4f\t%.4f\t%@\t%d", path, r, chipGlowScore(h, in: img),
                         h.box.minX, h.box.minY, h.box.width, h.box.height, "\(shinyCheck(h, in: img))", chipRingVotes(h, in: img)))
        }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--chip-image"), i + 1 < args.count {
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    for h in try recognizeText(in: img) where h.text.count <= 14 {
        guard let r = match(h.text, in: Categories.defaults.rarities) else { continue }
        print(String(format: "  %-10@ glow %.2f  y=%.3f", r as NSString, chipGlowScore(h, in: img), h.box.midY))
    }
    exit(0)
}
// Explore mode (used to teach the bot new screens): --explore <dir> "snap a; tap 0.5 0.4; scroll down 2; wait 1; snap b"
// Only navigation — taps are given explicitly; nothing is decided automatically.
if let i = args.firstIndex(of: "--explore"), i + 2 < args.count {
    let dir = URL(fileURLWithPath: args[i + 1])
    let script = args[i + 2]
    let app = Store.str("targetApp", "Soundmap")
    _ = NSApplication.shared
    Task {
        var out = ""
        func window() async -> SCWindow? {
            let c = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let me = ProcessInfo.processInfo.processIdentifier
            return c?.windows.filter { w in
                guard let a = w.owningApplication, a.processID != me else { return false }
                return a.applicationName.lowercased() == app.lowercased() && w.frame.width > 150 && w.frame.height > 150
            }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        }
        for raw in script.split(separator: ";") {
            let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: " ").map(String.init)
            guard let cmd = parts.first else { continue }
            guard let win = await window() else { out += "no window\n"; break }
            let f = win.frame
            if let pid = win.owningApplication?.processID { NSRunningApplication(processIdentifier: pid)?.activate() }
            try? await Task.sleep(for: .milliseconds(150))
            switch cmd {
            case "snap":
                if let img = try? await Debug.capture(app: app) {
                    let base = Debug.snapshot(img, hits: (try? recognizeText(in: img)) ?? [], label: parts.count > 1 ? parts[1] : "snap", in: dir)
                    out += "snap \(base.lastPathComponent)\n"
                }
            case "tap":
                guard parts.count >= 3, let x = Double(parts[1]), let y = Double(parts[2]), y > 0.065, y < 0.92 else { out += "bad tap\n"; continue }
                click(at: CGPoint(x: f.minX + x * f.width, y: f.minY + (1 - y) * f.height)); out += "tap \(x) \(y)\n"
            case "scroll":
                let down = parts.count < 2 || parts[1] == "down"
                let n = parts.count > 2 ? Int(parts[2]) ?? 1 : 1
                let p = CGPoint(x: f.midX, y: f.minY + f.height * 0.55)
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
                for _ in 0..<n {
                    for _ in 0..<4 {
                        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(down ? -45 : 45), wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
                        try? await Task.sleep(for: .milliseconds(16))
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                out += "scroll \(down ? "down" : "up") \(n)\n"
            case "wait":
                try? await Task.sleep(for: .seconds(Double(parts.count > 1 ? parts[1] : "1") ?? 1))
            default: out += "unknown \(cmd)\n"
            }
            try? await Task.sleep(for: .milliseconds(350))
        }
        try? out.write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
        exit(0)
    }
    dispatchMain()
}
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    let dir = URL(fileURLWithPath: args[i + 1])
    let app = args.firstIndex(of: "--app").map { args[$0 + 1] } ?? Store.str("targetApp", "Soundmap")
    _ = NSApplication.shared          // connects to the window server; screen capture needs it
    Task {
        do {
            if let img = try await Debug.capture(app: app) {
                let base = Debug.snapshot(img, hits: (try? recognizeText(in: img)) ?? [], label: "snapshot", in: dir)
                try? "ok \(base.path)".write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
            } else {
                let all = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                let list = all.windows.compactMap { w in w.owningApplication.map { "\($0.applicationName) \(Int(w.frame.width))x\(Int(w.frame.height)) onscreen=\(w.isOnScreen)" } }
                    .filter { $0.lowercased().contains("iphone") || $0.lowercased().contains("soundmap") }
                try? ("no \(app) window\n" + list.joined(separator: "\n")).write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
            }
        } catch {
            try? "error \(error)".write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
        }
        exit(0)
    }
    dispatchMain()
}
if let i = args.firstIndex(of: "--popup-image"), i + 1 < args.count {
    for path in args[(i + 1)...] where !path.hasPrefix("--") {
        let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let hits = try recognizeText(in: img)
        if let d = PopupKnowledge.read(hits, image: img) {
            print("\(URL(fileURLWithPath: path).lastPathComponent): \(d.kind.rawValue) — “\(d.message)” → \(d.button.map { String(format: "press %@ at %.3f,%.3f", $0.text, $0.box.midX, $0.box.midY) } ?? (d.hasButtons && [.update, .signIn, .maintenance].contains(d.kind) ? "pause and notify" : "ignored"))")
        } else { print("\(URL(fileURLWithPath: path).lastPathComponent): no popup") }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--trade-image"), i + 1 < args.count {
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let hits = try recognizeText(in: img)
    print("inbox:", TradeView.isInbox(hits), " market:", MarketView.isMarket(hits), " new offer:", NewOfferView.isNewOffer(hits),
          " tab Map:", tabButton("map", hits) != nil)
    if NewOfferView.isNewOffer(hits) {
        let o = NewOfferView(hits: hits, cats: Categories.defaults, image: img)
        print("  offer selection known:", o.selectionKnown, "selected:", o.selected)
        for r in o.rows { print(String(format: "  + row y=%.3f  ", r.tapY), r.title, "—", r.artist, "[\(r.rarity)]", r.shiny == .normal ? "" : r.shiny == .shiny ? "SHINY (never used)" : "UNSURE (left alone)") }
    }
    let t = TradeView(hits: hits, image: img, cats: Categories.defaults)
    if let f = t.from {
        print("  from \(f): theirs \(t.theirs) \(t.theirTitles) | mine \(t.mine) \(t.myTitles) | my tip \(t.myTip)")
        print("  buttons: accept \(t.accept != nil) decline \(t.decline != nil) confirm \(t.confirm != nil) handshake \(t.handshake.map { String(format: "%.3f,%.3f", $0.x, $0.y) } ?? "-")")
        print("  fair:", t.unfairReason(cats: Categories.defaults) ?? "YES")
    }
    exit(0)
}
if let i = args.firstIndex(of: "--quest-image"), i + 1 < args.count {
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let v = QuestView(hits: try recognizeText(in: img, fast: args.contains("--fast")), cats: Categories.defaults, image: img)
    if args.contains("--rawq") { for h in v.hits { print(String(format: "  raw y=%.3f x=%.3f ", h.box.midY, h.box.minX) + h.text) } }
    print("screen:", v.kind, isHomeScreen(v.hits) ? "| HOME SCREEN" : "", strayPage(v.hits).map { "| stray: \($0)" } ?? "",
          String(format: "| back arrow at %.3f,%.3f", backArrowPoint(v.hits).x, backArrowPoint(v.hits).y))
    if let q = v.questButton { print("  quest button at y", q.box.midY) }
    for q in v.quests { print("  quest:", q.artist, "→", q.requirement, "[\(q.kind)]", q.moreToTier.map { "(\($0) to next tier)" } ?? "", q.ready ? "✓ READY" : "", q.claimButton.map { String(format: "→ tap Claim at %.3f,%.3f", $0.box.midX, $0.box.midY) } ?? "") }
    if args.contains("--rows-as-list"), let h = v.hits.first(where: { QuestView.isRequirement($0) }) {
        print("  green ✓ next to “\(h.text)”:", hasGreenCheck(row: h, in: img))
    }
    if let t = v.title { print("  title:", t, "| needs", v.required.map(String.init) ?? "?", "| header rarity", v.headerRarity ?? "-") }
    if v.noSongs { print("  no songs to merge") }
    if v.openButton != nil { print("  Open (unlock) button visible") }
    if v.kind == .detail { print("  back:", v.back != nil ? "<" : (v.trade != nil ? "via Trade row" : "fallback")) }
    for r in v.rows { print(String(format: "  + row y=%.3f  ", r.tapY), r.title, "—", r.artist, "[\(r.rarity)]") }
    let op = outsidePopupPoint(v.hits, anchor: v.hits.first { $0.low.contains("are you sure") }, preferAbove: v.kind == .confirm)
    print(String(format: "  tap-outside point: %.3f,%.3f", op.x, op.y))
    if v.kind == .confirm { print("  confirm count:", v.confirmCount.map(String.init) ?? "?", "| Let's Go:", v.letsGo != nil) }
    exit(0)
}
if let i = args.firstIndex(of: "--scan-image"), i + 1 < args.count {
    let url = URL(fileURLWithPath: args[i + 1])
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("can't load image"); exit(1) }
    let hits = try recognizeText(in: img, fast: args.contains("--fast"))
    let s = Screen(hits: hits, image: img, cats: Categories.defaults, openLabel: "Open for", collectLabel: "Collect",
                   wholeImageIsTopBar: args.contains("--topbar"))
    if args.contains("--raw") { for h in hits { print("  raw:", h.text) } }
    print("coins:", s.balance.map(fmt) ?? "-", " diamonds:", s.diamonds.map(fmt) ?? "-", " hourglass:", s.cooldown.map(String.init) ?? "-")
    print("open:", s.openButton?.text ?? "-", "cost:", s.openCost.map(fmt) ?? "-", " collect:", s.collectButton?.text ?? "-",
          " sell:", s.sellValue.map(fmt) ?? "-")
    print("card:", s.title ?? "-", "/", s.artist ?? "-", "/", s.rarity ?? "-", "/", s.genre ?? "-")
    exit(0)
}
SoundMapToolsApp.main()
