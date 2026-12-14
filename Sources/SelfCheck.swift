// Soundmap Stat Tools — SelfCheck.swift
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
