// Soundmap Stat Tools — AlertsAndBackups.swift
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
/// Made automatically when the app is updated (newest 3 kept), or any time from Settings → Advanced.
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
        p.arguments = ["-r", "-q", "-y", out.path, ".", "-x", "debug/*", "promo/*", "selfcheck/*", "trades/*", "*.DS_Store", "log.txt.old"]
        do { try p.run(); p.waitUntilExit() } catch { return nil }
        guard p.terminationStatus == 0 else { return nil }
        if dest == nil {
            let all = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "zip" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
            for old in all.dropFirst(3) { try? fm.removeItem(at: old) }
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
