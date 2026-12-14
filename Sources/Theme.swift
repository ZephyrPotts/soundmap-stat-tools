// Soundmap Stat Tools — Theme.swift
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
                    Text(LocalizedStringKey(label(o)))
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
            Text("Zips your stats, showcase, XP, artist memory, event prizes and settings (not the debug screenshots). A backup is also made automatically the first time a new version opens; the newest 3 are kept.")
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
