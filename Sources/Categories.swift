// Soundmap Stat Tools — Categories.swift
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
