// Soundmap Stat Tools — Updater.swift
// One-click updates: download the new release from GitHub, check it's genuinely this app (same identity, newer
// version, signed with the "Soundmap Stat Tools Release" certificate), then swap it in and reopen.
import SwiftUI
import AppKit

struct UpdateError: Error { let message: String }

@MainActor final class Updater: ObservableObject {
    static let shared = Updater()
    @Published var status = ""
    @Published var working = false

    nonisolated static let releaseSigner = "Soundmap Stat Tools Release"
    nonisolated static let bundleID = "local.soundmaptools"

    /// True when this copy was signed with the release certificate (a copy you built yourself isn't, and macOS
    /// will ask for its permissions again after switching to a release).
    nonisolated static func isReleaseSigned(_ app: URL) -> Bool {
        signer(of: app) == releaseSigner
    }
    /// Worked out once (it runs codesign).
    nonisolated static let thisCopyIsRelease: Bool = isReleaseSigned(Bundle.main.bundleURL)

    /// The first signing authority of an app ("Soundmap Stat Tools Release", "Apple Development: …").
    nonisolated static func signer(of app: URL) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["-dvv", app.path]
        let pipe = Pipe(); p.standardError = pipe; p.standardOutput = Pipe()
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return out.split(separator: "\n").first { $0.hasPrefix("Authority=") }.map { String($0.dropFirst("Authority=".count)) }
    }

    nonisolated static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardOutput = Pipe(); p.standardError = Pipe()
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit(); return p.terminationStatus
    }

    /// Downloads and checks the update. Returns the path of the checked app, or nil (with `status` saying why).
    /// Used by `install` and by the `--update-check-download` test command.
    nonisolated static func downloadAndVerify(zip: URL, version: String) async -> Result<URL, UpdateError> {
        // Only this app's own GitHub release downloads (GitHub then redirects to its file server, which is fine).
        guard zip.scheme == "https", zip.host == "github.com",
              zip.path.hasPrefix("/ZephyrPotts/soundmap-stat-tools/releases/download/"), zip.pathExtension == "zip" else {
            return .failure(UpdateError(message: "The update isn't on this app's GitHub page — not installing it."))
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("smt-update-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        guard let (file, resp) = try? await URLSession.shared.download(from: zip),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return .failure(UpdateError(message: "Couldn't download the update. Try again later.")) }
        let zipFile = work.appendingPathComponent("update.zip")
        try? FileManager.default.moveItem(at: file, to: zipFile)
        guard run("/usr/bin/ditto", ["-x", "-k", zipFile.path, work.appendingPathComponent("unzipped").path]) == 0 else {
            return .failure(UpdateError(message: "The download couldn't be opened."))
        }
        let apps = (try? FileManager.default.contentsOfDirectory(at: work.appendingPathComponent("unzipped"), includingPropertiesForKeys: nil)) ?? []
        guard let app = apps.first(where: { $0.pathExtension == "app" }),
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == bundleID else {
            return .failure(UpdateError(message: "The download isn't Soundmap Stat Tools — not installing it."))
        }
        let v = info["CFBundleShortVersionString"] as? String ?? "?"
        guard v == version else { return .failure(UpdateError(message: "The download is version \(v), not \(version) — not installing it.")) }
        guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) == 0, signer(of: app) == releaseSigner else {
            return .failure(UpdateError(message: "The download isn't signed by the Soundmap Stat Tools release certificate — not installing it."))
        }
        return .success(app)
    }

    func install(_ u: Engine.UpdateInfo, engine e: Engine) {
        guard !e.running else { status = "Stop the bot first."; return }
        guard let zip = u.zip else { NSWorkspace.shared.open(u.url); return }
        guard Engine.isNewer(u.version, than: Engine.appVersion) else { status = "You already have the latest version."; return }
        working = true; status = "Downloading \(u.version)…"
        Task {
            let r = await Updater.downloadAndVerify(zip: zip, version: u.version)
            switch r {
            case .failure(let why):
                status = why.message; working = false
            case .success(let newApp):
                status = "Installing \(u.version)…"
                swapAndRelaunch(newApp)
            }
        }
    }

    /// Replaces this app with the new one once it has quit, then opens it. The old copy is kept aside until the
    /// new one is in place, and put back if the move fails.
    private func swapAndRelaunch(_ newApp: URL) {
        let current = Bundle.main.bundleURL
        let aside = newApp.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("previous.app")
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        if mv "\(current.path)" "\(aside.path)"; then
          if mv "\(newApp.path)" "\(current.path)"; then rm -rf "\(aside.path)"; else mv "\(aside.path)" "\(current.path)"; fi
        fi
        open "\(current.path)"
        """
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", script]
        do { try p.run() } catch { status = "Couldn't start the update."; working = false; return }
        e_note("Updating — the app will reopen in a moment.")
        NSApp.terminate(nil)
    }

    private func e_note(_ s: String) { Engine.shared.note(s) }
}

/// The update banner's dialog and the Settings button both use this.
struct InstallUpdateButton: View {
    @ObservedObject var e: Engine
    @ObservedObject var up = Updater.shared
    let u: Engine.UpdateInfo
    var banner = false
    @State private var confirm = false
    var body: some View {
        Group {
            if banner {
                Button { confirm = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: up.working ? "hourglass" : "arrow.down.circle.fill").foregroundStyle(.black)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Version \(u.version) is out").font(.callout.weight(.semibold)).foregroundStyle(.black)
                            Text(up.working ? up.status : (up.status.isEmpty ? "Click to install" : up.status)).font(.caption).foregroundStyle(.black.opacity(0.7)).lineLimit(2)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Button(up.working ? up.status : "Install \(u.version)") { confirm = true }
            }
        }
            .disabled(up.working || e.running)
            .help(e.running ? "Stop the bot to update" : "Download, check and install the update, then reopen")
            .confirmationDialog("Install version \(u.version)?", isPresented: $confirm) {
                Button("Install and reopen") { up.install(u, engine: e) }
                Button("Read what's new") { NSWorkspace.shared.open(u.url) }
                Button("Later", role: .cancel) {}
            } message: {
                Text(Updater.thisCopyIsRelease
                     ? "The app downloads the update from GitHub, checks it's genuine, then reopens. Your stats and settings stay."
                     : "This copy was built on this Mac, so after updating macOS will ask for Screen Recording and Accessibility again (use “Reset and ask again”). Your stats and settings stay.")
            }
    }
}
