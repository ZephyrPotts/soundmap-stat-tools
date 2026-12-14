// Soundmap Stat Tools — ContentView.swift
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

// MARK: - UI

enum Page: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard", trades = "Trades", stats = "Stats", activity = "Activity", rewards = "Rewards", collection = "Collection", guide = "Guide", settings = "Settings"
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .dashboard: return .green
        case .trades: return .teal
        case .activity: return .blue
        case .collection: return .purple
        case .guide: return .teal
        case .rewards: return .pink
        case .stats: return .orange
        case .settings: return .gray
        }
    }
    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.67percent"
        case .trades: return "arrow.left.arrow.right"
        case .activity: return "list.bullet.rectangle.portrait"
        case .collection: return "square.grid.2x2"
        case .guide: return "book.fill"
        case .rewards: return "photo.on.rectangle.angled"
        case .stats: return "sparkles.rectangle.stack"
        case .settings: return "gearshape"
        }
    }
}

enum LogFilter: String, CaseIterable { case all = "All", quests = "Quests", trades = "Trades", drops = "Drops", problems = "Problems" }

struct ContentView: View {
    @ObservedObject var e = Engine.shared
    @AppStorage("lastPage") var lastPage = Page.dashboard.rawValue
    var page: Page? { Page(rawValue: lastPage) ?? .dashboard }
    var pageBinding: Binding<Page?> { Binding(get: { Page(rawValue: lastPage) ?? .dashboard }, set: { lastPage = ($0 ?? .dashboard).rawValue }) }
    @State var showAccount = false
    @State var logFilter: LogFilter = .all
    @State var settingsQuery = ""
    @State var headerWidth: CGFloat = 0
    @AppStorage("snowTheme") var snowTheme = true
    @State var settingsCategory: SettingsCategory = .quests
    @State var showSetup = false
    @State var showDev = false
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: pageBinding) { p in
                Label {
                    Text(LocalizedStringKey(p.rawValue))
                } icon: {
                    IconTile(icon: p.icon, color: p.color, size: 22)
                }
                .tag(p)
            }
            .safeAreaInset(edge: .bottom) { sidebarFooter }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            Group {
                switch page ?? .dashboard {
                case .dashboard: dashboard
                case .trades: TradeHistoryPage()
                case .activity: activity
                case .collection: collection
                case .guide: GuidePage()
                case .rewards: RewardsPage(e: e)
                case .stats: StatsPage(e: e)
                case .settings: settings.searchable(text: $settingsQuery, placement: .toolbar, prompt: "Search settings")
                }
            }
            // One background behind every page, edge to edge (pages narrower than the window used to show bands).
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppBackground(snow: page != .settings))
            .navigationTitle(LocalizedStringKey((page ?? .dashboard).rawValue))
            .toolbar {
                if e.running {
                    ToolbarItem(placement: .primaryAction) {
                        Button { e.togglePause() } label: {
                            Label(e.paused ? "Resume" : "Pause", systemImage: e.paused ? "playpause.fill" : "pause.fill")
                        }
                        .help(e.paused ? "Resume" : "Pause\(e.shortcuts[.pause].map { " (\($0.label))" } ?? "")")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { e.toggle() } label: {
                        Label(e.running ? "Stop" : "Start", systemImage: e.running ? "stop.fill" : "play.fill")
                    }
                    .help(e.running ? "Stop\(e.shortcuts[.stop].map { " (\($0.label))" } ?? "")" : "Start")
                }
            }
        }
        .frame(minWidth: 880, minHeight: 640)
        .uiPolish(e: e, page: lastPage)        // polish.swift (does nothing if that file is removed)
        // First launch on a fresh install: the setup guide (also from Settings → Advanced).
        .sheet(isPresented: $showSetup) { SetupGuide(e: e) { showSetup = false } }
        .sheet(isPresented: $showDev) { DevModeView(e: e) { showDev = false } }
        .onAppear { if !Store.bool("setupDone", false) && e.lifeQuests == 0 { showSetup = true } }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            e.refreshPermissions()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if !(e.screenOK && e.axOK) { e.refreshPermissions() }
            e.pruneRewards()
            e.scheduleTick()
            if Int(Date().timeIntervalSince1970) % 3600 < 2 { Task { await e.checkForUpdate() } }
        }
        .onAppear { e.publishWidget(force: true); e.checkNotifyPermission(); e.refreshHotkeys(); Task { await e.checkForUpdate() } }
    }

    // MARK: sidebar footer (account)

    var sidebarFooter: some View {
        Button { showAccount.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.fill").font(.system(size: 28)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Statistics").font(.callout.weight(.semibold))
                    Text("\(fmt(e.lifeQuests)) quests").font(.caption).subtle()
                }
                Spacer()
                Image(systemName: "chevron.up").font(.caption).subtle()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(contrast == .increased ? 0.12 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10).padding(.top, 10)
        .popover(isPresented: $showAccount, arrowEdge: .trailing) { account }
        .safeAreaInset(edge: .top) {
            if let u = e.updateAvailable {
                InstallUpdateButton(e: e, u: u, banner: true)
                    .padding(.horizontal, 10).padding(.top, 8)
            }
        }
        .safeAreaInset(edge: .bottom) {
            Text(appVersionText).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.bottom, 8).padding(.top, 4)
                .textSelection(.enabled)
                .help("Installed build — changes every time the app is updated")
        }
    }

    var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        // build is yyyyMMdd.HHmm → show it as a readable release time
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd.HHmm"
        if let d = f.date(from: b) {
            return "Version \(v) · \(d.formatted(.dateTime.month(.abbreviated).day().hour().minute()))"
        }
        return "Version \(v) (\(b))"
    }

    // MARK: dashboard

    /// Fits the window without scrolling: status and the live quest on top, totals and controls in the
    /// middle (that part alone scrolls if the window is very small), reward pictures pinned at the bottom.
    var dashboard: some View {
        VStack(alignment: .leading, spacing: 14) {
            header.zIndex(5)
            if SnowTheme.on(snowTheme) { LightString().padding(.top, -8).padding(.bottom, -2) }
            if !(e.screenOK && e.axOK) { permissionBanner }
            nowStrip
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 14) {
                            (e.mode == .quests ? AnyView(questTotals) : AnyView(dropTotals)).frame(minWidth: 300, maxWidth: .infinity)
                            (e.mode == .quests ? AnyView(controls) : AnyView(nextUp)).frame(minWidth: 380, maxWidth: .infinity)
                        }
                        VStack(spacing: 14) {
                            (e.mode == .quests ? AnyView(questTiles) : AnyView(dropTotals))
                            (e.mode == .quests ? AnyView(controls) : AnyView(nextUp))
                        }
                    }
                    if e.mode == .drops { dropControlsCard }
                    if !e.running, let r = e.runs.last { lastRunCard(r) }
                    ribbon
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity)
            rewardsStrip
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .frame(maxWidth: 1100, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
    }

    // MARK: now — what the bot is doing, how far the quest is, and when the next action happens

    var nowStrip: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(alignment: .center, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(L(nowTitle)).font(Theme.display(19)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.tail)
                        if e.mode == .quests, e.running, e.questStep >= 2, e.questNeeded > 0 {
                            Text("\(min(e.questAdded, e.questNeeded)) of \(e.questNeeded) songs")
                                .font(.callout.monospacedDigit()).foregroundStyle(Theme.muted).lineLimit(1).fixedSize().layoutPriority(1)
                        }
                    }
                    if e.mode == .quests { questSteps } else {
                        Text(e.running ? e.phaseText : "Press Start to open drops").font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Rectangle().fill(Theme.hairline).frame(width: 1, height: 58)
                countdowns(ctx.date).frame(width: 250, alignment: .leading)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .surface()
        }
    }

    /// Narrow windows: the quest totals as one row of figures instead of a tall card.
    var questTiles: some View {
        let tiles: [(String, Int, Int)] = [("Quests", e.lifeQuests, e.questsDone), ("Per hour", e.questsPerHour ?? -1, 0), ("Merged", e.lifeMerged, e.songsMerged),
                                          ("Trades", e.lifeTrades, e.tradesDone), ("Offers", e.lifeOffers, e.offersPosted),
                                          ("Sold", e.lifeSold, 0)] + (e.traderPlus ? [("Re-rolls", e.lifeRerolls, e.rerollsDone)] : [])
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(tiles, id: \.0) { t in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.1 < 0 ? "–" : fmt(t.1)).font(Theme.display(t.0 == "Quests" ? 30 : 22)).monospacedDigit().foregroundStyle(Theme.ink)
                            .lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
                        HStack(spacing: 4) {
                            Text(L(t.0)).foregroundStyle(Theme.muted)
                            if t.2 > 0 { Text("+\(t.2)").foregroundStyle(Theme.accent).monospacedDigit() }
                        }
                        .font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(rateText).font(.caption).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .surface()
    }

    var nowTitle: String {
        guard e.running else { return "Not running" }
        if e.mode == .quests, !e.questTitle.isEmpty, e.questStep > 0 { return e.questTitle }
        return e.mode == .quests ? e.questStatus : e.phaseText
    }

    /// Open → Add songs → Unlock → Merge, with the songs bar filling inside "Add songs".
    var questSteps: some View {
        let names = ["Open quest", "Add songs", "Unlock", "Merge"]
        let step = e.running ? e.questStep : 0
        let songs = e.questNeeded > 0 ? Double(min(e.questAdded, e.questNeeded)) / Double(e.questNeeded) : 0
        return HStack(spacing: 6) {
            ForEach(0..<names.count, id: \.self) { i in
                let n = i + 1
                let fill: Double = step > n ? 1 : (step == n ? (n == 2 ? max(songs, 0.08) : 0.5) : 0)
                VStack(alignment: .leading, spacing: 5) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule().fill(Theme.accent).frame(width: g.size.width * fill)
                                .animation(.easeOut(duration: 0.25), value: fill)
                        }
                    }
                    .frame(height: 6)
                    Text(L(names[i])).font(.caption.weight(step == n ? .bold : .regular))
                        .foregroundStyle(step >= n ? Theme.ink : Theme.muted).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step == 0 ? "No quest in progress" : "Quest step \(step) of 4: \(names[step - 1])")
    }

    /// The soonest scheduled action in big type, with the other timers under it.
    func countdowns(_ now: Date) -> some View {
        let timers = e.scheduledActions()
        let next = e.running ? timers.filter { $0.at > now }.min { $0.at < $1.at } : nil
        return VStack(alignment: .leading, spacing: 4) {
            Text(next.map { "Next: \($0.name.lowercased())" } ?? (e.running ? "Next action" : "Next action when running"))
                .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            Text(next.map { clock($0.at.timeIntervalSince(now)) } ?? (e.running ? "Now" : "--:--"))
                .font(Theme.display(28)).monospacedDigit().foregroundStyle(next == nil && e.running ? Theme.accent : Theme.ink)
                .lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText(countsDown: true))
            let others = timers.filter { $0.name != next?.name }
            let label = { (t: (name: String, at: Date)) in
                e.running ? "\(t.name) \(t.at <= now ? "due" : clock(t.at.timeIntervalSince(now)))" : idleTimerText(t.name) }
            // One line when it fits, otherwise one timer per line (never cut off at the card's edge).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { ForEach(others, id: \.name) { t in Text(label(t)).lineLimit(1).fixedSize() } }
                VStack(alignment: .leading, spacing: 2) { ForEach(others, id: \.name) { t in Text(label(t)).lineLimit(1).minimumScaleFactor(0.8) } }
            }
            .font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
        }
    }

    func idleTimerText(_ name: String) -> String {
        switch name {
        case "Inbox": return String(format: L("Inbox every %lld min"), e.inboxEvery)
        case "Offers": return String(format: L("Offers every %lld min"), e.listEvery)
        default: return name
        }
    }

    func clock(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded(.up)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Status on the left, mode and the one primary action on the right. No card around it.
    /// The header in one row when there's room; on a narrow window the controls move to a second row so
    /// the status text, XP circle and buttons keep their size.
    var header: some View {
        Group {
            // Room needed for one row grows with what's showing: Pause/Resume while running, the Double XP timer.
            let oneRow: CGFloat = 900 + (e.running ? 120 : 110) + (XPTracker.shared.doubleActive ? 170 : 0) + (e.mode == .drops ? 110 : 0)
            if headerWidth >= oneRow || headerWidth == 0 {
                HStack(alignment: .center, spacing: 14) { headerStatus; Spacer(minLength: 8); XPSphere(); headerControls }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 14) { headerStatus; Spacer(minLength: 8); XPSphere() }
                        .zIndex(1)      // the hover card opens over the controls row, not under it
                    HStack(spacing: 10) {
                        if headerWidth < 600 { headerControls } else { Spacer(minLength: 0); headerControls }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
    }

    private var headerStatus: some View {
        HStack(alignment: .center, spacing: 14) {
            StatusDot(on: e.running, paused: e.paused)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.paused ? "Paused" : e.running ? "Running" : "Stopped")
                    .font(Theme.display(26)).foregroundStyle(e.paused ? Theme.pause : Theme.ink).lineLimit(1).fixedSize()
                Text(e.running ? e.phaseText : String(format: L("%@ mode, ready to start"), L(e.mode.rawValue))
                     + (e.shortcuts[.stop].map { String(format: L(" · %@ stops"), $0.label) } ?? "")
                     + (e.shortcuts[.pause].map { String(format: L(", %@ pauses"), $0.label) } ?? ""))
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
                    .help(e.running ? e.phaseText : "")
            }
        }
        .layoutPriority(1)
    }

    @ViewBuilder private var headerControls: some View {
            if !e.running { PresetsMenu(e: e) }
            OptionPills(options: Mode.allCases, selection: $e.mode) { $0.rawValue }
                .padding(4).glassEffect(.regular, in: Capsule())
                .snowCap(20)
                .disabled(e.running).opacity(e.running ? 0.6 : 1)
            if e.mode == .drops {
                Button("Test scan") { e.testScan() }.buttonStyle(PillButtonStyle(fill: Color.white.opacity(0.12), ink: Theme.ink)).disabled(e.running)
                    .lineLimit(1).fixedSize()
            }
            if e.running {
                Button(e.paused ? "Resume" : "Pause") { e.togglePause() }
                    .buttonStyle(PillButtonStyle(fill: e.paused ? Theme.accent : Theme.pause, ink: .black))
                    .help(e.shortcuts[.pause].map { "Pause or resume (\($0.label))" } ?? "Pause or resume")
            }
            Button(e.running ? "Stop" : "Start") { e.toggle() }
                .buttonStyle(PillButtonStyle(fill: e.running ? Theme.stop : Theme.accent, ink: e.running ? .white : .black))
                .snowCap(20)
                .keyboardShortcut(.defaultAction)
    }

    var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Screen Recording and Accessibility need to be allowed for Soundmap Stat Tools.")
                Spacer()
                Button("Open Settings") { e.requestPermissions() }
                Button("Relaunch") { e.relaunch() }
            }
            if e.runningFromDownloads {
                Text("This copy is running from Downloads, so macOS won't keep its permissions. Quit it, move Soundmap Stat Tools to your Applications folder, and open it from there.")
                    .font(.callout).foregroundStyle(.orange)
            } else {
                HStack(spacing: 12) {
                    Text("Already switched on in Settings? macOS may be remembering an older copy of the app.")
                        .font(.callout).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Reset and ask again") { e.resetPermissions() }
                }
            }
        }
        .padding(14)
        .surface()
    }

    // MARK: quick controls

    var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Controls").font(Theme.heading).foregroundStyle(Theme.ink)
            controlRow("Check inbox") {
                OptionPills(options: [0, 1, 3, 5, 10, 15, 30],
                            selection: Binding(get: { e.inboxOn ? e.inboxEvery : 0 },
                                               set: { v in if v == 0 { e.inboxOn = false } else { e.inboxOn = true; e.inboxEvery = v } })) { $0 == 0 ? "Off" : "\($0) min" }
            }
            controlRow("Post offers") {
                OptionPills(options: [0, 2, 4, 10, 20, 30],
                            selection: Binding(get: { e.listOn ? e.listEvery : 0 },
                                               set: { v in if v == 0 { e.listOn = false } else { e.listOn = true; e.listEvery = v } })) { $0 == 0 ? "Off" : "\($0) min" }
            }
            controlRow("Offers per visit") {
                OptionPills(options: Array(Set([1, 2, 3, 5, 10, 15, 20, e.offersPerVisit])).sorted(), selection: $e.offersPerVisit) { "\($0)" }
            }
            controlRow("Re-check quests") {
                OptionPills(options: Array(Set([0, 1, 3, 5, 10, 30, e.questRetryMin])).sorted(), selection: $e.questRetryMin) { $0 == 0 ? "Constant" : "\($0) min" }
            }
            controlRow("Patience") {
                OptionPills(options: Speed.allCases, selection: $e.speed) { $0.rawValue }
                Text(e.speed == .rapid ? "Barely waits — best on a fast phone and connection" : e.speed == .fast ? "Quick, for a fast connection" : e.speed == .balanced ? "Waits for each screen to load" : "Extra time for a slow connection")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
            }
            controlRow("Clicks") {
                OptionPills(options: ClickSpeed.allCases, selection: $e.clickSpeed) { $0.rawValue }
                Text(e.clickSpeed == .instant ? "Jumps and taps at once" : e.clickSpeed == .quick ? "Jumps and taps in ~35 ms" : "Original speed (~130 ms a tap)")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
            }
            controlRow("Autoclick songs") {
                OptionPills(options: [false, true], selection: $e.autoAddSongs) { $0 ? "On" : "Off" }
                Text(e.autoAddSongs ? "Adds several checked songs to a quest in one burst" : "One song per look at the list")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
            }
            controlRow("Trader+") {
                OptionPills(options: [false, true], selection: $e.traderPlus) { $0 ? "On" : "Off" }
                if e.traderPlus {
                    Text("Re-roll until Trade with").foregroundStyle(Theme.muted).padding(.leading, 8)
                    OptionPills(options: Array(Set([3, 4, 5, 8, 10, e.tradeMaxPeople])).sorted(), selection: $e.tradeMaxPeople) { "\($0)" }
                }
            }
            if e.traderPlus {
                controlRow("Finish first") {
                    OptionPills(options: [false, true], selection: $e.traderFinishFirst) { $0 ? "On" : "Off" }
                    Text(e.traderFinishFirst ? "Merges quests you have the songs for, re-rolls the rest" : "Re-rolls every quest straight away")
                        .font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
                }
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(spacing: 18) {
                Label(e.readyQuestsSeen == 0 ? "No quests ready" : "\(e.readyQuestsSeen) ready to claim", systemImage: "checkmark.circle")
                if e.rememberedQuests > 0 { Label("\(e.rememberedQuests) quests remembered", systemImage: "brain") }
                Label(e.shinySongs.isEmpty ? "No shinies seen" : "\(e.shinySongs.count) shinies protected", systemImage: "sparkles")
                if !e.tapFixes.isEmpty { Label("\(e.tapFixes.count) tap fix\(e.tapFixes.count == 1 ? "" : "es") learned", systemImage: "brain.head.profile") }
                if e.popupsHandled > 0 { Label("\(e.popupsHandled) error popup\(e.popupsHandled == 1 ? "" : "s") handled", systemImage: "exclamationmark.bubble") }
                if let ev = e.eventBanner { Label(ev, systemImage: "calendar") }
            }
            .font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
            if e.running, let w = e.waitUntil {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Label("\(e.waitReason) \(max(0, Int(w.timeIntervalSince(ctx.date).rounded(.up)))) s left", systemImage: "wifi.exclamationmark")
                        .font(.callout).foregroundStyle(Theme.pause).lineLimit(1)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
    }

    /// Drops-only quick controls: when the run ends, price limit, coin reserve and time limit.
    @ViewBuilder var dropControls: some View {
        controlRow("Stop") {
            OptionPills(options: DropStop.allCases, selection: $e.dropStop) { $0.short }
        }
        if e.dropStop != .never {
            controlRow(e.dropStop == .cooldown ? "Pulls left" : "Pulls") {
                OptionPills(options: Array(Set([10, 25, 50, 100, 250] + (e.maxDrops > 0 ? [e.maxDrops] : []))).sorted(), selection: $e.maxDrops) { "\($0)" }
                Stepper("Pulls", value: $e.maxDrops, in: 1...10_000).labelsHidden()
                Text(dropStopNote).font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
            }
        }
        controlRow("Price limit") {
            OptionPills(options: Array(Set([100, 250, 500, 1_000, 2_500, e.maxCost])).sorted(), selection: $e.maxCost) { fmt($0) }
            Text("coins a drop").font(.callout).foregroundStyle(Theme.muted).padding(.leading, 6)
        }
        controlRow("Keep coins") {
            OptionPills(options: Array(Set([0, 1_000, 5_000, 10_000, 25_000, e.keepCoins])).sorted(), selection: $e.keepCoins) { $0 == 0 ? "Off" : fmt($0) }
            Text(e.keepCoins == 0 ? "Can spend down to 0" : "Stops before going below this").font(.callout).foregroundStyle(Theme.muted).lineLimit(1).padding(.leading, 6)
        }
        controlRow("Time limit") {
            OptionPills(options: Array(Set([0, 15, 30, 60, 120, e.dropMinutes])).sorted(), selection: $e.dropMinutes) { $0 == 0 ? "Off" : $0 >= 60 && $0 % 60 == 0 ? "\($0 / 60) h" : "\($0) min" }
        }
    }

    var dropControlsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Controls").font(Theme.heading).foregroundStyle(Theme.ink)
            dropControls
            controlRow("Patience") {
                OptionPills(options: Speed.allCases, selection: $e.speed) { $0.rawValue }
            }
            controlRow("Clicks") {
                OptionPills(options: ClickSpeed.allCases, selection: $e.clickSpeed) { $0.rawValue }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
    }

    var dropStopNote: String {
        if e.dropStop == .pulls { return e.running ? "\(e.dropsThisRun) of \(e.maxDrops) pulled" : "Stops after \(e.maxDrops) pulls" }
        if let c = e.gameCooldown, c > 0 { return "Filled in from the hourglass: \(c) left" }
        return e.gameCooldown == nil ? "Filled in from the hourglass once Drops starts" : "No cooldown running right now"
    }

    func controlRow<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(LocalizedStringKey(label)).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8).frame(width: 150, alignment: .leading)
                content()
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(LocalizedStringKey(label)).foregroundStyle(Theme.muted).lineLimit(1)
                FlowLayout(spacing: 8) { content() }
            }
        }
    }

    // MARK: activity ribbon — the one bold element: every action as a tick on a 15-minute timeline

    /// What the last run did, shown while stopped.
    func lastRunCard(_ r: RunSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Last run").font(Theme.heading).foregroundStyle(Theme.ink)
                Text("\(r.mode) · \(r.start.formatted(date: .abbreviated, time: .shortened)) · \(r.durationText)")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
                if r.perHour > 0 { Text("\(fmt(r.perHour)) quests/hour").font(.callout.monospacedDigit()).foregroundStyle(Theme.muted) }
            }
            if r.parts.isEmpty {
                Text("Nothing was done in that run.").font(.callout).foregroundStyle(Theme.muted)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 22) { ForEach(r.parts, id: \.0) { runStat($0.1, $0.0) } }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)], alignment: .leading, spacing: 10) {
                        ForEach(r.parts, id: \.0) { runStat($0.1, $0.0) }
                    }
                }
            }
            HStack(spacing: 10) {
                Text(r.why).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
                if let h = r.health, let t = r.healthText {
                    HStack(spacing: 5) {
                        Circle().fill(h >= 85 ? Theme.accent : h >= 60 ? Theme.pause : Theme.stop).frame(width: 7, height: 7)
                        Text(t).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    .help("100 is a clean run. Misreads, unknown screens, refused taps and recoveries lower it, per hour of running.")
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
    }

    func runStat(_ n: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(fmt(n)).font(Theme.display(22)).foregroundStyle(Theme.ink).monospacedDigit()
            Text(LocalizedStringKey(label)).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
        }
    }

    var ribbon: some View {
        TimelineView(.periodic(from: .now, by: 3)) { ctx in
            let span: TimeInterval = 15 * 60
            let start = ctx.date.addingTimeInterval(-span)
            let recent = e.events.filter { $0.date >= start }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Last 15 minutes").font(Theme.heading).foregroundStyle(Theme.ink)
                    Spacer()
                    Text(recent.isEmpty ? "Nothing yet" : "\(recent.count) actions")
                        .font(.callout.monospacedDigit()).foregroundStyle(Theme.muted)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                        ForEach(recent) { ev in
                            let x = CGFloat(ev.date.timeIntervalSince(start) / span) * g.size.width
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(ev.kind.color)
                                .frame(width: 3, height: ev.kind == .skip || ev.kind == .other ? 12 : (ev.kind == .problem ? 30 : 22))
                                .position(x: min(max(x, 2), g.size.width - 2), y: g.size.height / 2)
                                .help(ev.text)
                        }
                    }
                }
                .frame(height: 34)
                HStack(spacing: 16) {
                    ForEach([EventKind.claim, .merge, .trade, .offer, .sell, .reroll, .skip, .problem], id: \.self) { k in
                        HStack(spacing: 5) {
                            Circle().fill(k.color).frame(width: 7, height: 7)
                            Text(k.rawValue).font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    Spacer()
                    Text("now").font(.caption).foregroundStyle(Theme.muted)
                }
            }
            .padding(18)
            .surface()
        }
    }

    // MARK: totals (left column)

    var questTotals: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Quests completed").font(Theme.heading).foregroundStyle(Theme.ink)
            Text(fmt(e.lifeQuests))
                .font(Theme.display(42)).monospacedDigit().foregroundStyle(Theme.ink)
                .lineLimit(1).minimumScaleFactor(0.5)
                .contentTransition(.numericText()).animation(.spring, value: e.lifeQuests)
                .padding(.top, 6)
            Text(rateText).font(.callout).foregroundStyle(Theme.muted).padding(.bottom, 8)
            row("Quests per hour", e.questsPerHour.map(fmt) ?? "–", e.questsPerHour == nil && e.running ? "after the first quest" : nil)
            row("Songs merged", fmt(e.lifeMerged), e.songsMerged > 0 ? "+\(e.songsMerged)" : nil)
            row("Trades", fmt(e.lifeTrades), e.tradesDone > 0 ? "+\(e.tradesDone)" : nil)
            row("Offers posted", fmt(e.lifeOffers), e.offersPosted > 0 ? "+\(e.offersPosted)" : nil)
            row("Rewards sold", fmt(e.lifeSold), nil)
            if e.traderPlus { row("Re-rolls", fmt(e.lifeRerolls), e.rerollsDone > 0 ? "+\(e.rerollsDone)" : nil) }
            row("Quests skipped this run", "\(e.questsSkipped)", nil, last: true)
        }
        .padding(18)
        .surface()
    }

    var rateText: String {
        guard e.running, let started = e.runStartedAt, e.questsDone > 0 else {
            return e.questsDone > 0 ? String(format: L("%lld this run"), e.questsDone) : L("None yet this run")
        }
        let hours = max(Date().timeIntervalSince(started) / 3600, 1.0 / 60)
        return "\(e.questsDone) this run, about \(Int((Double(e.questsDone) / hours).rounded())) an hour"
    }

    var dropTotals: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Coins").font(Theme.heading).foregroundStyle(Theme.ink)
            Text(e.balance.map(fmt) ?? "Read after the first scan")
                .font(e.balance == nil ? .title3 : Theme.display(48)).monospacedDigit()
                .foregroundStyle(e.balance == nil ? Theme.muted : Theme.ink).padding(.top, 6)
            Text(e.diamonds.map { "\(fmt($0)) diamonds" } ?? " ").font(.callout).foregroundStyle(Theme.muted).padding(.bottom, 14)
            row("Spent this run", fmt(e.spent), e.budget > 0 ? "of \(fmt(e.budget))" : nil)
            row("Pulls this run", "\(e.drops)", e.avgCycle.map { String(format: "%.1f s each", $0) })
            row("Sold this run", "+\(fmt(e.soldCoins))", "\(e.soldCount) cards")
            row("Cooldown", cooldownValue, nil, last: true)
        }
        .padding(18)
        .surface()
    }

    var cooldownValue: String {
        switch e.cooldownSource {
        case .game: return e.gameCooldown.map { $0 > 0 ? "\($0) left" : "None" } ?? "Unknown"
        case .counters: return e.onCooldown ? "On cooldown" : "None"
        }
    }

    func row(_ label: String, _ value: String, _ extra: String?, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(LocalizedStringKey(label)).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 8)
                if let extra { Text(extra).font(.callout.monospacedDigit()).foregroundStyle(Theme.accent).lineLimit(1).fixedSize() }
                Text(value).font(Theme.figure).monospacedDigit().foregroundStyle(Theme.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .frame(minWidth: 56, alignment: .trailing).layoutPriority(1)
            }
            .padding(.vertical, 7)
            if !last { Rectangle().fill(Theme.hairline).frame(height: 1) }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: next up (right column)

    var nextUp: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: 0) {
                Text("Next up").font(Theme.heading).foregroundStyle(Theme.ink).padding(.bottom, 10)
                nextRow("Now", e.running ? (e.questTitle.isEmpty ? e.phaseText : e.questTitle) : "Idle",
                        progress: e.questNeeded > 0 ? Double(min(e.questAdded, e.questNeeded)) / Double(e.questNeeded) : nil)
                if e.mode == .quests {
                    nextRow("Ready to claim", e.readyQuestsSeen == 0 ? "None seen" : "\(e.readyQuestsSeen) quests")
                    nextRow("Inbox check", timer(e.inboxOn, e.nextInbox, ctx.date))
                    nextRow("Market offers", timer(e.listOn, e.nextList, ctx.date))
                    if e.traderPlus { nextRow("Trader+", e.rerollBlocked ? "Paused — the free re-rolls popup kept appearing" : "Re-rolls to Trade with \(e.tradeMaxPeople) or fewer\(e.tradeQuestsOpen > 0 ? " · \(e.tradeQuestsOpen) trade quests open" : "")") }
                } else {
                    nextRow("Price limit", "\(fmt(e.maxCost)) coins per drop")
                    nextRow("Selling", e.autoSell ? "Cards worth \(fmt(e.sellAt)) or more" : "Off")
                }
                nextRow("Shinies protected", e.shinySongs.isEmpty ? "None seen yet" : "\(e.shinySongs.count) remembered, \(e.shiniesProtected) kept out of trades")
                nextRow("Event", e.eventBanner ?? "None seen", last: true)
            }
            .padding(18)
            .surface()
        }
    }

    func timer(_ on: Bool, _ at: Date, _ now: Date) -> String {
        if !on { return "Off" }
        if !e.running { return "When running" }
        if at <= now { return "Due now" }
        let s = Int(at.timeIntervalSince(now))
        return String(format: "In %d:%02d", s / 60, s % 60)
    }

    func nextRow(_ label: String, _ value: String, progress: Double? = nil, last: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(LocalizedStringKey(label)).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.85)
                    .frame(width: 140, alignment: .leading)
                Text(value).foregroundStyle(Theme.ink).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 9)
            if let progress { ProgressView(value: progress).tint(Theme.accent).padding(.bottom, 8) }
            if !last { Rectangle().fill(Theme.hairline).frame(height: 1) }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: rewards strip

    var rewardsStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Quest rewards").font(Theme.heading).foregroundStyle(Theme.ink)
                Spacer()
                if !e.rewardShots.isEmpty {
                    Button("See all \(e.rewardShots.count)") { lastPage = Page.rewards.rawValue }.buttonStyle(.link)
                }
            }
            if e.rewardShots.isEmpty {
                Text("Pictures of the songs you get from quests appear here. They're kept until the app quits.")
                    .font(.callout).foregroundStyle(Theme.muted)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(e.rewardShots.prefix(20)) { shot in
                            RewardThumb(shot: shot, color: e.color(rarity: shot.rarity), size: 96) { e.deleteReward(shot) }
                        }
                    }
                }
            }
        }
        .padding(18)
        .surface()
    }

    var counterText: String {
        func part(_ n: String, _ since: Int, _ len: Int) -> String {
            since < 0 ? "\(n): none yet" : since >= len ? "\(n): ready" : "\(n): \(len - since) left"
        }
        return part("Epic", e.sinceEpic, e.epicCooldown) + ", " + part("Lyrics", e.sinceLyric, e.lyricCooldown)
    }

    // MARK: activity

    func kind(_ line: String) -> (String, Color) {
        let l = line.lowercased()
        if line.contains("⚠︎") || l.contains("recovering") || l.contains("error") || l.contains("couldn't") { return ("exclamationmark.triangle.fill", .orange) }
        if line.contains("✓") { return ("checkmark.circle.fill", .green) }
        if line.contains("★") { return ("star.fill", .pink) }
        if line.contains("🤝") || l.contains("trade") || l.contains("offer") || l.contains("inbox") || l.contains("market") { return ("arrow.left.arrow.right.circle.fill", .blue) }
        if l.contains("quest") || l.contains("merg") || l.contains("re-roll") { return ("list.clipboard.fill", .purple) }
        if l.contains("drop") || l.contains("collect") || l.contains("sell") { return ("music.note", .teal) }
        if line.contains("⌛") { return ("hourglass", .purple) }
        return ("circle.fill", .gray)
    }

    func logRow(_ line: String) -> some View {
        let (icon, color) = kind(line)
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color.readable(scheme, contrast)).frame(width: 18)
            Text(parts.first ?? "").font(.caption.monospacedDigit()).subtle()
            Text(parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "").font(.callout)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    func matches(_ line: String) -> Bool {
        let l = line.lowercased()
        switch logFilter {
        case .all: return true
        case .quests: return l.contains("quest") || l.contains("merg") || l.contains("re-roll") || l.contains("skipping")
        case .trades: return line.contains("🤝") || l.contains("trade") || l.contains("offer") || l.contains("inbox") || l.contains("market")
        case .drops: return l.contains("drop") || l.contains("collect") || l.contains("sell") || l.contains("balance")
        case .problems: return kind(line).0 == "exclamationmark.triangle.fill"
        }
    }

    var activity: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                OptionPills(options: LogFilter.allCases, selection: $logFilter) { $0.rawValue }
                    .padding(4).glassEffect(.regular, in: Capsule())
                Spacer()
                RoundIconButton(icon: "doc.text", label: "Open the log file") { NSWorkspace.shared.open(Debug.logURL) }
                RoundIconButton(icon: "photo.on.rectangle", label: "Snapshots: screens the bot saved when something went wrong") { NSWorkspace.shared.open(Debug.folder) }
                RoundIconButton(icon: "trash", label: "Clear the activity list") { e.log.removeAll() }
            }
            let lines = e.log.filter(matches)
            Group {
                if lines.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "list.bullet.rectangle.portrait").font(.system(size: 34)).foregroundStyle(Theme.muted)
                        Text("No activity yet").font(Theme.display(22)).foregroundStyle(Theme.ink)
                        Text("Press Start, or choose another filter.").foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(lines.prefix(400).enumerated()), id: \.offset) { i, line in
                                logRow(line).padding(.vertical, 7).padding(.horizontal, 16)
                                if i < min(lines.count, 400) - 1 { Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 44) }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .surface()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: account popover

    var account: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.fill").font(.system(size: 40)).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Statistics").font(.headline)
                    Text("Since \(Date(timeIntervalSince1970: e.lifeSince).formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).subtle()
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                GridRow { stat("Quests completed", fmt(e.lifeQuests)); stat("Songs merged", fmt(e.lifeMerged)) }
                GridRow { stat("Trades done", fmt(e.lifeTrades)); stat("People traded with", fmt(e.traders.count)) }
                GridRow { stat("Offers posted", fmt(e.lifeOffers)); stat("Quest re-rolls", fmt(e.lifeRerolls)) }
                GridRow { stat("Lucky gems claimed", fmt(e.luckyGems)); stat("Sold from quests", fmt(e.lifeSold)) }
                GridRow { stat("Songs pulled", fmt(e.lifePulls)); stat("Total spent", fmt(e.lifeSpent)) }
                GridRow { stat("Cards sold", fmt(e.lifeSold)); stat("Coins from selling", "+" + fmt(e.lifeSoldCoins)) }
                GridRow {
                    stat("Net coins", (e.lifeSoldCoins - e.lifeSpent >= 0 ? "+" : "") + fmt(e.lifeSoldCoins - e.lifeSpent))
                    stat("Unique songs", fmt(Set(e.history.compactMap { songKey($0.title, $0.artist) }).count))
                }
            }
            if e.bestSale > 0 {
                Text("Best sale: \(fmt(e.bestSale)) — \(e.bestSaleName)").font(.caption).subtle()
            }
            let keptTotal = e.cats.rarities.filter { $0.keep == true }.reduce(0) { $0 + (e.rarityCounts[$1.name] ?? 0) }
            Text("Rare finds: \(keptTotal)").font(.callout.weight(.semibold))
            FlowChips(items: e.cats.rarities.map(\.name).filter { (e.rarityCounts[$0] ?? 0) > 0 }) { r in
                Chip(text: r, color: e.color(rarity: r), count: e.rarityCounts[r], icon: "diamond.fill")
            }
        }
        .padding(18).frame(width: 400)
    }

    func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedStringKey(label)).font(.caption).subtle()
            Text(value).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
        }
    }

    // MARK: collection

    var collection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HistoryCard(e: e)
                ArtistMetersCard()
                // Side by side when there's room, stacked on a narrow window.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        RecentRunsCard(runs: e.runs).frame(minWidth: 320)
                        ValuableSongsCard(e: e).frame(minWidth: 320)
                    }
                    VStack(spacing: 16) {
                        RecentRunsCard(runs: e.runs)
                        ValuableSongsCard(e: e)
                    }
                }
                economicsCard
                HStack(alignment: .top, spacing: 16) {
                    breakdown("Rarity", e.cats.rarities.map(\.name), e.rarityCounts, icon: "diamond.fill") { e.color(rarity: $0) }
                    breakdown("Genre", e.cats.genres.map(\.name), e.genreCounts, icon: "music.note") { e.color(genre: $0) }
                }
                HStack {
                    Text("Rarities and genres come from a list you can edit.").font(.caption).subtle()
                    Spacer()
                    Button("Edit list…") { e.editCategories() }
                    Button("Reload") { e.reloadCategories() }
                }
            }
            .padding(20)
        }
    }

    var economicsCard: some View {
        Card(title: "Coin economics", icon: "coin", tint: .yellow) {
            if e.economics.isEmpty {
                Text("Fills in as the bot pulls. Shows what each rarity costs and sells for, so you can see which drops lose coins.")
                    .font(.caption).subtle()
            } else {
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 8) {
                    GridRow {
                        ForEach(["Rarity", "Pulls", "Avg cost", "Avg sell", "Net if sold"], id: \.self) {
                            Text($0).font(.caption.weight(.semibold)).subtle()
                        }
                    }
                    Divider().gridCellColumns(5)
                    ForEach(e.economics) { row in
                        GridRow {
                            Chip(text: row.rarity, color: e.color(rarity: row.rarity), icon: "diamond.fill")
                            Text("\(row.pulls)").monospacedDigit()
                            Text(row.avgCost.map(fmt) ?? "—").monospacedDigit()
                            Text(row.avgSell.map(fmt) ?? "—").monospacedDigit()
                            Text(row.net.map { ($0 >= 0 ? "+" : "") + fmt($0) } ?? "—").monospacedDigit().bold()
                                .foregroundStyle(((row.net ?? 0) >= 0 ? Color.green : Color.red).readable(scheme, contrast))
                        }
                    }
                }
                Text("from \(fmt(e.history.count)) recorded pulls").font(.caption).subtle()
            }
        }
    }

    func breakdown(_ title: String, _ names: [String], _ counts: [String: Int], icon: String, color: @escaping (String) -> Color) -> some View {
        let all = names + (counts["Unknown"].map { _ in ["Unknown"] } ?? [])
        let sum = all.reduce(0) { $0 + (counts[$1] ?? 0) }
        let total = max(1, sum)
        let top = all.map { counts[$0] ?? 0 }.max() ?? 0
        return Card(title: title, icon: icon, tint: .accentColor) {
            Text("\(fmt(sum)) songs").font(.caption).subtle()
            ForEach(all, id: \.self) { n in
                let c = counts[n] ?? 0
                HStack(spacing: 10) {
                    Chip(text: n, color: color(n), icon: icon).frame(width: 170, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.06))
                            Capsule().fill(color(n).readable(scheme, contrast))
                                .frame(width: top > 0 ? max(c > 0 ? 4 : 0, g.size.width * CGFloat(c) / CGFloat(top)) : 0)
                        }
                    }.frame(height: 8)
                    Text("\(c)").monospacedDigit().bold().frame(width: 40, alignment: .trailing)
                    Text("\(Int((Double(c) / Double(total) * 100).rounded()))%").font(.caption).subtle()
                        .frame(width: 34, alignment: .trailing)
                }
            }
        }
    }

    func show(_ keywords: String, _ cat: SettingsCategory = .advanced) -> Bool {
        let q = settingsQuery.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return cat == settingsCategory }
        return keywords.lowercased().contains(q)
    }

    var settings: some View {
        VStack(spacing: 0) {
            if settingsQuery.isEmpty {
                OptionPills(options: SettingsCategory.allCases, selection: $settingsCategory) { $0.rawValue }
                    .padding(5).glassEffect(.regular, in: Capsule())
                    .padding(.top, 18).padding(.bottom, 4)
            }
            settingsForm
        }
    }

    var settingsForm: some View {
        Form {
            if show("shortcuts keyboard hotkeys command key pause resume stop start quests drops inbox offers esc", .shortcuts) {
                Section {
                    ForEach(HotkeyAction.allCases) { a in ShortcutRow(e: e, action: a) }
                    HStack {
                        Text("Shortcuts work from any app. Pausing holds the run where it is; Stop ends it.")
                            .font(.caption).subtle()
                        Spacer()
                        Button("Reset to defaults") { e.resetShortcuts() }
                    }
                } header: { Text("Keyboard shortcuts") }
            }
            if show("game window read from soundmap iphone mirroring drops check every seconds live screen feed background click mouse", .advanced) {
                Section("Updates") {
                    Toggle("Check GitHub for new versions", isOn: $e.checkUpdates)
                    HStack {
                        Text(e.updateStatus.isEmpty ? "You have version \(Engine.appVersion)." : e.updateStatus).font(.callout).subtle()
                        Spacer()
                        if let u = e.updateAvailable { InstallUpdateButton(e: e, u: u) }
                        Button("Check now") { Task { await e.checkForUpdate(manual: true) } }
                    }
                }
                Section("Menu bar") {
                    Toggle("Show Soundmap Stat Tools in the menu bar", isOn: $e.menuBarIcon)
                    Text("Start, pause and stop from the menu bar, and see what the bot is doing, without opening this window.").font(.caption).subtle()
                }
                Section("Learned tap positions") {
                    HStack {
                        Text(e.tapFixes.isEmpty ? "Nothing learned yet. When a button doesn't respond, the bot tries a little higher or lower and remembers what worked."
                             : "Learned for: " + e.tapFixes.keys.sorted().joined(separator: ", "))
                            .font(.callout).subtle()
                        Spacer()
                        Button("Forget") { e.tapFixes = [:] }.disabled(e.tapFixes.isEmpty)
                    }
                }
                Section("Game window") {
                    Picker("Read from", selection: $e.targetApp) {
                        Text("Soundmap (Mac app)").tag("Soundmap")
                        Text("iPhone Mirroring").tag("iPhone Mirroring")
                    }.disabled(e.running)
                    DecimalStepper(label: "Check for new drops every", value: $e.interval, range: 0.1...10, step: 0.1, suffix: "s", tint: .teal)
                    Toggle("Live screen feed", isOn: $e.liveFeed)
                    Toggle("Share the mouse with me", isOn: $e.shareMouse)
                    Text("So you can use your Mac while the bot runs: it waits until you stop moving the mouse or typing for a moment, taps, then puts your pointer back and returns you to your app.")
                        .font(.caption).subtle()
                    Toggle("Background clicks (experimental)", isOn: $e.backgroundClicks)
                    Text(e.backgroundClicks
                         ? "Taps go straight to iPhone Mirroring while it stays behind your other windows: your pointer doesn't move and your app stays in front. Scrolls and swipes can't be sent that way, so they still use the mouse (after waiting for you to pause, with “Share the mouse”). The bot holds taps while you're typing, and switches to normal clicks if the game ignores them."
                         : "Taps go straight to iPhone Mirroring in the background, so most of the bot's work never touches your pointer. Scrolls and swipes still use the mouse.")
                        .font(.caption).subtle()
                }
            }
            if show("what to open drops rarities genres pay unreadable lose coins loss", .drops) {
                Section("What to open (Drops)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Rarities to pay for")
                        FlowChips(items: e.cats.rarities.map(\.name)) { r in
                            Toggle(isOn: Binding(get: { !e.skipRarities.contains(r) },
                                                 set: { on in if on { e.skipRarities.remove(r) } else { e.skipRarities.insert(r) } })) {
                                Text(r).foregroundStyle(e.color(rarity: r))
                            }.toggleStyle(ChipToggleStyle())
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Genres to pay for")
                        FlowChips(items: e.cats.genres.map(\.name)) { g in
                            Toggle(isOn: Binding(get: { !e.skipGenres.contains(g) },
                                                 set: { on in if on { e.skipGenres.remove(g) } else { e.skipGenres.insert(g) } })) {
                                Text(g).foregroundStyle(e.color(genre: g))
                            }.toggleStyle(ChipToggleStyle())
                        }
                    }
                    Toggle("Open drops with unreadable rarity", isOn: $e.openUnreadable)
                    Toggle("Skip drops that usually lose coins", isOn: $e.lossLimitOn)
                    NumStepper(label: "…losing more than", value: $e.maxLoss, range: 0...10_000, step: 10, suffix: "coins", tint: .red)
                        .disabled(!e.lossLimitOn)
                    Text("Based on your pull history (5+ pulls per rarity).").font(.caption).subtle()
                }
            }
            if show("schedule start stop automatically hour time after quests", .quests) {
                Section("Schedule") {
                    NumStepper(label: "Stop after", value: $e.stopAfterQuests, range: 0...5000, step: 10, suffix: "quests", zeroText: "Never")
                    HStack {
                        Toggle("Start automatically at", isOn: $e.startAtOn)
                        Spacer()
                        Picker("", selection: $e.startAtHour) { ForEach(0..<24, id: \.self) { Text(e.hourText($0)).tag($0) } }
                            .labelsHidden().frame(width: 110).disabled(!e.startAtOn)
                    }
                    HStack {
                        Toggle("Stop at", isOn: $e.stopAtOn)
                        Spacer()
                        Picker("", selection: $e.stopAtHour) { ForEach(0..<24, id: \.self) { Text(e.hourText($0)).tag($0) } }
                            .labelsHidden().frame(width: 110).disabled(!e.stopAtOn)
                    }
                    Picker("Start in", selection: $e.scheduleMode) {
                        Text("The mode chosen on the Dashboard").tag("dashboard")
                        Text("Quests").tag("quests")
                        Text("Drops (spends coins)").tag("drops")
                    }
                    .disabled(!e.startAtOn)
                    Picker("During Double XP", selection: $e.doubleXPSwitch) {
                        Text("Keep the current mode").tag("keep")
                        Text("Switch to Quests").tag("quests")
                        Text("Switch to Drops (spends coins)").tag("drops")
                    }
                    Text("Starting needs this app open (it can be in the menu bar) and Soundmap on screen. During Double XP the bot can switch modes while the event runs and switch back when it ends — only while it's running.").font(.caption).subtle()
                }
            }
            if show("quests re-check skipped minutes merge reward sell tier trader+ re-roll reroll people username inbox offers", .quests) {
                Section("Quests") {
                    NumStepper(label: "Re-check skipped quests after", value: $e.questRetryMin, range: 0...240, suffix: "min", zeroText: "Constant", tint: .green)
                    Text("Constant: as soon as the bot reaches the bottom of the quest list it starts again from the top, trying each quest once per pass. Quests that need songs you don't have are re-tried when a new song arrives.").font(.caption).subtle()
                    Text("Claims finished quests first, then completes merge quests. Radiant Artist and Weekly Shiny quests are skipped.")
                        .font(.caption).subtle()
                    Toggle("Sell 2 songs when an artist's catalog is complete", isOn: $e.sellFromCollection)
                    Toggle("Then sell that artist's quest rewards with “Sell for”", isOn: $e.sellFullCatalogRewards)
                    Toggle("If they have no Common/Uncommon to spare, sell plain Rares", isOn: $e.sellRaresFromCollection)
                        .disabled(!e.sellFromCollection)
                    if e.sellRaresFromCollection {
                        Text("Sales can't be undone. Only Rares whose chip looks plain on every check are ticked — never a shiny, a song it isn't sure about, or a rarity on your keep list.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Text("Only Common, Uncommon and Rare rewards. Never a shiny, an Epic or another kept rarity, or a song it isn't sure about. Artists marked complete: \(e.fullCatalog.count) · remembered as full or 2 songs from full: \(ArtistBook.shared.nearFullCount).")
                        .font(.caption).subtle()
                    if !e.completeArtists.isEmpty {
                        HStack {
                            Text("Artists with full catalogs (skipped): \(e.completeArtists.count)")
                            Spacer()
                            Button("Clear list") { e.completeArtists = [] }
                        }
                    }
                    Toggle("Trader+ re-rolls", isOn: $e.traderPlus)
                if !e.traderPlus {
                    Text("Re-Roll is never used while this is off.").font(.caption).subtle()
                }
                    if e.traderPlus {
                        NumStepper(label: "Re-roll until “Trade with” ≤", value: $e.tradeMaxPeople, range: 1...50, suffix: "people", tint: .purple)
                        NumStepper(label: "Max re-rolls per quest", value: $e.maxRerolls, range: 1...200, step: 5, tint: .purple)
                        Toggle("Only keep trades open to any username", isOn: $e.tradeAnyName)
                        Toggle("Finish merge quests I have the songs for before re-rolling", isOn: $e.traderFinishFirst)
                        Text("Completes quests like “Merge 6 Hip-Hop songs” when you own enough matching songs, so the artist moves on toward a “Trade with” quest. A quest you can't finish is re-rolled on the next visit.").font(.caption).subtle()
                        Text("Re-rolls every quest, Acquire quests included, until it becomes Trade with your chosen number of people or fewer. Trades that need usernames starting with a certain letter are re-rolled too unless you turn that off. Requires Trader+.").font(.caption).subtle()
                    }
                }
            }
            if show("trading inbox check every minutes decline unfair fair offers market post rarities yours open offers", .trading) {
                Section("Trading") {
                    Toggle("Check inbox", isOn: $e.inboxOn)
                    NumStepper(label: "Check the inbox every", value: $e.inboxEvery, range: 1...120, suffix: "min", tint: .blue)
                        .disabled(!e.inboxOn)
                    Toggle("Decline unfair offers", isOn: $e.declineUnfair).disabled(!e.inboxOn)
                    Text("Accepts trades where you receive at least as many songs of equal or higher rarity.")
                        .font(.caption).subtle()
                    Toggle("Post offers", isOn: $e.listOn)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Rarities to post")
                        FlowChips(items: e.cats.rarities.map(\.name).filter { !e.isKept($0) }) { r in
                            Toggle(isOn: Binding(get: { e.listRarities.contains(r) },
                                                 set: { on in if on { e.listRarities.insert(r) } else { e.listRarities.remove(r) } })) {
                                Text(r).foregroundStyle(e.color(rarity: r))
                            }.toggleStyle(ChipToggleStyle())
                        }
                    }.disabled(!e.listOn)
                    NumStepper(label: "Offers to post per visit", value: $e.offersPerVisit, range: 1...20, tint: .orange).disabled(!e.listOn)
                    NumStepper(label: "Visit the market every", value: $e.listEvery, range: 1...240, suffix: "min", tint: .orange).disabled(!e.listOn)
                    NumStepper(label: "Stop posting at", value: $e.keepOpen, range: 1...100, suffix: "open offers", tint: .orange).disabled(!e.listOn)
                }
            }
            if show("notifications notify alerts mac stuck closed rare epic milestone quests stopped trades test", .alerts) {
                Section("Notifications") {
                    Toggle("Mac notifications", isOn: $e.notifyOn)
                    if e.notifyOn && !e.notifyAllowed {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text("Notifications are turned off for Soundmap Stat Tools in System Settings.")
                            Spacer()
                            Button("Open Settings") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                            }
                        }
                    }
                    ForEach(NotifyKind.allCases) { k in
                        Toggle(isOn: Binding(get: { e.notifyKinds.contains(k.rawValue) },
                                             set: { on in if on { e.notifyKinds.insert(k.rawValue) } else { e.notifyKinds.remove(k.rawValue) } })) {
                            HStack(spacing: 10) {
                                IconTile(icon: k.icon, color: k.color, size: 22)
                                Text(k.label)
                            }
                        }
                        .disabled(!e.notifyOn)
                    }
                    NumStepper(label: "Milestone every", value: $e.notifyEveryQuests, range: 1...500, suffix: "quests", tint: .green)
                        .disabled(!e.notifyOn || !e.notifyKinds.contains(NotifyKind.milestone.rawValue))
                    Button {
                        Notify.requestPermission { ok in
                            e.notifyAllowed = ok
                            Notify.send("Soundmap Stat Tools", "Notifications are working ✓")
                        }
                    } label: { Label("Send test notification", systemImage: "bell.badge") }
                    .disabled(!e.notifyOn)
                }
            }
            if show("phone ntfy push iphone alerts topic notifications away", .alerts) {
                Section("Phone alerts") {
                    PhoneAlertSettings(e: e)
                }
            }
            if show("spending budget skip drops costing stop after pulls coins cooldown ends keep reserve time limit", .drops) {
                Section("Spending (Drops)") {
                    NumStepper(label: "Skip drops costing more than", value: $e.maxCost, range: 0...100_000, step: 10, suffix: "coins", tint: .yellow)
                    NumStepper(label: "Session budget", value: $e.budget, range: 0...10_000_000, step: 500, suffix: "coins", zeroText: "no limit", tint: .yellow)
                    Picker("End the run", selection: $e.dropStop) { ForEach(DropStop.allCases) { Text($0.rawValue).tag($0) } }
                    if e.dropStop != .never {
                        NumStepper(label: e.dropStop == .cooldown ? "Pulls left (filled in from the hourglass)" : "Stop after", value: $e.maxDrops,
                                   range: 1...10_000, step: 5, suffix: "pulls", tint: .yellow)
                    }
                    NumStepper(label: "Keep at least", value: $e.keepCoins, range: 0...10_000_000, step: 500, suffix: "coins", zeroText: "off", tint: .yellow)
                    NumStepper(label: "Time limit", value: $e.dropMinutes, range: 0...1_440, step: 15, suffix: "min", zeroText: "off", tint: .yellow)
                }
            }
            if show("selling sell worth coins cooldown duplicates never sell rarities keep", .selling) {
                Section("Selling") {
                    Toggle("Sell cards above a value", isOn: $e.autoSell)
                    NumStepper(label: "Sell if worth at least", value: $e.sellAt, range: 1...100_000, step: 5, suffix: "coins", tint: .green)
                        .disabled(!e.autoSell)
                    Toggle("Sell everything during a cooldown", isOn: $e.sellDuringCooldown)
                    Toggle("Sell duplicates", isOn: $e.sellDuplicates)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Never sell these rarities")
                        FlowChips(items: e.cats.rarities.map(\.name)) { r in
                            Toggle(isOn: Binding(get: { e.isKept(r) }, set: { e.setKept(r, $0) })) {
                                Text(r).foregroundStyle(e.color(rarity: r))
                            }.toggleStyle(ChipToggleStyle())
                        }
                    }
                }
            }
            if show("cooldown hourglass epic lyrics songs counters", .drops) {
                Section("Cooldown") {
                    Picker("Cooldown comes from", selection: $e.cooldownSource) {
                        ForEach(CooldownSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if e.cooldownSource == .counters {
                        NumStepper(label: "Epic cooldown", value: $e.epicCooldown, range: 0...5_000, step: 10, suffix: "songs", tint: .pink)
                        NumStepper(label: "Lyrics cooldown", value: $e.lyricCooldown, range: 0...5_000, step: 10, suffix: "songs", tint: .brown)
                    }
                }
            }
            if show("self-check test screenshots regression screen reading baseline accept", .advanced) {
                Section("Self-check") { SelfCheckView(e: e) }
            }
            if show("recover recovery pause refused tap resume automatically by itself", .advanced) {
                Section("Recovery") {
                    Toggle("Close a refused screen and carry on by itself", isOn: $e.autoRecover)
                    Text("After a refused tap pauses the run, the bot closes the screen (a Cancel/No/X button, else the back arrow) after 12 s and resumes — at most 3 times in 10 minutes. Shop and payment screens are always left to you.")
                        .font(.caption).subtle()
                }
            }
            if SnowTheme.inSeason && show("snow theme christmas holiday lights winter festive seasonal", .advanced) {
                Section("Snow theme") { SnowThemeSettings() }
            }
            if show("now playing music spotify apple background colors album art blur animated media", .advanced) {
                Section("Now playing background") { NowPlayingSettings() }
            }
            if show("setup guide first run welcome permissions start again help", .advanced) {
                Section("Setup guide") {
                    HStack {
                        Text("The step-by-step guide that opens on a new install.").font(.callout).subtle()
                        Spacer()
                        Button("Run setup guide") { showSetup = true }
                    }
                }
            }
            if show("developer dev mode password test events simulate", .advanced) {
                Section("Developer mode") {
                    HStack {
                        Text("Test how the bot reads event screens and popups, without touching the game. Needs a password.").font(.callout).subtle()
                        Spacer()
                        Button("Open developer mode…") { showDev = true }
                    }
                }
            }
            if show("language idioma spanish español english translation", .advanced) {
                Section("Language") { LanguagePicker() }
            }
            if show("storage disk space size clean up trash debug screenshots promo", .advanced) {
                Section("Storage") { StorageSettings() }
            }
            if show("backup back up export restore data zip save", .advanced) {
                Section("Backups") { BackupSettings() }
            }
            if show("stats reset session lifetime history clear", .advanced) {
                Section("Stats") {
                    HStack {
                        Button("Reset session stats") { e.resetSession() }
                        Button("Reset lifetime stats", role: .destructive) { e.resetLifetime() }
                        Button("Clear pull history", role: .destructive) { e.clearHistory() }
                    }
                }
            }
            if show("button text open collect labels game changes", .advanced) {
                Section("Button labels") {
                    TextField("Open button", text: $e.openLabel)
                    TextField("Collect button", text: $e.collectLabel)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .overlay {
            if !settingsQuery.isEmpty && !anySettingMatches {
                ContentUnavailableView.search(text: settingsQuery)
            }
        }
    }

    var anySettingMatches: Bool {
        ["game window read from soundmap iphone mirroring drops check every seconds live screen feed background click mouse",
         "what to open drops rarities genres pay unreadable lose coins loss",
         "quests re-check skipped minutes merge reward sell tier trader+ re-roll reroll people username inbox offers",
         "trading inbox check every minutes decline unfair fair offers market post rarities yours open offers",
         "spending budget skip drops costing stop after pulls coins cooldown ends keep reserve time limit",
         "notifications notify alerts mac stuck closed rare epic milestone quests stopped trades test",
         "selling sell worth coins cooldown duplicates never sell rarities keep",
         "cooldown hourglass epic lyrics songs counters", "stats reset session lifetime history clear",
         "screen memory screens knows " + screenMemory.map { $0.0 + " " + $0.1 }.joined(separator: " "),
         "button text open collect labels game changes"].contains { show($0) }
    }
}

/// Stepper whose number is shown as a highlighted pill that pulses when it changes.
struct NumStepper: View {
    let label: String
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step: Int = 1
    var suffix: String = ""
    var zeroText: String? = nil
    var tint: Color = .accentColor
    var body: some View {
        Stepper(value: $value, in: range, step: step) {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(label))
                ValuePill(text: (value == 0 && zeroText != nil) ? zeroText! : fmt(value), suffix: zeroText != nil && value == 0 ? "" : suffix,
                          tint: tint, trigger: Double(value))
            }
        }
        .accessibilityValue("\(value) \(suffix)")
    }
}

struct DecimalStepper: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 0.1
    var suffix: String = ""
    var tint: Color = .accentColor
    var body: some View {
        Stepper(value: $value, in: range, step: step) {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(label))
                ValuePill(text: String(format: "%.1f", value), suffix: suffix, tint: tint, trigger: value)
            }
        }
        .accessibilityValue(String(format: "%.1f %@", value, suffix))
    }
}

/// The highlighted number: tinted pill, flashes solid and pops briefly whenever the value changes.
struct ValuePill: View {
    let text: String
    let suffix: String
    let tint: Color
    let trigger: Double
    @State private var flash = false
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        let c = tint.readable(scheme, contrast)
        HStack(spacing: 3) {
            Text(text).font(.body.monospacedDigit().weight(.bold))
                .contentTransition(.numericText())
            if !suffix.isEmpty { Text(suffix).font(.callout.weight(.medium)) }
        }
        .foregroundStyle(flash ? Color.white : c)
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(flash ? c : c.opacity(contrast == .increased ? 0.28 : 0.15)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(c.opacity(contrast == .increased ? 0.9 : 0.35)))
        .scaleEffect(flash ? 1.1 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: flash)
        .animation(.easeOut(duration: 0.2), value: trigger)
        .onChange(of: trigger) {
            flash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { flash = false }
        }
    }
}
