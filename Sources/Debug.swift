// Soundmap Stat Tools — Debug.swift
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
