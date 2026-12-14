// Soundmap Stat Tools — QuestScreens.swift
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
