// Soundmap Stat Tools — watches the Soundmap window (native app or iPhone Mirroring),
// reads the screen with on-device OCR, and runs: open drop → collect (or sell) → repeat.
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

// MARK: - Entry (CLI test mode: SoundMapTools --scan-image file.png [--topbar])

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--quick-title"), i + 1 < args.count {
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        let t0 = Date()
        let hits = (try? recognizeText(in: img, fast: true)) ?? []
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        for (name, hs) in [("quick", hits), ("full", (try? recognizeText(in: img)) ?? [])] {
            if let p = Engine.unlimitedRerollPopup(hs) {
                print("  Trader+ popup (\(name) read): “\(p.text.text)” → button \(p.button.map { String(format: "“%@” at y=%.3f", $0.text, $0.box.midY) } ?? "not found")")
            }
        }
        print("\(ms) ms  quick title: “\(Engine.quickQuestTitle(hits))”  re-roll button: \(hits.contains { squash($0.text).hasSuffix("reroll") && $0.box.midY < 0.2 })  \((path as NSString).lastPathComponent)")
    }
    exit(0)
}
if let i = args.firstIndex(of: "--card-art"), i + 1 < args.count {
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        print(String(format: "art detail %5.1f  %@", cardArtDetail(img), (path as NSString).lastPathComponent))
    }
    exit(0)
}
if let i = args.firstIndex(of: "--guard"), i + 1 < args.count {
    // For checking the spend guard: every text on the given screenshots that it would refuse to tap, and why.
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        let hits = (try? recognizeText(in: img)) ?? []
        for h in hits where h.box.midY > 0.065 && h.box.midY < 0.9 {
            if let why = SpendGuard.blockReason(tap: h, hits: hits, image: img, allowCoins: false) {
                print("\((path as NSString).lastPathComponent)\t\(h.text)\t\(why)")
            }
        }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--event"), i + 1 < args.count {
    // For checking event screens: how each screenshot is read, and what spend guard says about its button.
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        let hits = (try? recognizeText(in: img)) ?? []
        guard let ev = EventScreen.read(hits) else { print("\((path as NSString).lastPathComponent)\tnot an event screen"); continue }
        let guardSays = ev.button.flatMap { SpendGuard.blockReason(tap: $0, hits: hits, image: img, allowCoins: false) } ?? "ok"
        print("\((path as NSString).lastPathComponent)\t\(ev.event)\t\(ev.page)\tbutton: \(ev.button?.text ?? "-")\tguard: \(guardSays)")
    }
    exit(0)
}
if let i = args.firstIndex(of: "--xp-read"), i + 1 < args.count {
    // For checking the Level & Rank screenshot reader.
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        if let s = XPTracker.read(img) {
            print("\((path as NSString).lastPathComponent)\tlevel \(s.level)\tto go \(s.xpToLevel)\tbar \(String(format: "%.3f", s.progress))\tlevel size \(s.levelSize.map(String.init) ?? "-")")
        } else { print("\((path as NSString).lastPathComponent)\tnot a Level & Rank screen") }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--bg-test") {
    // --bg-test pid window x y wx wy (tap|down|up): one background tap or scroll, using the bot's own code.
    let a = Array(args[(i + 1)...])
    let t = BackgroundInput.Target(pid: pid_t(a[0])!, window: UInt32(a[1])!, origin: CGPoint(x: Double(a[4])!, y: Double(a[5])!))
    let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
    print("available:", BackgroundInput.available)
    Task { @MainActor in
        switch a[6] {
        case "tap": await BackgroundInput.click(t, at: p, hold: 25)
        default: print("only tap is supported")
        }
        usleep(100_000); print("signed:", BackgroundInput.signedCount); exit(0)
    }
    dispatchMain()
}
if let i = args.firstIndex(of: "--dev-test") {
    // Developer mode's screen tester from the command line: what the bot reads on each screenshot.
    for f in args[(i + 1)...] where !f.hasPrefix("--") {
        print("== \(URL(fileURLWithPath: f).lastPathComponent)")
        for (k, v) in DevModeView.readScreen(URL(fileURLWithPath: f), cats: Categories.defaults, openLabel: "Open for", collectLabel: "Collect") { print("  \(k): \(v)") }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--signer"), i + 1 < args.count {
    print(Updater.signer(of: URL(fileURLWithPath: args[i + 1])) ?? "unsigned"); exit(0)
}
if let i = args.firstIndex(of: "--update-test"), i + 2 < args.count {
    // Downloads and checks a release zip the way one-click update does, without installing it.
    // --update-test <zip url> <version>
    let sem = DispatchSemaphore(value: 0)
    let zipURL = URL(string: args[i + 1])!, wanted = args[i + 2]
    Task.detached {
        switch await Updater.downloadAndVerify(zip: zipURL, version: wanted) {
        case .success(let app): print("OK: verified \(app.lastPathComponent) at \(app.path)")
        case .failure(let e): print("REFUSED: \(e.message)")
        }
        sem.signal()
    }
    sem.wait(); exit(0)
}
if args.contains("--now-playing") {
    // Prints what each source reads and the colours the background would use.
    for src in MusicSource.allCases {
        guard let r = NowPlayingWatcher.read(src, skipArtFor: "") else { print("\(src.rawValue): nothing playing"); continue }
        var img = r.art
        var u = r.artURL
        if img == nil && u == nil {
            var c = URLComponents(string: "https://itunes.apple.com/search")!
            c.queryItems = [.init(name: "term", value: "\(r.title) \(r.artist)"), .init(name: "media", value: "music"), .init(name: "entity", value: "song"), .init(name: "limit", value: "1")]
            if let d = try? Data(contentsOf: c.url!), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let s = (o["results"] as? [[String: Any]])?.first?["artworkUrl100"] as? String { u = URL(string: s.replacingOccurrences(of: "100x100bb", with: "600x600bb")) }
        }
        if img == nil, let u, let d = try? Data(contentsOf: u) { img = NSImage(data: d)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        let cols = img.map { ArtColors.extract($0).map { c -> String in
            let n = NSColor(c).usingColorSpace(.sRGB)!
            return String(format: "#%02X%02X%02X", Int(n.redComponent * 255), Int(n.greenComponent * 255), Int(n.blueComponent * 255)) } } ?? []
        print("\(src.rawValue): \(r.playing ? "playing" : "paused") \(r.title) — \(r.artist) · art \(img == nil ? "none" : "\(img!.width)px") · colours \(cols.joined(separator: " "))")
    }
    exit(0)
}
if args.contains("--selfcheck") {
    // Re-reads the saved screenshots and compares with the accepted results. --accept saves this run as the new baseline.
    let extra = args.drop { $0 != "--selfcheck" }.dropFirst().filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
    SelfCheck.collect(extra: extra)
    let cats = Categories.load()
    let results = SelfCheck.run(cats: cats, openLabel: Store.str("openLabel", "Open for"), collectLabel: Store.str("collectLabel", "Collect"))
    let changed = results.filter(\.changed), fresh = results.filter(\.isNew)
    for r in changed { print("CHANGED \(r.file)\n  before: \(r.before!.replacingOccurrences(of: "\n", with: " ‖ "))\n  now:    \(r.now.replacingOccurrences(of: "\n", with: " ‖ "))") }
    print("Self-check: \(results.count) screenshots · \(changed.count) changed · \(fresh.count) new")
    if args.contains("--accept") || (changed.isEmpty && !fresh.isEmpty) { SelfCheck.accept(results) }
    exit(changed.isEmpty ? 0 : 3)
}
if let i = args.firstIndex(of: "--double-xp"), i + 1 < args.count {
    // For checking Double XP detection on screenshots.
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        for fast in [false, true] {
            let hits = (try? recognizeText(in: img, fast: fast)) ?? []
            let popup = hits.contains { $0.low.contains("double xp event") || $0.low.contains("double amount the xp") || $0.low.contains("base level xp") }
                && hits.contains { $0.low.hasPrefix("got it") }
            let b = XPTracker.doubleXPBanner(hits)
            let banner = b.map { $0.map { "banner, \(Int($0)) s left" } ?? "banner, no time" } ?? "no banner"
            print("\((path as NSString).lastPathComponent)\t\(fast ? "fast" : "accurate")\t\(banner)\t\(popup ? "info popup → Got it" : "")")
        }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--xp-import"), i + 1 < args.count {
    // Starts XP tracking from a Level & Rank screenshot (same as uploading it in the app).
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let snap = XPTracker.read(img) else { print("couldn't read it"); exit(1) }
    MainActor.assumeIsolated { XPTracker.shared.use(snap) }
    print("level \(snap.level), \(snap.xpToLevel) to go, bar \(snap.progress)")
    exit(0)
}
if let i = args.firstIndex(of: "--render-xp"), i + 1 < args.count {
    // For checking the XP sphere and card look (uses the saved XP state; --double shows a Double XP event, and saves it).
    if args.contains("--double") { _ = MainActor.assumeIsolated { XPTracker.shared.sawDoubleXP(left: 31004) } }
    let img: CGImage? = MainActor.assumeIsolated {
        let v = HStack(alignment: .top, spacing: 40) {
            VStack(spacing: 40) { XPSphere().padding(20); XPSphereEmptyPreview() }
            XPCard(xp: XPTracker.shared)
        }.padding(40).background(AppBackground()).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: v); r.scale = 2; return r.cgImage
    }
    if let img, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    exit(0)
}
if let i = args.firstIndex(of: "--render-event"), i + 2 < args.count {
    // For checking the event prize card's look: crops the prize from a screenshot, renders a card, then removes the crop.
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil),
          let shot = CGImageSourceCreateImageAtIndex(src, 0, nil), let pic = EventRewards.savePicture(shot) else { exit(1) }
    let a = EventReward(id: "a", date: Date(), event: "Christmas", found: "Ornament", prize: "100 coins", amount: 100, kind: "coins", file: pic.file, tint: pic.tint)
    var b = a; b.id = "b"; b.prize = "5 gems"; b.kind = "gems"; b.file = nil; b.tint = "#3AB0E0"
    let v = HStack(spacing: 30) { EventRewardCard(reward: a); EventRewardCard(reward: b) }.padding(50).background(AppBackground())
    let img: CGImage? = MainActor.assumeIsolated { let r = ImageRenderer(content: v); r.scale = 2; return r.cgImage }
    if let img, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[i + 2]) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    if let u = a.url { try? FileManager.default.removeItem(at: u) }
    exit(0)
}
if let i = args.firstIndex(of: "--render-week"), i + 1 < args.count {
    // Renders the "Your week" card from the saved stats to a PNG (read only; used for promo images).
    let img: CGImage? = MainActor.assumeIsolated {
        let v = WeekRecapCard(r: WeekRecap.make(Engine.shared)).frame(width: 900).padding(28)
            .background(Theme.base).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: v); r.scale = 2; return r.cgImage
    }
    if let img, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    exit(0)
}
if let i = args.firstIndex(of: "--render-showcase"), i + 1 < args.count {
    // For checking the showcase look: renders the saved showcase cards (read only).
    let items = Showcase.load()
    let img: CGImage? = MainActor.assumeIsolated {
        let v = HStack(alignment: .center, spacing: 34) {
            ForEach(items) { it in ShowcaseCard(item: it, color: Engine.shared.color(rarity: it.rarity), width: 210) }
        }.padding(60).background(AppBackground()).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: v); r.scale = 1.5; return r.cgImage
    }
    if let img, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    exit(0)
}
if let i = args.firstIndex(of: "--render-cards"), i + 2 < args.count {
    // For checking the showcase look: renders sample cards (one plain, one shiny) from a picture to a PNG.
    let a = ShowcaseItem(id: "a", file: args[i + 1], title: "Sample song", artist: "Sample artist", rarity: "Epic", genre: "", date: Date(), source: "Test", shiny: false, tint: "#A070FF")
    var b = a; b.id = "b"; b.rarity = "Lyrics"; b.shiny = true; b.tint = "#FFB040"
    let v = HStack(spacing: 40) { ShowcaseCard(item: a, color: .purple, width: 210); ShowcaseCard(item: b, color: .orange, width: 210) }
        .padding(50).background(AppBackground())
    let img: CGImage? = MainActor.assumeIsolated { let r = ImageRenderer(content: v); r.scale = 2; return r.cgImage }
    if let img, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[i + 2]) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    exit(0)
}
if let i = args.firstIndex(of: "--shiny-refs-eval"), i + 1 < args.count {
    // For checking the picture memory: fingerprints every chip in the given screenshots, labels the certain ones
    // by the ring check, then asks the picture memory about each chip with that chip left out.
    var all: [(String, String, Int, [Float])] = []
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        for h in (try? recognizeText(in: img)) ?? [] where h.text.count <= 14 {
            guard match(h.text, in: Categories.defaults.rarities) != nil, let fp = ShinyRefs.fingerprint(h, in: img) else { continue }
            all.append(((path as NSString).lastPathComponent, h.text, chipRingVotes(h, in: img), fp))
        }
    }
    var wrong = 0, sure = 0
    for (k, c) in all.enumerated() {
        let others = all.enumerated().filter { $0.offset != k && ($0.element.2 >= 5 || $0.element.2 == 0) }.map { ShinyRefs.Ref(v: $0.element.3, shiny: $0.element.2 >= 5) }
        let n = ShinyRefs.nearest(c.3, in: others)
        let says = n.shiny < n.plain * 0.8 && n.shiny < 2.2
        if c.2 >= 5 || c.2 == 0 { sure += 1; if says != (c.2 >= 5) { wrong += 1 } }
        print(String(format: "%@\t%@\tvotes %d\tshiny %.2f plain %.2f\t%@", c.0, c.1, c.2, n.shiny, n.plain, says ? "LOOKS SHINY" : "plain"))
    }
    print("certain chips: \(sure), picture memory disagreed on \(wrong)")
    exit(0)
}
if let i = args.firstIndex(of: "--chips"), i + 1 < args.count {
    // For tuning shiny detection: every rarity chip in the given screenshots, with its scores and box.
    for path in args[(i + 1)...] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        for h in (try? recognizeText(in: img)) ?? [] where h.text.count <= 14 {
            guard let r = match(h.text, in: Categories.defaults.rarities) else { continue }
            print(String(format: "%@\t%@\t%.3f\t%.4f\t%.4f\t%.4f\t%.4f\t%@\t%d", path, r, chipGlowScore(h, in: img),
                         h.box.minX, h.box.minY, h.box.width, h.box.height, "\(shinyCheck(h, in: img))", chipRingVotes(h, in: img)))
        }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--chip-image"), i + 1 < args.count {
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    for h in try recognizeText(in: img) where h.text.count <= 14 {
        guard let r = match(h.text, in: Categories.defaults.rarities) else { continue }
        print(String(format: "  %-10@ glow %.2f  y=%.3f", r as NSString, chipGlowScore(h, in: img), h.box.midY))
    }
    exit(0)
}
// Explore mode (used to teach the bot new screens): --explore <dir> "snap a; tap 0.5 0.4; scroll down 2; wait 1; snap b"
// Only navigation — taps are given explicitly; nothing is decided automatically.
if let i = args.firstIndex(of: "--explore"), i + 2 < args.count {
    let dir = URL(fileURLWithPath: args[i + 1])
    let script = args[i + 2]
    let app = Store.str("targetApp", "Soundmap")
    _ = NSApplication.shared
    Task {
        var out = ""
        func window() async -> SCWindow? {
            let c = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let me = ProcessInfo.processInfo.processIdentifier
            return c?.windows.filter { w in
                guard let a = w.owningApplication, a.processID != me else { return false }
                return a.applicationName.lowercased() == app.lowercased() && w.frame.width > 150 && w.frame.height > 150
            }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        }
        for raw in script.split(separator: ";") {
            let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: " ").map(String.init)
            guard let cmd = parts.first else { continue }
            guard let win = await window() else { out += "no window\n"; break }
            let f = win.frame
            if let pid = win.owningApplication?.processID { NSRunningApplication(processIdentifier: pid)?.activate() }
            try? await Task.sleep(for: .milliseconds(150))
            switch cmd {
            case "snap":
                if let img = try? await Debug.capture(app: app) {
                    let base = Debug.snapshot(img, hits: (try? recognizeText(in: img)) ?? [], label: parts.count > 1 ? parts[1] : "snap", in: dir)
                    out += "snap \(base.lastPathComponent)\n"
                }
            case "tap":
                guard parts.count >= 3, let x = Double(parts[1]), let y = Double(parts[2]), y > 0.065, y < 0.92 else { out += "bad tap\n"; continue }
                click(at: CGPoint(x: f.minX + x * f.width, y: f.minY + (1 - y) * f.height)); out += "tap \(x) \(y)\n"
            case "scroll":
                let down = parts.count < 2 || parts[1] == "down"
                let n = parts.count > 2 ? Int(parts[2]) ?? 1 : 1
                let p = CGPoint(x: f.midX, y: f.minY + f.height * 0.55)
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
                for _ in 0..<n {
                    for _ in 0..<4 {
                        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(down ? -45 : 45), wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
                        try? await Task.sleep(for: .milliseconds(16))
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                out += "scroll \(down ? "down" : "up") \(n)\n"
            case "wait":
                try? await Task.sleep(for: .seconds(Double(parts.count > 1 ? parts[1] : "1") ?? 1))
            default: out += "unknown \(cmd)\n"
            }
            try? await Task.sleep(for: .milliseconds(350))
        }
        try? out.write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
        exit(0)
    }
    dispatchMain()
}
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    let dir = URL(fileURLWithPath: args[i + 1])
    let app = args.firstIndex(of: "--app").map { args[$0 + 1] } ?? Store.str("targetApp", "Soundmap")
    _ = NSApplication.shared          // connects to the window server; screen capture needs it
    Task {
        do {
            if let img = try await Debug.capture(app: app) {
                let base = Debug.snapshot(img, hits: (try? recognizeText(in: img)) ?? [], label: "snapshot", in: dir)
                try? "ok \(base.path)".write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
            } else {
                let all = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                let list = all.windows.compactMap { w in w.owningApplication.map { "\($0.applicationName) \(Int(w.frame.width))x\(Int(w.frame.height)) onscreen=\(w.isOnScreen)" } }
                    .filter { $0.lowercased().contains("iphone") || $0.lowercased().contains("soundmap") }
                try? ("no \(app) window\n" + list.joined(separator: "\n")).write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
            }
        } catch {
            try? "error \(error)".write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
        }
        exit(0)
    }
    dispatchMain()
}
if let i = args.firstIndex(of: "--popup-image"), i + 1 < args.count {
    for path in args[(i + 1)...] where !path.hasPrefix("--") {
        let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let hits = try recognizeText(in: img)
        if let d = PopupKnowledge.read(hits, image: img) {
            print("\(URL(fileURLWithPath: path).lastPathComponent): \(d.kind.rawValue) — “\(d.message)” → \(d.button.map { String(format: "press %@ at %.3f,%.3f", $0.text, $0.box.midX, $0.box.midY) } ?? (d.hasButtons && [.update, .signIn, .maintenance].contains(d.kind) ? "pause and notify" : "ignored"))")
        } else { print("\(URL(fileURLWithPath: path).lastPathComponent): no popup") }
    }
    exit(0)
}
if let i = args.firstIndex(of: "--trade-image"), i + 1 < args.count {
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let hits = try recognizeText(in: img)
    print("inbox:", TradeView.isInbox(hits), " market:", MarketView.isMarket(hits), " new offer:", NewOfferView.isNewOffer(hits),
          " tab Map:", tabButton("map", hits) != nil)
    if NewOfferView.isNewOffer(hits) {
        let o = NewOfferView(hits: hits, cats: Categories.defaults, image: img)
        print("  offer selection known:", o.selectionKnown, "selected:", o.selected)
        for r in o.rows { print(String(format: "  + row y=%.3f  ", r.tapY), r.title, "—", r.artist, "[\(r.rarity)]", r.shiny == .normal ? "" : r.shiny == .shiny ? "SHINY (never used)" : "UNSURE (left alone)") }
    }
    let t = TradeView(hits: hits, image: img, cats: Categories.defaults)
    if let f = t.from {
        print("  from \(f): theirs \(t.theirs) \(t.theirTitles) | mine \(t.mine) \(t.myTitles) | my tip \(t.myTip)")
        print("  buttons: accept \(t.accept != nil) decline \(t.decline != nil) confirm \(t.confirm != nil) handshake \(t.handshake.map { String(format: "%.3f,%.3f", $0.x, $0.y) } ?? "-")")
        print("  fair:", t.unfairReason(cats: Categories.defaults) ?? "YES")
    }
    exit(0)
}
if let i = args.firstIndex(of: "--quest-image"), i + 1 < args.count {
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let v = QuestView(hits: try recognizeText(in: img, fast: args.contains("--fast")), cats: Categories.defaults, image: img)
    if args.contains("--rawq") { for h in v.hits { print(String(format: "  raw y=%.3f x=%.3f ", h.box.midY, h.box.minX) + h.text) } }
    print("screen:", v.kind, isHomeScreen(v.hits) ? "| HOME SCREEN" : "", strayPage(v.hits).map { "| stray: \($0)" } ?? "",
          String(format: "| back arrow at %.3f,%.3f", backArrowPoint(v.hits).x, backArrowPoint(v.hits).y))
    if let q = v.questButton { print("  quest button at y", q.box.midY) }
    for q in v.quests { print("  quest:", q.artist, "→", q.requirement, "[\(q.kind)]", q.moreToTier.map { "(\($0) to next tier)" } ?? "", q.ready ? "✓ READY" : "", q.claimButton.map { String(format: "→ tap Claim at %.3f,%.3f", $0.box.midX, $0.box.midY) } ?? "") }
    if args.contains("--rows-as-list"), let h = v.hits.first(where: { QuestView.isRequirement($0) }) {
        print("  green ✓ next to “\(h.text)”:", hasGreenCheck(row: h, in: img))
    }
    if let t = v.title { print("  title:", t, "| needs", v.required.map(String.init) ?? "?", "| header rarity", v.headerRarity ?? "-") }
    if v.noSongs { print("  no songs to merge") }
    if v.openButton != nil { print("  Open (unlock) button visible") }
    if v.kind == .detail { print("  back:", v.back != nil ? "<" : (v.trade != nil ? "via Trade row" : "fallback")) }
    for r in v.rows { print(String(format: "  + row y=%.3f  ", r.tapY), r.title, "—", r.artist, "[\(r.rarity)]") }
    let op = outsidePopupPoint(v.hits, anchor: v.hits.first { $0.low.contains("are you sure") }, preferAbove: v.kind == .confirm)
    print(String(format: "  tap-outside point: %.3f,%.3f", op.x, op.y))
    if v.kind == .confirm { print("  confirm count:", v.confirmCount.map(String.init) ?? "?", "| Let's Go:", v.letsGo != nil) }
    exit(0)
}
if let i = args.firstIndex(of: "--scan-image"), i + 1 < args.count {
    let url = URL(fileURLWithPath: args[i + 1])
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("can't load image"); exit(1) }
    let hits = try recognizeText(in: img, fast: args.contains("--fast"))
    let s = Screen(hits: hits, image: img, cats: Categories.defaults, openLabel: "Open for", collectLabel: "Collect",
                   wholeImageIsTopBar: args.contains("--topbar"))
    if args.contains("--raw") { for h in hits { print("  raw:", h.text) } }
    print("coins:", s.balance.map(fmt) ?? "-", " diamonds:", s.diamonds.map(fmt) ?? "-", " hourglass:", s.cooldown.map(String.init) ?? "-")
    print("open:", s.openButton?.text ?? "-", "cost:", s.openCost.map(fmt) ?? "-", " collect:", s.collectButton?.text ?? "-",
          " sell:", s.sellValue.map(fmt) ?? "-")
    print("card:", s.title ?? "-", "/", s.artist ?? "-", "/", s.rarity ?? "-", "/", s.genre ?? "-")
    exit(0)
}
SoundMapToolsApp.main()
