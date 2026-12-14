// Soundmap Stat Tools — SongRows.swift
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
