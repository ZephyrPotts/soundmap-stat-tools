// Soundmap Stat Tools — ScreenReading.swift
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
