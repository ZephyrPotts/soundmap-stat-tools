// Soundmap Stat Tools — NowPlaying.swift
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
        // Nothing to colour while the window can't be seen: skip asking Music/Spotify.
        guard enabled, !busy, AppVisibility.shared.visible else { return }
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
    @ObservedObject private var vis = AppVisibility.shared
    var body: some View {
        let c = (colors + colors + colors).prefix(9).map { $0 }
        TimelineView(.animation(minimumInterval: 1 / 6, paused: reduceMotion || !vis.visible)) { ctx in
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
