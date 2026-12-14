// Soundmap Stat Tools — Onboarding.swift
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

// MARK: - UI polish hook

extension View {
    /// Fallback for `.uiPolish`: does nothing. polish.swift has the real one (Swift picks it over this one because
    /// this has an extra defaulted parameter), so removing polish.swift simply turns the polish off.
    func uiPolish(e: Engine, page: String, _ fallback: Void = ()) -> some View { self }
}

// MARK: - First-run setup guide

/// Opens on the first launch of a new install (and from Settings → Advanced): permissions, how you play,
/// what the bot may do, and which mode to start in. Everything that sells, trades or spends stays off unless switched on here.
struct SetupGuide: View {
    @ObservedObject var e: Engine
    var close: () -> Void
    @State private var step = 0
    private let steps = ["Welcome", "Permissions", "How you play", "What it may do", "Ready"]

    var body: some View {
        VStack(spacing: 0) {
            // progress dots
            HStack(spacing: 8) {
                ForEach(steps.indices, id: \.self) { i in
                    Capsule().fill(i <= step ? Theme.accent : Color.white.opacity(0.12))
                        .frame(width: i == step ? 26 : 8, height: 8)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: step)
            .padding(.top, 22)

            Group {
                switch step {
                case 0: welcome
                case 1: permissions
                case 2: howYouPlay
                case 3: whatItMayDo
                default: ready
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 34).padding(.top, 22)
            .id(step)

            HStack {
                if step > 0 { Button("Back") { step -= 1 }.buttonStyle(.borderless) }
                Spacer()
                Button("Skip") { finish() }.buttonStyle(.borderless).foregroundStyle(Theme.muted)
                Button(step == steps.count - 1 ? "Finish" : "Continue") {
                    if step == steps.count - 1 { finish() } else { step += 1 }
                }
                .buttonStyle(PillButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .padding(24)
        }
        .frame(width: 600, height: 540)
        .background(Theme.base)
        .environment(\.colorScheme, .dark)
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            if step == 1 { e.refreshPermissions() }
        }
    }

    private func finish() { Store.set(true, "setupDone"); close() }

    private func title(_ t: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t).font(Theme.display(30)).foregroundStyle(Theme.ink)
            Text(LocalizedStringKey(sub)).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 14)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Welcome to Soundmap Stat Tools", "It plays Soundmap's quest grind for you: merges songs, claims rewards, handles trades and opens drops, while you watch or do something else.")
            Label("Never spends gems, diamonds or real money.", systemImage: "checkmark.shield.fill").foregroundStyle(Theme.accent)
            Label("Never trades, merges, posts or sells shinies or rare cards.", systemImage: "sparkles").foregroundStyle(Theme.ink)
            Label("Anything that sells, trades or spends coins starts off.", systemImage: "switch.2").foregroundStyle(Theme.ink)
            LanguagePicker().frame(maxWidth: 360).padding(.top, 4)
            Text("This app is unofficial and not affiliated with Soundmap. Automating a game can break its terms of service — use it at your own risk.")
                .font(.caption).foregroundStyle(.orange).padding(.top, 8)
        }
    }

    private func permRow(_ name: String, _ why: String, _ ok: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(ok ? Theme.accent : Theme.muted)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(name)).font(.headline)
                Text(LocalizedStringKey(why)).font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Two permissions", "macOS asks you to allow these once. They tick themselves off here when they're on.")
            permRow("Screen Recording", "So the bot can see the game window. It only captures that window.", e.screenOK)
            permRow("Accessibility", "So it can tap and scroll in the game, and so Esc and ⌘9 work from any app.", e.axOK)
            HStack {
                Button("Open System Settings") { e.requestPermissions() }
                if !(e.screenOK && e.axOK) {
                    Button("Relaunch") { e.relaunch() }.buttonStyle(.borderless)
                }
            }
            .padding(.top, 4)
            if !(e.screenOK && e.axOK) {
                Text("Turned them on but they don't tick? Press Relaunch: macOS sometimes needs the app restarted.").font(.caption).subtle()
            }
        }
    }

    private var howYouPlay: some View {
        VStack(alignment: .leading, spacing: 12) {
            title("How do you play Soundmap?", "The bot reads whichever window you choose here. You can change it later in Settings → Advanced.")
            ForEach([("iPhone Mirroring", "iPhone Mirroring", "The game on your iPhone, shown on the Mac (macOS 15 or later)."),
                     ("Soundmap", "Soundmap (Mac app)", "The iPhone/iPad app running on an Apple-silicon Mac.")], id: \.0) { tag, name, sub in
                Button { e.targetApp = tag } label: {
                    HStack(spacing: 12) {
                        Image(systemName: e.targetApp == tag ? "largecircle.fill.circle" : "circle").font(.title2)
                            .foregroundStyle(e.targetApp == tag ? Theme.accent : Theme.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalizedStringKey(name)).font(.headline).foregroundStyle(Theme.ink)
                            Text(LocalizedStringKey(sub)).font(.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                    }
                    .padding(12).contentShape(Rectangle())
                    .background(RoundedRectangle(cornerRadius: 12).fill(e.targetApp == tag ? Theme.accent.opacity(0.12) : Theme.panel))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var whatItMayDo: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("What may it do?", "Switch on only what you want. All of these can be changed later in Settings.")
            choice("Accept fair trade offers in my inbox", $e.inboxOn)
            choice("Post Common/Uncommon songs on the market", $e.listOn)
            choice("Sell 2 songs when an artist's catalog is full", $e.sellFromCollection)
            choice("Use Trader+ re-rolls (only if you have Super Trader Boost)", $e.traderPlus)
            choice("Mac notifications (Epics, shinies, if it gets stuck)", $e.notifyOn)
            Text("Shinies, Epics and other rare cards are never traded, merged, posted or sold, whatever you choose here.").font(.caption).subtle().padding(.top, 4)
        }
        .toggleStyle(.switch)
    }

    private func choice(_ label: String, _ on: Binding<Bool>) -> some View {
        HStack {
            Text(LocalizedStringKey(label)).foregroundStyle(Theme.ink)
            Spacer()
            Toggle("", isOn: on).labelsHidden().toggleStyle(.switch)
        }
        .padding(.vertical, 2)
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("You're set", "Pick a mode. Open Soundmap on the map screen, then press Start on the Dashboard.")
            HStack(spacing: 12) {
                ForEach(Mode.allCases, id: \.self) { m in
                    Button { e.mode = m } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(m.rawValue).font(.headline).foregroundStyle(Theme.ink)
                            Text(m == .quests ? "Merges quests and collects rewards. Never spends coins." : "Opens drops within a coin budget you set.")
                                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14).frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 14).fill(e.mode == m ? Theme.accent.opacity(0.14) : Theme.panel))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(e.mode == m ? Theme.accent : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            Label("\(e.shortcuts[.stop]?.label ?? "The stop shortcut") stops the bot from any app. \(e.shortcuts[.pause]?.label ?? "The pause shortcut") pauses and resumes.", systemImage: "keyboard")
                .font(.callout).foregroundStyle(Theme.ink)
            Label("The Guide page explains every screen and setting.", systemImage: "book").font(.callout).foregroundStyle(Theme.ink)
        }
    }
}

// MARK: - Developer mode (password protected)

/// The developer password: only a salted SHA-256 hash is kept (in the app's preferences), never the password itself.
enum DevPassword {
    static var isSet: Bool { !(Store.str("devPassHash", "")).isEmpty }
    private static func hash(_ pw: String, _ salt: String) -> String {
        SHA256.hash(data: Data((salt + "|" + pw).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func set(_ pw: String) {
        let salt = UUID().uuidString
        Store.set(salt, "devPassSalt"); Store.set(hash(pw, salt), "devPassHash")
    }
    static func check(_ pw: String) -> Bool {
        let salt = Store.str("devPassSalt", ""), h = Store.str("devPassHash", "")
        return !h.isEmpty && hash(pw, salt) == h
    }
}


/// Settings → Advanced → Developer mode. Tools for testing what the bot will do on event screens and popups,
/// without touching the game: a screen tester (reads a screenshot and shows every decision) and previews.
struct DevModeView: View {
    @ObservedObject var e: Engine
    var close: () -> Void
    @State var unlocked = false
    @State private var pw = ""
    @State private var pw2 = ""
    @State private var wrong = false
    @State private var result: [(String, String)] = []
    @State private var testing = false
    @State private var picked: String?
    @State private var showPrize = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Developer mode", systemImage: "hammer.fill").font(.title2.weight(.bold))
                Spacer()
                if unlocked { Button("Lock") { unlocked = false; pw = "" }.buttonStyle(.borderless) }
                Button("Done") { close() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            if unlocked { tools } else { lock }
        }
        .frame(width: 680, height: 600)
        .background(Theme.base)
        .environment(\.colorScheme, .dark)
    }

    // Password
    private var lock: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "lock.fill").font(.system(size: 38)).foregroundStyle(Theme.muted)
            if DevPassword.isSet {
                Text("Enter the developer password").font(.headline)
                SecureField("Password", text: $pw).textFieldStyle(.roundedBorder).frame(width: 260)
                    .onSubmit(tryUnlock)
                if wrong { Text("That's not it.").font(.caption).foregroundStyle(.red) }
                Button("Unlock", action: tryUnlock).buttonStyle(PillButtonStyle()).disabled(pw.isEmpty)
            } else {
                Text("Choose a developer password").font(.headline)
                Text("Only a scrambled (hashed) copy is saved on this Mac.").font(.caption).subtle()
                SecureField("Password (6+ characters)", text: $pw).textFieldStyle(.roundedBorder).frame(width: 260)
                SecureField("Type it again", text: $pw2).textFieldStyle(.roundedBorder).frame(width: 260)
                if wrong { Text("They don't match, or it's shorter than 6 characters.").font(.caption).foregroundStyle(.red) }
                Button("Set password") {
                    guard pw.count >= 6, pw == pw2 else { wrong = true; return }
                    DevPassword.set(pw); pw = ""; pw2 = ""; wrong = false; unlocked = true
                }
                .buttonStyle(PillButtonStyle()).disabled(pw.isEmpty || pw2.isEmpty)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func tryUnlock() {
        if DevPassword.check(pw) { unlocked = true; wrong = false; pw = "" } else { wrong = true }
    }

    // Tools
    private var tools: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card(title: "Screen tester", icon: "viewfinder", tint: .teal) {
                    Text("Reads a game screenshot the way the bot would and shows every decision. Nothing is tapped.").font(.caption).subtle()
                    HStack {
                        Menu(picked ?? "Saved samples") {
                            ForEach(samples, id: \.self) { f in Button(f) { test(SelfCheck.folder.appendingPathComponent(f)) } }
                        }
                        .frame(width: 280)
                        Button("Choose a screenshot…") {
                            let p = NSOpenPanel(); p.allowedContentTypes = [.png, .jpeg]; p.allowsMultipleSelection = false
                            if p.runModal() == .OK, let u = p.url { test(u) }
                        }
                        if testing { ProgressView().controlSize(.small) }
                    }
                    if !result.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(result.indices, id: \.self) { i in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(result[i].0).font(.caption.weight(.bold)).foregroundStyle(Theme.muted).frame(width: 120, alignment: .leading)
                                    Text(result[i].1).font(.caption.monospaced()).foregroundStyle(Theme.ink).textSelection(.enabled)
                                }
                            }
                        }
                        .padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel))
                    }
                }
                Card(title: "Event previews", icon: "sparkles", tint: .purple) {
                    Text("Shows what you'd see during an event. Off-limits while the bot is running, so a real run is never affected.").font(.caption).subtle()
                    HStack {
                        Button(XPTracker.shared.doubleActive ? "End Double XP preview" : "Preview Double XP (2 min)") {
                            if XPTracker.shared.doubleActive { XPTracker.shared.endDoubleXPPreview() }
                            else { XPTracker.shared.sawDoubleXP(left: 120) }
                        }
                        Button(showPrize ? "Hide event prize" : "Preview an event prize") { showPrize.toggle() }
                        Button("Send a test alert") { e.notify(.rare, "✨ Epic pulled (test)", "Sample alert from developer mode.") }
                    }
                    .disabled(e.running)
                    if showPrize {
                        EventRewardCard(reward: EventReward(id: "dev-preview", date: Date(), event: "Christmas", found: "Ornament",
                                                            prize: "100 coins", amount: 100, kind: "coins", file: nil))
                            .frame(width: 220)
                    }
                }
            }
            .padding(20)
        }
    }

    private var samples: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: SelfCheck.folder.path)) ?? [])
            .filter { $0.hasSuffix(".png") }
            .sorted { a, b in (a.hasPrefix("sample") ? 0 : 1, a) < (b.hasPrefix("sample") ? 0 : 1, b) }
    }

    private func test(_ url: URL) {
        picked = url.lastPathComponent; testing = true; result = []
        let cats = e.cats, ol = e.openLabel, cl = e.collectLabel
        Task.detached(priority: .userInitiated) {
            let final = DevModeView.readScreen(url, cats: cats, openLabel: ol, collectLabel: cl)
            await MainActor.run { result = final; testing = false }
        }
    }

    /// Everything the bot would read and decide on a screenshot (no taps). Also used by `--dev-test`.
    nonisolated static func readScreen(_ url: URL, cats: Categories, openLabel ol: String, collectLabel cl: String) -> [(String, String)] {
        var out: [(String, String)] = []
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return [("Error", "Couldn't open that image.")]
        }
        let hits = (try? recognizeText(in: img)) ?? []
        out.append(("Text read", "\(hits.count) lines"))
        for line in SelfCheck.signature(img, cats: cats, openLabel: ol, collectLabel: cl).split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            out.append((String(parts.first ?? ""), String(parts.count > 1 ? parts[1] : "").trimmingCharacters(in: .whitespaces)))
        }
        if let d = PopupKnowledge.read(hits, image: img) {
            out.append(("Popup", "\(d.kind.rawValue): “\(d.message)” → \(d.button.map { "would press “\($0.text)”" } ?? "leaves it to you")"))
        }
        if TradeView.isInbox(hits) {
            let t = TradeView(hits: hits, image: img, cats: cats)
            out.append(("Trade", "\(t.from ?? "?"): theirs \(t.theirs.joined(separator: "+")) · mine \(t.mine.joined(separator: "+")) → \(t.unfairReason(cats: cats).map { "unfair: \($0)" } ?? "fair")"))
        }
        // Same checks as the Double XP watcher.
        if hits.contains(where: { $0.low.contains("double xp event") || $0.low.contains("double amount the xp") || $0.low.contains("base level xp") }),
           let ok = hits.first(where: { $0.low.hasPrefix("got it") }) {
            out.append(("Double XP", "info popup → would press “\(ok.text)” and start counting Double XP"))
        } else if let left = XPTracker.doubleXPBanner(hits) {
            out.append(("Double XP", "banner → on\(left.map { " for \(Int($0) / 3600) h \(Int($0) % 3600 / 60) min" } ?? "")"))
        }
        let q = QuestView(hits: hits, cats: cats, image: img)
        out.append(("Quest screen", "\(q.kind)"))
        if let ev = EventScreen.read(hits) { out.append(("Event screen", "\(ev.event) · \(ev.page)")) }
        return out
    }
}
