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
            let artistHit = card[0]
            // Artist name cut off above the screen edge: the first line is already quest text.
            if Self.isRequirement(artistHit) || artistHit.low.hasPrefix("acquire") || artistHit.low.hasPrefix("names ")
                || artistHit.low.hasPrefix("with ") || artistHit.low.hasPrefix("start") { continue }
            var rest = Array(card.dropFirst())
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
            row.artistHit = artistHit
            if let image { row.ready = rest.contains { hasGreenCheck(row: $0, in: image) } || hasGreenCheck(row: artistHit, in: image) }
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
    guard r.width > 2, r.height > 2, let crop = img.cropping(to: r) else { return nil }
    let px = rgba(crop)
    var sx = 0.0, sy = 0.0, n = 0
    for i in stride(from: 0, to: px.count, by: 4) {
        let c = NSColor(srgbRed: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
        guard c.saturationComponent > 0.35, c.brightnessComponent > 0.4 else { continue }
        let h = Double(c.hueComponent) * 2 * .pi
        sx += cos(h); sy += sin(h); n += 1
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

/// Three-way answer so the bot can leave a song alone when it isn't sure.
enum ShinyCheck { case normal, shiny, unsure }
func shinyCheck(_ chip: TextHit, in img: CGImage) -> ShinyCheck {
    let s = chipGlowScore(chip, in: img)
    return s >= 0.25 ? .shiny : s >= 0.07 ? .unsure : .normal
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
    let group = anchor.map { a in middle.filter { abs($0.box.midY - a.box.midY) < 0.2 } } ?? middle
    guard let lo = group.map(\.box.minY).min(), let hi = group.map(\.box.maxY).max() else { return CGPoint(x: 0.5, y: 0.2) }
    // Popup boxes have ~0.05 of padding around their text and buttons; tap a little beyond that.
    let below = lo - 0.11, above = hi + 0.11
    if preferAbove && above < 0.87 { return CGPoint(x: 0.5, y: above) }
    if below > 0.14 { return CGPoint(x: 0.5, y: below) }
    return CGPoint(x: 0.5, y: min(above, 0.85))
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

func click(at p: CGPoint) {
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(60_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(70_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}

/// Click sent straight to the game process: no cursor movement, game doesn't need to be in front.
/// Not every app accepts these, so the engine falls back to normal clicks if they're ignored.
func clickInBackground(at p: CGPoint, pid: pid_t) {
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.postToPid(pid)
    usleep(50_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.postToPid(pid)
}

/// Type text into the frontmost app (used for iPhone Mirroring's Search).
func typeText(_ text: String) {
    for ch in text {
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
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }
}

/// Drag with the mouse (screen coordinates).
func drag(from a: CGPoint, to b: CGPoint) {
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left)?.post(tap: .cghidEventTap)
    for i in 1...12 {
        let t = CGFloat(i) / 12
        let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(12_000)
    }
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left)?.post(tap: .cghidEventTap)
}

/// The phone's home screen (Soundmap got closed).
func isHomeScreen(_ hits: [TextHit]) -> Bool {
    let apps = ["facetime", "photos", "camera", "settings", "app store", "calendar", "maps", "wallet", "notes", "reminders", "clock", "weather", "messages", "phone", "safari", "mail", "music"]
    return hits.filter { apps.contains($0.low) }.count >= 4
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
    private var windowID: CGWindowID = 0
    private var size: CGSize = .zero

    var latest: CGImage? { lock.lock(); defer { lock.unlock() }; return frame }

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
        cfg.queueDepth = 3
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
        lock.lock(); frame = img; lock.unlock()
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

enum CooldownSource: String, CaseIterable { case game = "Game hourglass (read from screen)", counters = "My Epic / Lyrics counters" }

// MARK: - Speed

/// How patient the bot is with the game. Every tap waits for the game to react, then for the screen to hold still.
enum Speed: String, CaseIterable, Identifiable {
    case fast = "Fast", balanced = "Balanced", patient = "Patient"
    var id: String { rawValue }
    var afterTap: Double { switch self { case .fast: return 0.15; case .balanced: return 0.35; case .patient: return 0.7 } }
    var reactWait: Double { switch self { case .fast: return 0.8; case .balanced: return 1.5; case .patient: return 2.5 } }
    var still: Double { switch self { case .fast: return 0.15; case .balanced: return 0.4; case .patient: return 0.8 } }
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
    @Published var cats = Categories.load()

    // Settings (saved between launches)
    @Published var targetApp = Store.str("targetApp", "Soundmap") { didSet { Store.set(targetApp, "targetApp") } }
    @Published var openLabel = Store.str("openLabel", "Open for") { didSet { Store.set(openLabel, "openLabel") } }
    @Published var collectLabel = Store.str("collectLabel", "Collect") { didSet { Store.set(collectLabel, "collectLabel") } }
    @Published var maxCost = Store.int("maxCost", 500) { didSet { Store.set(maxCost, "maxCost") } }
    @Published var budget = Store.int("budget", 5_000) { didSet { Store.set(budget, "budget") } }
    @Published var maxDrops = Store.int("maxDrops", 0) { didSet { Store.set(maxDrops, "maxDrops") } }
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
    @Published var notifyOn = Store.bool("notifyOn", true) { didSet { Store.set(notifyOn, "notifyOn"); if notifyOn { Notify.requestPermission { self.notifyAllowed = $0 } } } }
    @Published var notifyKinds = Set(Store.d.stringArray(forKey: "notifyKinds") ?? NotifyKind.allCases.filter(\.defaultOn).map(\.rawValue)) {
        didSet { Store.set(Array(notifyKinds), "notifyKinds") }
    }
    @Published var notifyEveryQuests = Store.int("notifyEveryQuests", 10) { didSet { Store.set(notifyEveryQuests, "notifyEveryQuests") } }
    @Published var notifyAllowed = true
    /// Sell a quest's reward song when that artist is 1–2 songs from their next tier.
    @Published var sellFromCollection = Store.bool("sellFromCollection", false) { didSet { Store.set(sellFromCollection, "sellFromCollection") } }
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
    var offerStage = 0          // 0 none, 1 adding a song, 2 submitted
    var offerTaps = 0
    var offerScrolls = 0
    var offerSubmittedAt: Date?
    var offerSongName = ""
    var offerOpenedAt = Date.distantPast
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
    @Published var shinySongs: Set<String> = []
    @Published var shiniesProtected = 0
    var protectedOffers = Set<String>()
    var lastQuickKey = ""
    var keyChangedAt = Date.distantPast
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
    var unknownSince: Date?
    var scrollCheck: (hits: [TextHit], down: Bool)?

    init() {
        if lifeSince == 0 { lifeSince = Date().timeIntervalSince1970 }
        if let old = rarityCounts.removeValue(forKey: "Lyric") { rarityCounts["Lyrics", default: 0] += old }
        if !Store.bool("migratedV4", false) {         // faster scans are now cheap: lower the old 1.5 s default
            if interval >= 1.5 { interval = 0.3 }
            Store.set(true, "migratedV4")
        }
        knownSongs = Set(history.compactMap { songKey($0.title, $0.artist) })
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
    }

    /// Send a Mac notification if that kind is switched on (at most once every 2 min per kind, except rare pulls).
    func notify(_ kind: NotifyKind, _ title: String, _ body: String) {
        guard notifyOn, notifyKinds.contains(kind.rawValue) else { return }
        if kind != .rare && kind != .milestone, let t = lastNotified[kind.rawValue], Date().timeIntervalSince(t) < 120 { return }
        lastNotified[kind.rawValue] = Date()
        Notify.send(title, body)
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
    func rememberShiny(_ title: String?, where place: String) {
        guard let t = title, squash(t).count >= 2, t != "?" else { return }
        let k = squash(t)
        if shinySongs.insert(k).inserted { note("✨ Shiny spotted: \(t) (\(place)) — it will never be traded, merged, posted or sold") }
    }
    func isShinyKnown(_ title: String?) -> Bool { title.map { shinySongs.contains(squash($0)) } ?? false }

    /// A row in the collection's sell mode that may be sold: Common/Uncommon, not never-sell, clearly not shiny.
    func sellable(_ chip: TextHit, _ rarity: String, hits: [TextHit], img: CGImage, order: [String]) -> Bool {
        guard order.contains(rarity), !isKept(rarity) else { return false }
        let title = hits.first { t in t.box.maxX < chip.box.minX && abs(t.box.midY - chip.box.midY) < 0.03 && t.box.minX > 0.15 }?.text
        let sc = shinyCheck(chip, in: img)
        if sc == .shiny { rememberShiny(title, where: "your collection") }
        return sc == .normal && !isShinyKnown(title)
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
            if shinyVotes[k]! >= 2 { rememberShiny(r.title, where: "song list") }
        }
        if r.shiny != .normal || isShinyKnown(r.title) { return false }
        return !isKept(r.rarity)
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
        if rewardShots.count > 60 {
            for old in rewardShots.suffix(from: 60) { try? FileManager.default.removeItem(at: old.url) }
            rewardShots = Array(rewardShots.prefix(60))
        }
    }

    /// Write stats for the desktop widget and ask it to refresh.
    func publishWidget(force: Bool = false) {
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
        History.clear(); history = []; knownSongs = []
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
        paused = false; pausedAt = nil; forceInbox = false; forceMarket = false
        waitUntil = nil; waitReason = ""; networkErrors = []; popupsHandled = 0; offersThisVisit = 0
        let keys = [shortcuts[.stop].map { "\($0.label) to stop" }, shortcuts[.pause].map { "\($0.label) to pause" }].compactMap { $0 }
        note("Started \(mode == .quests ? "quests" : "drops").\(keys.isEmpty ? "" : " Press " + keys.joined(separator: ", ") + " from any app.")")
        publishWidget(force: true)
        refreshHotkeys()
        task = Task { [weak self] in
            while let self, !Task.isCancelled, self.running {
                if self.paused { try? await Task.sleep(for: .milliseconds(200)); continue }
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
        running = false
        phase = .searching
        task?.cancel(); task = nil
        paused = false; pausedAt = nil
        refreshHotkeys()
        Task { await feed.stop() }
        note(why)
        publishWidget(force: true)
        if why != "Stopped." && !why.hasPrefix("Stopped (") { notify(.stopped, "Soundmap Stat Tools stopped", why) }
    }

    // MARK: Pause and shortcuts

    /// Pausing holds the run where it is: nothing is reset and it carries on from the same step.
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
        paused = false; pausedAt = nil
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
                if let img = feed.latest { return (win, img) }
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
        return (win, try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg))
    }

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
            if new > 0 && (gameCooldown ?? 0) == 0 { note("⌛ Game cooldown started: \(new)") }
            if new == 0 && (gameCooldown ?? 0) > 0 { note("⌛ Game cooldown finished") }
            gameCooldown = new
        }
    }

    func press(_ hit: TextHit, in win: SCWindow) async {
        // Re-roll only works with Trader+; without it the button just opens a popup — never tap it then.
        if !traderPlus || rerollBlocked, let hits = lastFrame?.1,
           hits.contains(where: { r in
               (squash(r.text).hasSuffix("reroll") || r.low == "re-roll")
                   && abs(r.box.midY - hit.box.midY) < 0.035
                   && hit.box.midX > r.box.minX - 0.12 && hit.box.midX < r.box.maxX + 0.12
           }) {
            Debug.log("blocked a tap on Re-Roll (Trader+ is off)")
            return
        }
        lastTapAt = Date(); tapKey = lastQuickKey
        let f = win.frame  // global points, top-left origin (same space as CGEvent)
        // Safe zone: anything in the bottom ~6% can hit the home bar and close Soundmap.
        let y = min(max(hit.box.midY, 0.065), 0.92)
        if y != hit.box.midY && hit.box.midY < 0.065 { Debug.log("tap raised from y=\(String(format: "%.3f", hit.box.midY)) to the safe zone") }
        let p = CGPoint(x: f.minX + min(max(hit.box.midX, 0.04), 0.96) * f.width, y: f.minY + (1 - y) * f.height)
        guard let pid = win.owningApplication?.processID else { return }
        if backgroundClicks && !bgFailed {
            clickInBackground(at: p, pid: pid); return
        }
        if let app = NSRunningApplication(processIdentifier: pid), !app.isActive {
            app.activate()
            try? await Task.sleep(for: .milliseconds(150))
        }
        click(at: p)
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
            case .update, .signIn, .maintenance where d.hasButtons:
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
            if s.collectButton != nil && (s.rarity == nil || s.title == nil) { snapshot("card-unreadable") }
            lastDetailRead = Date()
            updateTopBar(s)
            if let b = s.balance {
                if startBalance == nil { startBalance = b; note("Starting balance: \(fmt(b)) coins") }
                if let before = balanceBeforeOpen, case .searching = phase, b != before {
                    let actual = before - b + pendingSale
                    if let p = pendingPrice, p != actual {
                        note("⚠︎ Balance says that drop cost \(fmt(actual)), button said \(fmt(p))")
                        // Count what was really paid, so the budget stays right.
                        if actual > p { spent += actual - p; lifeSpent += actual - p }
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
        if holdingOff(now) { return }
        switch phase {

        case .searching:
            if s.collectButton != nil { await handleCard(s, win); return }   // card already up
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
            if let b = balance, b < cost { stop("Not enough coins (\(fmt(b)) < \(fmt(cost)))."); return }
            guard now >= holdOpenUntil else { return }   // a paid drop's card may still be coming
            balanceBeforeOpen = balance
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
                if maxDrops > 0, drops >= maxDrops { stop("Done: pulled \(drops) drops.") }
            }
        }
    }

    /// A new card is showing: record it, then sell or collect it.
    private func handleCard(_ s: Screen, _ win: SCWindow) async {
        drops += 1; lifePulls += 1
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
                rememberShiny(s.title, where: "drop")
                notify(.rare, "✨ Shiny pulled!", "\(s.title ?? "?") — \(s.artist ?? "?")")
            }
            if sc != .normal { kept = true }
        }
        if isShinyKnown(s.title) { kept = true }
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
        // Patience: after a tap, give the game time to react, then let the new screen finish loading.
        let sinceTap = now.timeIntervalSince(lastTapAt)
        if sinceTap < speed.afterTap { return }
        if quickKey == tapKey && sinceTap < speed.reactWait { return }            // the game hasn't reacted yet
        if now.timeIntervalSince(keyChangedAt) < speed.still,
           now.timeIntervalSince(unstableSince ?? now) < 2.5 { return }            // still loading (a screen that never stops moving gets through after 2.5 s)
        let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img)) ?? [] }.value
        lastFrame = (img, hits)

        unstableSince = nil

        if await handlePopup(hits, img, win) { return }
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
                lastCardKey = cardKey; lastCardAt = now; lastCardRetries = 0; lastCardSold = false
                if s.rarity == nil || s.title == nil { snapshot("card-unreadable") }
                recordReceived(s)
                let artistForShot = currentQuest?.artist
                let cardShiny: ShinyCheck = s.rarityHit.map { shinyCheck($0, in: img) } ?? .unsure
                if cardShiny == .shiny {
                    rememberShiny(s.title, where: "quest reward"); note("✨ Shiny reward: \(s.title ?? "?") — keeping it")
                    notify(.rare, "✨ Shiny received!", "\(s.title ?? "?") — \(s.artist ?? "?")")
                }
                // Quest rewards are always kept: the bot never sells a song it got from a quest.
                saveRewardShot(img, s, quest: artistForShot, sold: false)
                await press(c, in: win)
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
            drag(from: CGPoint(x: f.midX, y: f.minY + f.height * 0.3), to: CGPoint(x: f.midX, y: f.minY + f.height * 0.85))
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
            lastNoTrackAt = now
            let artist = currentQuest?.artist ?? lastQuestArtist
            if let a = artist, a != "Current quest", !a.isEmpty, sellFromCollection {
                note("\(a): full catalog collected (No track found) — selling 2 of their songs to keep the quest going")
                sellJob = SellJob(artist: a, questKey: currentQuest?.key)
                pickedRows = []
            } else if let a = artist, a != "Current quest", !a.isEmpty {
                completeArtists.insert(squash(a))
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
            if let t = tabButton("inbox", hits) { await press(t, in: win); await settle() }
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
        switch recoverStep % 6 {
        case 4:
            let p = outsidePopupPoint(hits)
            note("Recovering: tapping just outside the popup"); await tapAt(p.x, p.y, in: win)
        case 5: note("Recovering: pressing Esc"); dismiss(win)
        default:
            let p = backArrowPoint(hits)
            note("Recovering: tapping the back arrow")
            await tapAt(p.x, p.y, in: win)
        }
        await settle()
        if recoverStep % 12 == 0 { snapshot("still-lost") }
        if recoverStep == 10 { notify(.stuck, "Soundmap Stat Tools is stuck", "It's been trying to get back to a known screen for a while. A snapshot was saved.") }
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
            if !tradeRecorded.contains(key) { tradeRecorded.insert(key); tradesDone += 1; lifeTrades += 1; traders.insert(name); note("✓ Trade completed with \(name)"); publishWidget(force: true); notify(.trades, "🤝 Trade completed", "With \(name)") }
        }
        // Trade requests take a couple of seconds to load after a refresh.
        if now.timeIntervalSince(inboxRefreshAt) < 2.5 { questStatus = "Waiting for trade requests to load…"; return }
        guard let from = t.from else {
            if inboxStep == 0, let a = hits.first(where: { $0.low == "active" && $0.box.midY > 0.8 }) {
                inboxStep = 1; await press(a, in: win); await settle(); return          // make sure we're on Active
            }
            if inboxStep <= 1 {
                // Trade requests can be slow to appear in the game: pull down to refresh (the one place we scroll up).
                inboxStep = 2; for _ in 0..<3 { await scroll(win, down: false) }
                inboxRefreshAt = now; questStatus = "Refreshing trade requests…"; return
            }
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
                note("🤝 Accepting \(desc)")
                await press(a, in: win); recordTrade(t)
                tradeTried[sig] = now
            } else if declineUnfair, !t.theirs.isEmpty, why != "I can't read what they're offering", !(why ?? "").hasPrefix("not sure"), let d = t.decline {
                note("Declining \(desc) — \(why!)")
                await press(d, in: win); tradeDone.insert(sig)
            } else {
                note("Leaving \(desc) — \(why!)")
                tradeDone.insert(sig); doneHere(); await goToMap(hits, win); return
            }
            await settle(); return
        }
        if let c = t.confirm {
            if why == nil {
                note("🤝 Confirming \(desc)")
                await press(c, in: win); recordTrade(t); tradeDone.insert(sig)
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
            note("🤝 Starting \(desc)")
            tradeTried[sig] = now
            await tapAt(hs.x, hs.y, in: win); await settle(); return
        }
        // Offer visible but no buttons on screen: they may be just below — look before giving up.
        if why == nil, inboxButtonScrolls < 2 {
            inboxButtonScrolls += 1
            await scroll(win, down: true); await settle(); return
        }
        inboxButtonScrolls = 0
        note("Leaving \(desc)\(why.map { " — \($0)" } ?? "")")
        tradeDone.insert(sig); doneHere(); await goToMap(hits, win)
    }

    private func recordTrade(_ t: TradeView) {
        let sig = t.signature
        guard !tradeRecorded.contains(sig) else { return }
        tradeRecorded.insert(sig)
        tradesDone += 1; lifeTrades += 1
        inventoryChangedAt = Date()
        publishWidget(force: true)
        notify(.trades, "🤝 Trade with \(t.from ?? "someone")", "Their \(t.theirs.joined(separator: "+")) for your \(t.mine.isEmpty ? "nothing" : t.mine.joined(separator: "+"))")
        if let f = t.from { traders.insert(f) }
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
        // Finished quests (green ✓) first: open them and claim the reward.
        // (The quest just finished can still show ✓ for a moment while the list refreshes — skip it for 30 s.)
        if let q = v.quests.first(where: { $0.ready && !isIgnored($0) && !completeArtists.contains(squash($0.artist))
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

        if moved == false || v.signature == lastListSignature { listStale += 1 } else { listStale = 0 }
        lastListSignature = v.signature
        if listStale >= 2 {
            let until = now.addingTimeInterval(Double(questRetryMin) * 60)
            logPassSummary(now)
            let noSongs = skipKind.values.filter { $0 == "nosongs" }.count
            rememberedQuests = triedAt.filter { now.timeIntervalSince($0.value) < 6 * 3600 }.count
            note("Checked every quest — nothing doable right now (remembering \(rememberedQuests) quests, \(noSongs) need songs you don't have yet; they're re-tried when a new song arrives). Next look at \(clock(until)).")
            qphase = .roundWait(until: until)
            listStale = 0
            await leaveQuestList(v, win); return
        }
        questStatus = "Looking for a quest I can do…"
        scrollCheck = (v.hits, true)
        await scroll(win, down: true)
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
        lastRerollAt = Date(); lastRerollTitle = title
        if rerolls == 1 || rerolls % 10 == 0 { note("Re-rolling \(q.artist) (\(why)) — \(rerolls)") }
        questStatus = "Re-rolling \(q.artist)… \(rerolls)"
        questNeeds = nil
        await press(r, in: win)
        qphase = .filling(taps: 0, scrolls: 0)
        await fastRerolls(q, button: r, win: win, from: title)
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
            if claimVisit && v.openButton == nil {
                // The unlock banner takes a moment to load: wait up to 4 s before giving up on this claim.
                if claimWaitStart == nil { claimWaitStart = now }
                if now.timeIntervalSince(claimWaitStart!) < 4 { questStatus = "Waiting for \(q.artist)'s reward to load…"; return }
                note("\(q.artist): no unlock button appeared — will check again later")
                claimVisit = false; claimWaitStart = nil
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
            // Trader+: re-roll every quest until it becomes "Trade with ≤ X people".
            if traderPlus && !rerollBlocked {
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
                if taps == 0, await reroll(v, q, win, "no matching songs") { return }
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
                snapshot("quest-not-unlocking")
                abandon(q, "not enough eligible songs — \(v.toUnlock.map { "still \($0) more needed" } ?? "it still wasn't ready to unlock") (nothing merged)"); await goBack(v, win); return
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
                abandon(q, "not enough eligible songs (found \(taps) of \(n))"); await goBack(v, win); return
            }
            scrollCheck = (v.hits, true)
            await scroll(win, down: true)
            qphase = .filling(taps: taps, scrolls: scrolls + 1)
            await settle()

        default:
            await goBack(v, win)
        }
    }

    // MARK: helpers

    private func due(_ key: String, _ now: Date) -> Bool {
        guard let t = triedAt[key] else { return true }
        if skipKind[key] == "nosongs" {
            // No matching songs last time: only worth another look once a new song has arrived (or after 15 min).
            return inventoryChangedAt > t || now.timeIntervalSince(t) > 15 * 60
        }
        return now.timeIntervalSince(t) > Double(questRetryMin) * 60
    }

    /// Cheapest quest first: fewest songs to merge, then closest to the artist's next tier, then top of the list.
    /// Trade quests that only get opened to re-roll (Trader+) go after merges.
    func questCost(_ q: QuestRow) -> Double {
        let songs = q.kind == "merge" ? Double(firstNumber(q.requirement) ?? 40) : 60
        let tier = Double(q.moreToTier ?? 20)
        return songs * 100 + tier + Double(1 - q.hit.box.midY)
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
        note(claimingTrade ? "✓ Quest done: claimed \(q.artist)'s trade-quest reward" : "✓ Quest done: merged \(n) songs for \(q.artist)")
        claimingTrade = false
        questTitle = ""; questAdded = 0; questNeeded = 0
        publishWidget(force: true)
        currentQuest = nil
        qphase = .navigate
    }

    private func abandon(_ q: QuestRow, _ why: String) {
        triedAt[q.key] = Date()
        if why.contains("don't have matching songs") || why.contains("not enough eligible songs") { skipKind[q.key] = "nosongs" }
        else { skipKind[q.key] = nil }
        claimingTrade = false; claimVisit = false; claimWaitStart = nil
        questTitle = ""; questAdded = 0; questNeeded = 0
        if why != "trade quest kept" { questsSkipped += 1; note("Skipping \(q.artist): \(why)") }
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
        note("\(isKeptR ? "★ " : "")Collecting \(s.title ?? "?") — \(s.artist ?? "?") [\(r) · \(g)]")
        if isKeptR { notify(.rare, "★ \(r) received!", "\(s.title ?? "?") — \(s.artist ?? "?")") }
        let p = Pull(t: Date().timeIntervalSince1970, cost: 0, rarity: r, genre: g,
                     title: s.title ?? "", artist: s.artist ?? "", sell: s.sellValue, action: "received")
        history.append(p); History.append(p)
        if let k = songKey(s.title, s.artist) { knownSongs.insert(k) }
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
            if let h = hits.first(where: { $0.low.contains("more song") && $0.low.contains("unlock") }), let left = firstNumber(h.text) {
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
    func settle() async { try? await Task.sleep(for: .milliseconds(90)) }

    func tapAt(_ x: CGFloat, _ y: CGFloat, in win: SCWindow) async {
        await press(TextHit(text: "", box: CGRect(x: x, y: y, width: 0, height: 0)), in: win)
    }

    /// Scroll the game window. Direction self-corrects if the system flips it.
    func scroll(_ win: SCWindow, down: Bool) async {
        lastScrollAt = Date(); lastTapAt = Date(); tapKey = lastQuickKey
        let f = win.frame
        let p = CGPoint(x: f.midX, y: f.minY + f.height * 0.55)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        let step = Int32(45 * (down ? scrollSign : -scrollSign))
        for _ in 0..<4 {
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// Did the content move after a scroll? (Used to notice the end of a list.)
    private func checkScroll(before: (hits: [TextHit], down: Bool), after: [TextHit]) -> Bool {
        var deltas: [CGFloat] = []
        for a in after where a.text.count >= 4 {
            if let b = before.hits.first(where: { $0.text == a.text }) { deltas.append(a.box.midY - b.box.midY) }
        }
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
            let order = ["Common", "Uncommon"]
            let rows = hits.filter { $0.box.midY > sellBtn.box.maxY + 0.02 && $0.box.midY < 0.85 && $0.text.count <= 14 }
                .compactMap { chip -> (TextHit, String)? in match(chip.text, in: cats.rarities).map { (chip, $0) } }
                .filter { pair in sellable(pair.0, pair.1, hits: hits, img: img, order: order) }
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
            note("⚠︎ No Common/Uncommon songs of \(job.artist) to sell — skipping their quests")
            completeArtists.insert(squash(job.artist))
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
                    completeArtists.remove(squash(job.artist))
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
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(shot.rarity).font(.caption).foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                Text(shot.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(Theme.muted)
            }
        }
        .frame(width: size, alignment: .leading)
        .onHover { hover = $0 }
        .help("\(shot.title) — \(shot.artist)")
    }
}

// MARK: - Soundmap-style building blocks (dark, rounded, green pills, Liquid Glass)

/// Soft green and purple glows behind the glass panels, like Soundmap's quest cards.
struct AppBackground: View {
    var body: some View {
        ZStack {
            Theme.base
            RadialGradient(colors: [Theme.accent.opacity(0.16), .clear], center: .topLeading, startRadius: 20, endRadius: 520)
            RadialGradient(colors: [Color(red: 0.55, green: 0.32, blue: 0.95).opacity(0.14), .clear], center: .bottomTrailing, startRadius: 20, endRadius: 560)
        }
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
struct RewardsPage: View {
    @ObservedObject var e: Engine
    let columns = [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 18)]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Quest rewards").font(Theme.display(28)).foregroundStyle(Theme.ink)
                        Text(e.rewardShots.isEmpty ? "Songs you get from quests show up here while the app is open."
                             : "\(e.rewardShots.count) pictures, kept until the app quits.")
                            .font(.callout).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if !e.rewardShots.isEmpty {
                        Button("Show in Finder") { NSWorkspace.shared.open(RewardShot.folder) }
                        Button("Delete all", role: .destructive) { e.deleteAllRewards() }
                    }
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                    ForEach(e.rewardShots) { shot in
                        RewardThumb(shot: shot, color: e.color(rarity: shot.rarity), size: 150) { e.deleteReward(shot) }
                    }
                }
            }
            .padding(28)
        }
        .background(AppBackground())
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
struct IconTile: View {
    let icon: String
    let color: Color
    var size: CGFloat = 28
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        let c = color.readable(scheme, contrast)
        Image(systemName: icon).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [c, c.opacity(0.72)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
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
    case dashboard = "Dashboard", activity = "Activity", rewards = "Rewards", collection = "Collection", guide = "Guide", settings = "Settings"
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .dashboard: return .green
        case .activity: return .blue
        case .collection: return .purple
        case .guide: return .teal
        case .rewards: return .pink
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
        case .settings: return "gearshape"
        }
    }
}

enum LogFilter: String, CaseIterable { case all = "All", quests = "Quests", trades = "Trades", drops = "Drops", problems = "Problems" }

struct ContentView: View {
    @StateObject var e = Engine()
    @AppStorage("lastPage") var lastPage = Page.dashboard.rawValue
    var page: Page? { Page(rawValue: lastPage) ?? .dashboard }
    var pageBinding: Binding<Page?> { Binding(get: { Page(rawValue: lastPage) ?? .dashboard }, set: { lastPage = ($0 ?? .dashboard).rawValue }) }
    @State var showAccount = false
    @State var logFilter: LogFilter = .all
    @State var settingsQuery = ""
    @State var settingsCategory: SettingsCategory = .quests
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
                case .activity: activity.background(AppBackground())
                case .collection: collection.background(AppBackground())
                case .guide: GuidePage().background(AppBackground())
                case .rewards: RewardsPage(e: e)
                case .settings: settings.searchable(text: $settingsQuery, placement: .toolbar, prompt: "Search settings").background(AppBackground())
                }
            }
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
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            e.refreshPermissions()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if !(e.screenOK && e.axOK) { e.refreshPermissions() }
            e.pruneRewards()
        }
        .onAppear { e.publishWidget(force: true); e.checkNotifyPermission(); e.refreshHotkeys() }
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
            header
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
                    ribbon
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity)
            rewardsStrip
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .frame(maxWidth: 1100, maxHeight: .infinity, alignment: .topLeading)
        .background(AppBackground())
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
                                .font(.callout.monospacedDigit()).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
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
            HStack(alignment: .top, spacing: 0) {
                ForEach(tiles, id: \.0) { t in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.1 < 0 ? "–" : fmt(t.1)).font(Theme.display(t.0 == "Quests" ? 30 : 22)).monospacedDigit().foregroundStyle(Theme.ink)
                            .lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
                        HStack(spacing: 4) {
                            Text(t.0).foregroundStyle(Theme.muted)
                            if t.2 > 0 { Text("+\(t.2)").foregroundStyle(Theme.accent).monospacedDigit() }
                        }
                        .font(.caption).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                        .foregroundStyle(step >= n ? Theme.ink : Theme.muted).lineLimit(1)
                }
                .frame(maxWidth: .infinity)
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
                .contentTransition(.numericText(countsDown: true))
            HStack(spacing: 12) {
                ForEach(timers.filter { $0.name != next?.name }, id: \.name) { t in
                    Text(e.running ? "\(t.name) \(t.at <= now ? "due" : clock(t.at.timeIntervalSince(now)))" : idleTimerText(t.name))
                        .font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
                }
            }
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
    var header: some View {
        HStack(alignment: .center, spacing: 14) {
            StatusDot(on: e.running, paused: e.paused)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.paused ? "Paused" : e.running ? "Running" : "Stopped")
                    .font(Theme.display(26)).foregroundStyle(e.paused ? Theme.pause : Theme.ink).lineLimit(1).fixedSize()
                Text(e.running ? e.phaseText : "\(e.mode.rawValue) mode, ready to start\(e.shortcuts[.stop].map { " · \($0.label) stops" } ?? "")\(e.shortcuts[.pause].map { ", \($0.label) pauses" } ?? "")")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer()
            OptionPills(options: Mode.allCases, selection: $e.mode) { $0.rawValue }
                .padding(4).glassEffect(.regular, in: Capsule())
                .disabled(e.running).opacity(e.running ? 0.6 : 1)
            if e.mode == .drops {
                Button("Test scan") { e.testScan() }.buttonStyle(PillButtonStyle(fill: Color.white.opacity(0.12), ink: Theme.ink)).disabled(e.running)
            }
            if e.running {
                Button(e.paused ? "Resume" : "Pause") { e.togglePause() }
                    .buttonStyle(PillButtonStyle(fill: e.paused ? Theme.accent : Theme.pause, ink: .black))
                    .help(e.shortcuts[.pause].map { "Pause or resume (\($0.label))" } ?? "Pause or resume")
            }
            Button(e.running ? "Stop" : "Start") { e.toggle() }
                .buttonStyle(PillButtonStyle(fill: e.running ? Theme.stop : Theme.accent, ink: e.running ? .white : .black))
                .keyboardShortcut(.defaultAction)
        }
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
            controlRow("Speed") {
                OptionPills(options: Speed.allCases, selection: $e.speed) { $0.rawValue }
                Text(e.speed == .fast ? "Quickest, for a fast connection" : e.speed == .balanced ? "Waits for each screen to load" : "Extra time for a slow connection")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
            }
            controlRow("Trader+") {
                OptionPills(options: [false, true], selection: $e.traderPlus) { $0 ? "On" : "Off" }
                if e.traderPlus {
                    Text("Re-roll until Trade with").foregroundStyle(Theme.muted).padding(.leading, 8)
                    OptionPills(options: [3, 4, 5, 8, 10], selection: $e.tradeMaxPeople) { "\($0)" }
                }
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(spacing: 18) {
                Label(e.readyQuestsSeen == 0 ? "No quests ready" : "\(e.readyQuestsSeen) ready to claim", systemImage: "checkmark.circle")
                if e.rememberedQuests > 0 { Label("\(e.rememberedQuests) quests remembered", systemImage: "brain") }
                Label(e.shinySongs.isEmpty ? "No shinies seen" : "\(e.shinySongs.count) shinies protected", systemImage: "sparkles")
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

    func controlRow<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(label).foregroundStyle(Theme.muted).lineLimit(1).frame(width: 120, alignment: .leading)
                content()
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(label).foregroundStyle(Theme.muted).lineLimit(1)
                ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 10) { content() } }
            }
        }
    }

    // MARK: activity ribbon — the one bold element: every action as a tick on a 15-minute timeline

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
            row("Quests per hour", e.questsPerHour.map(fmt) ?? "Starts after the first quest", nil)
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
                if let extra { Text(extra).font(.callout.monospacedDigit()).foregroundStyle(Theme.accent).lineLimit(1) }
                Text(value).font(Theme.figure).monospacedDigit().foregroundStyle(Theme.ink)
                    .frame(minWidth: 56, alignment: .trailing)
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
                            RewardThumb(shot: shot, color: e.color(rarity: shot.rarity), size: 84) { e.deleteReward(shot) }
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
                Button("Log file") { NSWorkspace.shared.open(Debug.logURL) }
                    .buttonStyle(PillButtonStyle(fill: Color.white.opacity(0.1), ink: Theme.ink))
                Button("Snapshots") { NSWorkspace.shared.open(Debug.folder) }
                    .buttonStyle(PillButtonStyle(fill: Color.white.opacity(0.1), ink: Theme.ink))
                    .help("Screens the bot saved when something went wrong")
                Button("Clear") { e.log.removeAll() }
                    .buttonStyle(PillButtonStyle(fill: Color.white.opacity(0.1), ink: Theme.ink))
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
        Card(title: "Coin economics", icon: "chart.bar.xaxis", tint: .yellow) {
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
                Section("Game window") {
                    Picker("Read from", selection: $e.targetApp) {
                        Text("Soundmap (Mac app)").tag("Soundmap")
                        Text("iPhone Mirroring").tag("iPhone Mirroring")
                    }.disabled(e.running)
                    DecimalStepper(label: "Check for new drops every", value: $e.interval, range: 0.1...10, step: 0.1, suffix: "s", tint: .teal)
                    Toggle("Live screen feed", isOn: $e.liveFeed)
                    Toggle("Background clicks (experimental)", isOn: $e.backgroundClicks)
                    if e.backgroundClicks {
                        Text("Falls back to normal clicks if ignored.").font(.caption).subtle()
                    }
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
            if show("quests re-check skipped minutes merge reward sell tier trader+ re-roll reroll people username inbox offers", .quests) {
                Section("Quests") {
                    NumStepper(label: "Re-check skipped quests after", value: $e.questRetryMin, range: 1...240, suffix: "min", tint: .green)
                    Text("Claims finished quests first, then completes merge quests. Radiant Artist and Weekly Shiny quests are skipped.")
                        .font(.caption).subtle()
                    Toggle("Sell 2 songs when an artist's catalog is complete", isOn: $e.sellFromCollection)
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
            if show("spending budget skip drops costing stop after pulls coins", .drops) {
                Section("Spending (Drops)") {
                    NumStepper(label: "Skip drops costing more than", value: $e.maxCost, range: 0...100_000, step: 10, suffix: "coins", tint: .yellow)
                    NumStepper(label: "Session budget", value: $e.budget, range: 0...10_000_000, step: 500, suffix: "coins", zeroText: "no limit", tint: .yellow)
                    NumStepper(label: "Stop after", value: $e.maxDrops, range: 0...10_000, step: 10, suffix: "pulls", zeroText: "no limit", tint: .yellow)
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
         "spending budget skip drops costing stop after pulls coins",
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
    GuideSection(title: "Selling", icon: "dollarsign.circle.fill", color: .yellow, items: [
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
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}

struct SoundMapToolsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Window("Soundmap Stat Tools", id: "main") { ContentView() }
            .defaultSize(width: 1040, height: 760)
            .windowResizability(.contentMinSize)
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
    for q in v.quests { print("  quest:", q.artist, "→", q.requirement, "[\(q.kind)]", q.moreToTier.map { "(\($0) to next tier)" } ?? "", q.ready ? "✓ READY" : "") }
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
