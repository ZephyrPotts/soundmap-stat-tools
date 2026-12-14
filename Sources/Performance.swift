// Soundmap Stat Tools — Performance.swift
// Keeps the app light: decorative animations only run while the window can actually be seen.
import SwiftUI
import AppKit

/// Whether any of the app's windows is on screen (not minimised, hidden, covered or on another desktop).
/// Snow, lights, the Now Playing background, glows and card effects pause when it isn't, so the app uses
/// almost no CPU in the background while the bot runs.
@MainActor final class AppVisibility: ObservableObject {
    static let shared = AppVisibility()
    @Published private(set) var visible = true

    private init() {
        let nc = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSApplication.didHideNotification,
                     NSApplication.didUnhideNotification, NSApplication.didBecomeActiveNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppVisibility.shared.update() }
            }
        }
        update()
    }

    func update() {
        let now = !NSApp.isHidden && NSApp.windows.contains {
            $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) && $0.frame.width > 300
        }
        if now != visible { visible = now }
    }
}

/// Keeps the data folder small: trims old debug screenshots (by age, count and total size) in the background.
/// Your stats, showcase, XP, artist memory and the self-check screenshots are never touched.
enum Housekeeping {
    static let debugLimit = 25 * 1_000_000          // bytes kept in debug/
    static let leadUpKeep = 6                       // "…-lead-up" folders kept
    static let maxAge: TimeInterval = 7 * 86400     // lead-up folders older than this go

    static func runInBackground() {
        DispatchQueue.global(qos: .utility).async { trimDebug() }
    }

    static func size(of url: URL) -> Int {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }
        let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        var total = 0
        while let f = e?.nextObject() as? URL { total += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return total
    }

    static func trimDebug() {
        let fm = FileManager.default
        let dir = Debug.folder
        guard var items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        // Lead-up folders: drop old ones, then keep the newest few.
        let leadUps = items.filter { $0.lastPathComponent.hasSuffix("-lead-up") }.sorted { date($0) > date($1) }
        for (i, f) in leadUps.enumerated() where i >= leadUpKeep || Date().timeIntervalSince(date(f)) > maxAge {
            try? fm.removeItem(at: f)
        }
        // Then, oldest first, until the folder is under the size limit.
        items = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).sorted { date($0) < date($1) }
        var total = items.reduce(0) { $0 + size(of: $1) }
        for f in items where total > debugLimit {
            total -= size(of: f)
            try? fm.removeItem(at: f)
        }
    }
}

/// Settings → Advanced → Storage: what the app keeps on disk, and a clean-up that moves old debug screenshots
/// and promo captures to the Trash (so nothing is lost for good by accident).
struct StorageSettings: View {
    @State private var sizes: [(String, Int)] = []
    @State private var status: String?
    @State private var working = false
    private var data: URL { Categories.dataFolder }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if sizes.isEmpty { ProgressView().controlSize(.small) }
            ForEach(sizes, id: \.0) { row in
                HStack {
                    Text(LocalizedStringKey(row.0)).font(row.0 == "Total" ? .callout.weight(.bold) : .callout)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: Int64(row.1), countStyle: .file))
                        .font(.callout.monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
            HStack {
                Button(working ? "Cleaning up…" : "Clean up") { cleanUp() }.disabled(working)
                Button { NSWorkspace.shared.open(data) } label: { Image(systemName: "folder") }.buttonStyle(.borderless)
                    .help("Show the data folder")
                Spacer()
                if let s = status { Text(s).font(.caption).foregroundStyle(Theme.muted) }
            }
            Text("Clean up moves debug screenshots and promo captures to the Trash. Your stats, showcase, XP, artist memory and the self-check screenshots stay. Debug screenshots are also trimmed to 25 MB automatically.")
                .font(.caption).subtle()
        }
        .onAppear(perform: measure)
    }

    private func measure() {
        let data = self.data
        DispatchQueue.global(qos: .utility).async {
            let parts: [(String, URL)] = [
                ("Debug screenshots", data.appendingPathComponent("debug")),
                ("Self-check screenshots", data.appendingPathComponent("selfcheck")),
                ("Promo captures", data.appendingPathComponent("promo")),
                ("Showcase and event prizes", data.appendingPathComponent("showcase")),
                ("Backups", Backup.folder),
            ]
            var rows = parts.map { ($0.0, Housekeeping.size(of: $0.1)) }
            rows[3].1 += Housekeeping.size(of: data.appendingPathComponent("events"))
            let all = Housekeeping.size(of: data) + Housekeeping.size(of: Backup.folder)
            rows.append(("Everything else (stats, logs, settings)", max(0, all - rows.map(\.1).reduce(0, +))))
            rows.append(("Total", all))
            DispatchQueue.main.async { sizes = rows }
        }
    }

    private func cleanUp() {
        working = true
        let data = self.data
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            var moved = 0, bytes = 0
            for sub in ["debug", "promo"] {
                let dir = data.appendingPathComponent(sub)
                for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                    let b = Housekeeping.size(of: f)
                    if (try? fm.trashItem(at: f, resultingItemURL: nil)) != nil { moved += 1; bytes += b }
                }
            }
            DispatchQueue.main.async {
                working = false
                status = moved == 0 ? "Nothing to clean up." : "Moved \(moved) item\(moved == 1 ? "" : "s") (\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))) to the Trash."
                measure()
            }
        }
    }
}

/// The app's language: the Mac's own setting, English or Spanish (this app only; needs a restart).
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, en, es
    var id: String { rawValue }
    /// Shown in its own language, so it's findable whichever language is on.
    var name: String { switch self { case .system: return "System (Sistema)"; case .en: return "English"; case .es: return "Español" } }
    static var current: AppLanguage {
        guard let l = (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String])?.first
        else { return .system }
        return l.hasPrefix("es") ? .es : .en
    }
    func apply() {
        switch self {
        case .system: UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        case .en: UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
        case .es: UserDefaults.standard.set(["es"], forKey: "AppleLanguages")
        }
    }
}

/// Settings → Advanced → Language (and the first page of the setup guide).
struct LanguagePicker: View {
    @State private var choice = AppLanguage.current
    @State private var changed = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Language / Idioma", selection: $choice) {
                ForEach(AppLanguage.allCases) { Text(verbatim: $0.name).tag($0) }
            }
            .onChange(of: choice) { _, l in l.apply(); changed = true }
            if changed {
                HStack {
                    Text(verbatim: "Restart to switch language · Reinicia para cambiar de idioma").font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button("Relaunch") { Engine.shared.relaunch() }
                }
            }
        }
    }
}

/// Translates text built in code (status lines, tile labels). Returns the English text when there's no translation.
func L(_ s: String) -> String { NSLocalizedString(s, comment: "") }
