// Soundmap Stat Tools — Engine.swift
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

// MARK: - Engine (state machine)

enum Phase: Equatable {
    case searching                              // look for an "Open for" button
    case opening(since: Date, tries: Int)       // clicked Open, waiting for the card
    case collecting(since: Date, tries: Int)    // clicked Collect, waiting for it to close
    case selling(since: Date, tries: Int)       // clicked Sell, waiting for it to close
}

/// When a Drops run ends by itself.
enum DropStop: String, CaseIterable, Identifiable {
    case never = "Never", pulls = "After X pulls", cooldown = "When the cooldown ends"
    var id: String { rawValue }
    var short: String { switch self { case .never: return "Never"; case .pulls: return "After X pulls"; case .cooldown: return "Cooldown ends" } }
}

enum CooldownSource: String, CaseIterable { case game = "Game hourglass (read from screen)", counters = "My Epic / Lyrics counters" }

// MARK: - Speed

/// How patient the bot is with the game. Every tap waits for the game to react, then for the screen to hold still.
enum Speed: String, CaseIterable, Identifiable {
    case rapid = "Rapid", fast = "Fast", balanced = "Balanced", patient = "Patient"
    var id: String { rawValue }
    var afterTap: Double { switch self { case .rapid: return 0.06; case .fast: return 0.15; case .balanced: return 0.35; case .patient: return 0.7 } }
    var reactWait: Double { switch self { case .rapid: return 0.5; case .fast: return 0.8; case .balanced: return 1.5; case .patient: return 2.5 } }
    var still: Double { switch self { case .rapid: return 0.08; case .fast: return 0.15; case .balanced: return 0.4; case .patient: return 0.8 } }
    /// Pause after a tap before the next read.
    var settleMs: Int { switch self { case .rapid: return 35; case .fast: return 60; case .balanced: return 90; case .patient: return 150 } }
}

// MARK: - Keyboard shortcuts

/// What a keyboard shortcut can do. They work from any app, like Esc always has.
enum HotkeyAction: String, CaseIterable, Identifiable, Codable {
    case pause, stop, startQuests, startDrops, checkInbox, postOffers
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pause: return "Pause or resume"
        case .stop: return "Stop"
        case .startQuests: return "Start quests"
        case .startDrops: return "Start drops"
        case .checkInbox: return "Check the inbox now"
        case .postOffers: return "Post offers now"
        }
    }
    var detail: String {
        switch self {
        case .pause: return "Holds the run where it is. Nothing is reset."
        case .stop: return "Ends the run."
        case .startQuests, .startDrops: return "Only while stopped."
        case .checkInbox, .postOffers: return "While questing. Runs after the current quest."
        }
    }
    static let defaults: [HotkeyAction: Shortcut] = [
        .pause: Shortcut(keyCode: 25, mods: NSEvent.ModifierFlags.command.rawValue, key: "9"),
        .stop: Shortcut(keyCode: 53, mods: 0, key: "Esc"),
    ]
}

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var mods: UInt          // NSEvent modifier flags: command, option, control and shift only
    var key: String         // how the key is shown, e.g. "9" or "Esc"

    init(keyCode: UInt32, mods: UInt, key: String) { self.keyCode = keyCode; self.mods = mods; self.key = key }
    init(event: NSEvent) {
        keyCode = UInt32(event.keyCode)
        mods = event.modifierFlags.intersection([.command, .option, .control, .shift]).rawValue
        key = Shortcut.names[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "?").uppercased()
    }
    static let names: [UInt16: String] = [53: "Esc", 49: "Space", 36: "Return", 48: "Tab", 51: "Delete",
        123: "←", 124: "→", 125: "↓", 126: "↑", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: mods) }
    var label: String {
        (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + key
    }
    var carbonMods: UInt32 {
        (flags.contains(.command) ? UInt32(cmdKey) : 0) | (flags.contains(.option) ? UInt32(optionKey) : 0)
            | (flags.contains(.control) ? UInt32(controlKey) : 0) | (flags.contains(.shift) ? UInt32(shiftKey) : 0)
    }
    /// A plain letter or number on its own would block typing everywhere, so it needs ⌘, ⌥ or ⌃.
    var needsModifier: Bool {
        !flags.contains(.command) && !flags.contains(.option) && !flags.contains(.control)
            && keyCode != 53 && !(Shortcut.names[UInt16(keyCode)]?.hasPrefix("F") ?? false)
    }
}

/// System-wide shortcuts (Carbon hot keys: they work while another app is in front, and the key press
/// goes to Soundmap Stat Tools instead of that app).
final class Hotkeys {
    static let shared = Hotkeys()
    var onFire: ((HotkeyAction) -> Void)?
    private(set) var failed: Set<HotkeyAction> = []
    private var refs: [EventHotKeyRef] = []
    private var installed = false

    func register(_ map: [HotkeyAction: Shortcut], when active: (HotkeyAction) -> Bool) {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let all = HotkeyAction.allCases
                if Int(id.id) < all.count { let a = all[Int(id.id)]; DispatchQueue.main.async { Hotkeys.shared.onFire?(a) } }
                return noErr
            }, 1, &spec, nil, nil)
        }
        unregisterAll()
        for (i, a) in HotkeyAction.allCases.enumerated() {
            guard let sc = map[a], active(a) else { continue }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(sc.keyCode, sc.carbonMods, EventHotKeyID(signature: OSType(0x534D_5454), id: UInt32(i)),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { failed.insert(a) }
        }
    }

    func unregisterAll() {
        for r in refs { UnregisterEventHotKey(r) }
        refs = []; failed = []
    }
}

@MainActor
final class Engine: ObservableObject {
    static let shared = Engine()
    @Published var runs: [RunSummary] = Runs.load()
    @Published var showcase: [ShowcaseItem] = Showcase.load()
    @Published var eventRewards: [EventReward] = EventRewards.load()
    var knownArtists: Set<String>?
    var lastDetailTitle = ""
    var lastHopelessNote = ""
    var balanceSuspect: Int?
    // Run health (reset on Start)
    var healthMisreads = 0, healthUnknown = 0, healthRefused = 0, healthRecovered = 0
    /// After a refused tap paused the run: when the bot tries to close the screen and carry on by itself.
    var autoRecoverAt: Date?
    var recoveries: [Date] = []
    @Published var autoRecover = Store.bool("autoRecover", true) { didSet { Store.set(autoRecover, "autoRecover") } }
    var eventFound: (event: String, item: String, at: Date)?
    var eventSeenAt = Date.distantPast
    var dropOpenedAt = Date.distantPast
    var eventPressAt = Date.distantPast
    var eventUnknownSince: Date?
    var eventPicture: (file: String, tint: String)?
    @Published var days: [String: DayStat] = DayStats.load()
    @Published var stopAfterQuests = Store.int("stopAfterQuests", 0) { didSet { Store.set(stopAfterQuests, "stopAfterQuests") } }
    @Published var startAtOn = Store.bool("startAtOn", false) { didSet { Store.set(startAtOn, "startAtOn") } }
    /// Which mode a scheduled start uses: "dashboard" (whatever's chosen there), "quests" or "drops".
    @Published var scheduleMode = Store.str("scheduleMode", "dashboard") { didSet { Store.set(scheduleMode, "scheduleMode") } }
    /// During Double XP: "keep" the current mode, or switch to "quests" or "drops" (Drops spends coins) and back after.
    @Published var doubleXPSwitch = Store.str("doubleXPSwitch", "keep") { didSet { Store.set(doubleXPSwitch, "doubleXPSwitch") } }
    var modeBeforeDoubleXP: Mode?
    var doubleWasOn = false
    /// Sell plain Rares from an artist's collection when they have no Common/Uncommon to spare. Off unless you switch it on.
    @Published var sellRaresFromCollection = Store.bool("sellRaresFromCollection", false) {
        didSet {
            Store.set(sellRaresFromCollection, "sellRaresFromCollection")
            // Artists skipped for having nothing to sell get another go.
            if sellRaresFromCollection {
                for (k, n) in ArtistBook.shared.notes where n.noSellableAt != nil { completeArtists.remove(k) }
            }
        }
    }
    @Published var startAtHour = Store.int("startAtHour", 1) { didSet { Store.set(startAtHour, "startAtHour") } }
    @Published var stopAtOn = Store.bool("stopAtOn", false) { didSet { Store.set(stopAtOn, "stopAtOn") } }
    @Published var stopAtHour = Store.int("stopAtHour", 7) { didSet { Store.set(stopAtHour, "stopAtHour") } }
    @Published var menuBarIcon = Store.bool("menuBarIcon", true) { didSet { if oldValue != menuBarIcon { Store.set(menuBarIcon, "menuBarIcon") } } }
    var lastScheduleAction = Store.str("lastScheduleAction", "")
    struct UpdateInfo { let version: String; let url: URL; var zip: URL? = nil }
    @Published var updateAvailable: UpdateInfo?
    @Published var checkUpdates = Store.bool("checkUpdates", true) { didSet { Store.set(checkUpdates, "checkUpdates") } }
    @Published var updateStatus = ""
    @Published var cats = Categories.load()

    // Settings (saved between launches)
    @Published var targetApp = Store.str("targetApp", "Soundmap") { didSet { Store.set(targetApp, "targetApp") } }
    @Published var openLabel = Store.str("openLabel", "Open for") { didSet { Store.set(openLabel, "openLabel") } }
    @Published var collectLabel = Store.str("collectLabel", "Collect") { didSet { Store.set(collectLabel, "collectLabel") } }
    @Published var maxCost = Store.int("maxCost", 500) { didSet { Store.set(maxCost, "maxCost") } }
    @Published var budget = Store.int("budget", 5_000) { didSet { Store.set(budget, "budget") } }
    @Published var maxDrops = Store.int("maxDrops", 0) { didSet { Store.set(maxDrops, "maxDrops") } }
    /// How a Drops run ends: never, after X pulls, or when the game's hourglass cooldown runs out (X is then filled
    /// in from the hourglass and kept up to date while it counts down).
    @Published var dropStop = DropStop(rawValue: Store.str("dropStop", "")) ?? (Store.int("maxDrops", 0) > 0 ? .pulls : .never) {
        didSet {
            Store.set(dropStop.rawValue, "dropStop")
            if dropStop == .cooldown, let c = gameCooldown, c > 0 { maxDrops = c }
            if dropStop == .pulls, maxDrops == 0 { maxDrops = 50 }
        }
    }
    /// Never spend below this many coins (0 = off).
    @Published var keepCoins = Store.int("keepCoins", 0) { didSet { Store.set(keepCoins, "keepCoins") } }
    /// End a Drops run after this many minutes (0 = off).
    @Published var dropMinutes = Store.int("dropMinutes", 0) { didSet { Store.set(dropMinutes, "dropMinutes") } }
    /// Pulls when this run started (the pull counter covers the whole session), and whether the cooldown just ended.
    var dropsAtStart = 0
    var cooldownEndedThisRun = false
    var cooldownZeroSince: Date?
    var cooldownZeroReads = 0
    var cooldownSeenThisRun = false
    var dropsThisRun: Int { max(0, drops - dropsAtStart) }
    @Published var interval = Store.dbl("interval", 0.3) { didSet { Store.set(interval, "interval") } }
    @Published var autoSell = Store.bool("autoSell", false) { didSet { Store.set(autoSell, "autoSell") } }
    @Published var sellAt = Store.int("sellAt", 50) { didSet { Store.set(sellAt, "sellAt") } }
    @Published var sellDuringCooldown = Store.bool("sellDuringCooldown", false) { didSet { Store.set(sellDuringCooldown, "sellDuringCooldown") } }
    @Published var sellDuplicates = Store.bool("sellDuplicates", false) { didSet { Store.set(sellDuplicates, "sellDuplicates") } }
    @Published var skipRarities = Set(Store.d.stringArray(forKey: "skipRarities") ?? []) { didSet { Store.set(Array(skipRarities), "skipRarities") } }
    @Published var skipGenres = Set(Store.d.stringArray(forKey: "skipGenres") ?? []) { didSet { Store.set(Array(skipGenres), "skipGenres") } }
    @Published var openUnreadable = Store.bool("openUnreadable", false) { didSet { Store.set(openUnreadable, "openUnreadable") } }
    @Published var lossLimitOn = Store.bool("lossLimitOn", false) { didSet { Store.set(lossLimitOn, "lossLimitOn") } }
    @Published var maxLoss = Store.int("maxLoss", 60) { didSet { Store.set(maxLoss, "maxLoss") } }
    @Published var liveFeed = Store.bool("liveFeed", true) { didSet { Store.set(liveFeed, "liveFeed") } }
    /// Normal clicks wait for a pause in your own mouse/keyboard use, then put your pointer back and return you to
    /// the app you were in — so you can keep using the Mac while the bot runs.
    @Published var shareMouse = Store.bool("shareMouse", true) { didSet { Store.set(shareMouse, "shareMouse") } }
    var borrowed: (point: CGPoint, app: NSRunningApplication?)?
    var giveBackTask: Task<Void, Never>?
    var waitingForYouSince: Date?
    @Published var waitingForYou = false
    @Published var backgroundClicks = Store.bool("backgroundClicks", false) { didSet { Store.set(backgroundClicks, "backgroundClicks"); bgFailed = false } }
    @Published var cooldownSource = CooldownSource(rawValue: Store.str("cooldownSource", CooldownSource.game.rawValue)) ?? .game {
        didSet { Store.set(cooldownSource.rawValue, "cooldownSource") }
    }
    @Published var epicCooldown = Store.int("epicCooldown", 400) { didSet { Store.set(epicCooldown, "epicCooldown") } }
    @Published var lyricCooldown = Store.int("lyricCooldown", 200) { didSet { Store.set(lyricCooldown, "lyricCooldown") } }

    // Lifetime tracking (saved between launches)
    @Published var rarityCounts = Store.counts("rarityCounts") { didSet { Store.set(rarityCounts, "rarityCounts") } }
    @Published var genreCounts = Store.counts("genreCounts") { didSet { Store.set(genreCounts, "genreCounts") } }
    @Published var lifePulls = Store.int("lifePulls", 0) { didSet { Store.set(lifePulls, "lifePulls") } }
    @Published var lifeSpent = Store.int("lifeSpent", 0) { didSet { Store.set(lifeSpent, "lifeSpent") } }
    @Published var lifeSold = Store.int("lifeSold", 0) { didSet { Store.set(lifeSold, "lifeSold") } }
    @Published var lifeSoldCoins = Store.int("lifeSoldCoins", 0) { didSet { Store.set(lifeSoldCoins, "lifeSoldCoins") } }
    @Published var lifeSkipped = Store.int("lifeSkipped", 0) { didSet { Store.set(lifeSkipped, "lifeSkipped") } }
    @Published var bestSale = Store.int("bestSale", 0) { didSet { Store.set(bestSale, "bestSale") } }
    @Published var bestSaleName = Store.str("bestSaleName", "") { didSet { Store.set(bestSaleName, "bestSaleName") } }
    @Published var lifeSince = Store.dbl("lifeSince", 0) { didSet { Store.set(lifeSince, "lifeSince") } }
    /// Songs pulled since the last Epic / Lyrics (-1 = none seen yet).
    @Published var sinceEpic = Store.int("sinceEpic", -1) { didSet { Store.set(sinceEpic, "sinceEpic") } }
    @Published var sinceLyric = Store.int("sinceLyric", -1) { didSet { Store.set(sinceLyric, "sinceLyric") } }
    @Published var history: [Pull] = History.load()
    var knownSongs = Set<String>()

    // Live screen info
    @Published var balance: Int?
    @Published var diamonds: Int?
    @Published var gameCooldown: Int?

    // Session
    @Published var running = false { didSet { if !running && oldValue { runEndedAt = Date() } else if running { runEndedAt = nil } } }
    var runEndedAt: Date?
    @Published var phase: Phase = .searching
    @Published var startBalance: Int?
    @Published var drops = 0
    @Published var spent = 0
    @Published var soldCount = 0
    @Published var soldCoins = 0
    @Published var skipped = 0
    @Published var dupes = 0
    @Published var cycleTimes: [Double] = []
    @Published var log: [String] = []
    @Published var screenOK = CGPreflightScreenCaptureAccess()
    @Published var axOK = AXIsProcessTrusted()

    private var task: Task<Void, Never>?
    @Published var paused = false
    @Published var clickSpeed = ClickSpeed(rawValue: Store.str("clickSpeed", ClickSpeed.quick.rawValue)) ?? .quick { didSet { Store.set(clickSpeed.rawValue, "clickSpeed") } }
    /// Adds several checked songs to a quest in one quick burst instead of one tap per screen read.
    @Published var autoAddSongs = Store.bool("autoAddSongs", true) { didSet { Store.set(autoAddSongs, "autoAddSongs") } }
    @Published var speed = Speed(rawValue: Store.str("speed", Speed.balanced.rawValue)) ?? .balanced { didSet { Store.set(speed.rawValue, "speed") } }
    var pausedAt: Date?
    var forceInbox = false, forceMarket = false
    @Published var shortcuts: [HotkeyAction: Shortcut] = Engine.loadShortcuts()
    private var balanceBeforeOpen: Int?
    private var pendingPrice: Int?
    private var openCharged = false               // the balance dropped after tapping Open: never tap it again for this drop
    private var holdOpenUntil = Date.distantPast  // don't open another drop before this (a paid card may still be coming)
    var pendingSale = 0
    private var cycleStart: Date?
    private var skipSignature: String?
    private var lastDetailRead = Date.distantPast
    var bgFailed = false
    private let feed = FrameFeed()
    private var cachedWindow: SCWindow?
    private var cachedAt = Date.distantPast
    var lastFrame: (CGImage, [TextHit])?
    var lastWidgetPush = Date.distantPast
    var lastSnapshot: [String: Date] = [:]
    var cardWaitUntil: Date?
    var cardFirstSeen: Date?
    var cardLoadedAt: Date?
    /// When the free "Open drop" was tapped: the reward card follows after an animation.
    var rewardDropAt = Date.distantPast
    /// 1 s pause before tapping "Open drop" / the quest's Open button, so the screen is complete first.
    var dropSeenAt: Date?
    var openSeenAt: Date?
    /// After "Open drop": how long the quest page/list has been showing with no card, and the most detailed
    /// in-between frame (used as the reward picture if the game never shows a Collect card).
    var dropPageSince: Date?
    var dropBest: (img: CGImage, hits: [TextHit], art: Double)?
    var dropShotsTaken = 0
    var lastFinishedKey = ""
    var recoverStep = 0
    var lastRecover = Date.distantPast

    // Quests
    @Published var mode = Mode(rawValue: Store.str("mode", "Drops")) ?? .drops { didSet { Store.set(mode.rawValue, "mode") } }
    @Published var questRetryMin = Store.int("questRetryMin", 3) { didSet { Store.set(questRetryMin, "questRetryMin") } }
    @Published var lifeQuests = Store.int("lifeQuests", 0) { didSet { Store.set(lifeQuests, "lifeQuests") } }
    @Published var lifeMerged = Store.int("lifeMerged", 0) { didSet { Store.set(lifeMerged, "lifeMerged") } }
    @Published var questsDone = 0
    @Published var songsMerged = 0
    @Published var questsSkipped = 0
    var questStatus = "Idle" { willSet { if newValue != questStatus { objectWillChange.send() } } }
    var questTitle = "" { willSet { if newValue != questTitle { objectWillChange.send() } } }
    var questAdded = 0 { willSet { if newValue != questAdded { objectWillChange.send() } } }
    var questNeeded = 0 { willSet { if newValue != questNeeded { objectWillChange.send() } } }
    @Published var traderPlus = Store.bool("traderPlus", false) { didSet { Store.set(traderPlus, "traderPlus") } }
    /// Trader+: finish merge quests you already have the songs for before re-rolling, so each artist moves on to
    /// its next quest (and soon reaches a "Trade with" quest) instead of re-rolling away work you could finish.
    @Published var traderFinishFirst = Store.bool("traderFinishFirst", true) { didSet { Store.set(traderFinishFirst, "traderFinishFirst") } }
    @Published var tradeMaxPeople = Store.int("tradeMaxPeople", 10) { didSet { Store.set(tradeMaxPeople, "tradeMaxPeople") } }
    @Published var maxRerolls = Store.int("maxRerolls", 100) { didSet { Store.set(maxRerolls, "maxRerolls") } }
    /// Trader+: also re-roll "Trade with N people whose username starts with …" (only open-to-anyone trades are kept).
    @Published var tradeAnyName = Store.bool("tradeAnyName", true) { didSet { Store.set(tradeAnyName, "tradeAnyName") } }
    @Published var inboxOn = Store.bool("inboxOn", false) { didSet { Store.set(inboxOn, "inboxOn") } }
    @Published var inboxEvery = Store.int("inboxEvery", 5) { didSet {
        Store.set(inboxEvery, "inboxEvery")
        nextInbox = max(Date(), Date(timeIntervalSince1970: Store.dbl("lastInboxAt", 0)).addingTimeInterval(Double(inboxEvery) * 60))
    } }
    @Published var declineUnfair = Store.bool("declineUnfair", true) { didSet { Store.set(declineUnfair, "declineUnfair") } }
    @Published var listOn = Store.bool("listOn", false) { didSet { Store.set(listOn, "listOn") } }
    @Published var listEvery = Store.int("listEvery", 5) { didSet {
        Store.set(listEvery, "listEvery")
        nextList = max(Date(), Date(timeIntervalSince1970: Store.dbl("lastListAt", 0)).addingTimeInterval(Double(listEvery) * 60))
    } }
    @Published var keepOpen = Store.int("keepOpen", 15) { didSet { Store.set(keepOpen, "keepOpen") } }
    @Published var listRarities = Set(Store.d.stringArray(forKey: "listRarities") ?? ["Common", "Uncommon"]) { didSet { Store.set(Array(listRarities), "listRarities") } }
    @Published var offersPerVisit = Store.int("offersPerVisit", 3) { didSet { Store.set(offersPerVisit, "offersPerVisit") } }
    @Published var lifeTrades = Store.int("lifeTrades", 0) { didSet { Store.set(lifeTrades, "lifeTrades") } }
    @Published var lifeOffers = Store.int("lifeOffers", 0) { didSet { Store.set(lifeOffers, "lifeOffers") } }
    @Published var lifeRerolls = Store.int("lifeRerolls", 0) { didSet { Store.set(lifeRerolls, "lifeRerolls") } }
    @Published var luckyGems = Store.int("luckyGems", 0) { didSet { Store.set(luckyGems, "luckyGems") } }
    /// Also send alerts to your phone through ntfy (off until you switch it on and pick a topic).
    @Published var phoneOn = Store.bool("phoneOn", false) { didSet { Store.set(phoneOn, "phoneOn") } }
    @Published var phoneTopic = Store.str("phoneTopic", "") { didSet { Store.set(phoneTopic, "phoneTopic") } }
    @Published var notifyOn = Store.bool("notifyOn", true) { didSet { Store.set(notifyOn, "notifyOn"); if notifyOn { Notify.requestPermission { self.notifyAllowed = $0 } } } }
    @Published var notifyKinds = Set(Store.d.stringArray(forKey: "notifyKinds") ?? NotifyKind.allCases.filter(\.defaultOn).map(\.rawValue)) {
        didSet { Store.set(Array(notifyKinds), "notifyKinds") }
    }
    @Published var notifyEveryQuests = Store.int("notifyEveryQuests", 10) { didSet { Store.set(notifyEveryQuests, "notifyEveryQuests") } }
    @Published var notifyAllowed = true
    /// Sell a quest's reward song when that artist is 1–2 songs from their next tier.
    @Published var sellFromCollection = Store.bool("sellFromCollection", false) { didSet { Store.set(sellFromCollection, "sellFromCollection") } }
    /// Full-catalog artists: sell their quest rewards with "Sell for" on the reward card (Common, Uncommon and Rare
    /// only, never a shiny or a kept rarity), so their catalog never fills up again and no trip to the artist page is needed.
    @Published var sellFullCatalogRewards = Store.bool("sellFullCatalogRewards", Store.bool("sellFromCollection", false)) {
        didSet { Store.set(sellFullCatalogRewards, "sellFullCatalogRewards") }
    }
    /// Artists that showed "No track found" (every song collected).
    @Published var fullCatalog = Set(Store.d.stringArray(forKey: "fullCatalogArtists") ?? []) {
        didSet { Store.set(Array(fullCatalog).sorted(), "fullCatalogArtists") }
    }
    var rewardSellAt = Date.distantPast
    /// The reward card the bot pressed "Sell for" on, waiting for the game's "Are you sure to quicksell…?" — counted once confirmed.
    var pendingRewardSale: (title: String?, artist: String?, rarity: String?, coins: Int)?
    /// Selling is final, so a reward card's chip is checked on several frames first (the shiny glow pulses).
    var sellLooks: (key: String, count: Int, at: Date) = ("", 0, .distantPast)
    /// Artists whose whole catalog is collected (game says "No track found") — their quests are skipped.
    @Published var completeArtists = Set(Store.d.stringArray(forKey: "completeArtists") ?? []) { didSet { Store.set(Array(completeArtists), "completeArtists") } }
    @Published var traders = Set(Store.d.stringArray(forKey: "traders") ?? []) { didSet { Store.set(Array(traders), "traders") } }
    @Published var tradesDone = 0
    @Published var offersPosted = 0
    @Published var rerollsDone = 0
    var goal: Goal = .quests
    var nextInbox = Date.distantPast
    var nextList = Date.distantPast
    var tradeTried: [String: Date] = [:]
    var tradeDone = Set<String>()
    var tradeRecorded = Set<String>()
    var rerolls = 0
    /// When the open quest first showed "no songs to merge" (Trader+ waits a moment for the Re-roll button before leaving).
    var noSongsSeenAt: Date?
    var offerStage = 0          // 0 none, 1 adding a song, 2 submitted
    var offerTaps = 0
    var offerScrolls = 0
    var offerSubmittedAt: Date?
    var offerSongName = ""
    var offerOpenedAt = Date.distantPast
    var lastFinishFirstNote = ""
    var offerTapAt = Date.distantPast
    var offerFixes = 0
    var listLeaving = 0
    var claimTried: [String: Date] = [:]
    var lastStableKey = ""
    var leftDetailAt = Date.distantPast
    var lastSellAt = Date.distantPast
    var unstableSince: Date?
    var offersThisVisit = 0
    var inboxStep = 0
    var inboxButtonScrolls = 0
    var inboxEnteredAt = Date.distantPast     // when the inbox was opened this visit
    var inboxSeenSig = ""                     // what the inbox showed last look, and since when (taps wait until it holds still)
    var inboxSeenButtons: [CGPoint?] = []
    var inboxSeenSince = Date.distantPast
    var lastConnectTry = Date.distantPast
    var lastReopenTry = Date.distantPast
    var lastClaimScan = Date.distantPast
    var scanningClaims = false
    var scanStale = 0
    var claimVisit = false
    var rowTapAt: Date?
    var lastRerollAt = Date.distantPast
    var lastRerollTitle = ""
    var rerollsStreak = 0
    var letsGoTaps = 0
    /// Shinies seen (by song title), kept between runs so a shiny is protected even where its glow can't be read.
    @Published var shinySongs: Set<String> = Set(Store.d.stringArray(forKey: "shinySongs") ?? []) {
        didSet { if shinySongs != oldValue { Store.set(Array(shinySongs).sorted(), "shinySongs") } }
    }
    /// How each remembered shiny looked when it was spotted ("Nightcore 2 — Ken Carson"), for showing in lists.
    var shinyNames: [String: String] = (Store.d.dictionary(forKey: "shinyNames") as? [String: String]) ?? [:] {
        didSet { Store.set(shinyNames, "shinyNames") }
    }
    /// A remembered shiny for display: its spotted name, or its key tidied up ("nightcore2|kencarson" → "Nightcore2 — Kencarson").
    func shinyDisplayName(_ key: String) -> String {
        if let n = shinyNames[key] { return n }
        return key.split(separator: "|").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " — ")
    }
    @Published var shiniesProtected = 0
    var protectedOffers = Set<String>()
    var lastQuickKey = ""
    var keyChangedAt = Date.distantPast
    // Learning from taps that do nothing (see press / reviewLastPress).
    var pendingPress: (label: String, key: String, at: Date, nudge: Int)?
    var pressMisses: [String: (count: Int, at: Date)] = [:]
    @Published var tapFixes: [String: Int] = (Store.d.dictionary(forKey: "tapFixes") as? [String: Int]) ?? [:] {
        didSet { Store.set(tapFixes, "tapFixes") }
    }
    @Published var tapsLearnedThisRun = 0
    var shiniesThisRun = 0
    /// Small vertical nudges (share of the window height) tried when a button doesn't respond. Negative = lower.
    static let tapNudges: [CGFloat] = [0, -0.008, 0.008, -0.015, 0.015]
    var lastTapAt = Date.distantPast
    var tapKey = ""
    var lastNoTrackAt = Date.distantPast
    var lastCardKey = ""
    var lastCardAt = Date.distantPast
    var lastCardRetries = 0
    var lastCardSold = false
    @Published var runStartedAt: Date?
    var inventoryChangedAt = Date.distantPast      // a song arrived: undoable quests may be doable now
    var skipKind: [String: String] = [:]           // quest key → "nosongs"
    var skipLogged: [String: Date] = [:]
    /// Quests passed over without opening during this pass through the list, by kind — logged as one line.
    var passSkips: [String: Set<String>] = [:]
    var passOddExamples: [String] = []
    var passSummaryAt = Date()

    /// One line for everything skipped without opening since the last summary.
    func logPassSummary(_ now: Date) {
        let total = passSkips.values.reduce(0) { $0 + $1.count }
        guard total > 0 else { return }
        var parts: [String] = []
        if let n = passSkips["acquire"]?.count { parts.append("\(n) Acquire (finish when you pull shiny/Epic/Radiant songs)") }
        if let n = passSkips["trade"]?.count { parts.append("\(n) Trade (your trades count toward them)") }
        if let n = passSkips["special"]?.count { parts.append("\(n) special Radiant/Weekly Shiny") }
        if let n = passSkips["other"]?.count {
            parts.append("\(n) unreadable or unknown" + (passOddExamples.isEmpty ? "" : " (e.g. \(passOddExamples.joined(separator: "; ")))"))
        }
        note("Passed over \(total) quests without opening them: " + parts.joined(separator: ", "))
        passSkips = [:]; passOddExamples = []; passSummaryAt = now
    }
    @Published var events: [BotEvent] = []
    @Published var rewardShots: [RewardShot] = []
    @Published var eventBanner: String?
    @Published var readyQuestsSeen = 0
    var wheelNotified = Date.distantPast
    var sellJob: SellJob?
    var lastNotified: [String: Date] = [:]
    var pickedRows = Set<Int>()
    var lastQuestArtist: String?
    var lastQuestMore: Int?
    var lastQuestFinishedAt = Date.distantPast
    var rerollBlocked = false
    var rerollPopupStrikes = 0
    var rerollPopupTaps = 0
    var tradeQuestsOpen = 0
    var keptTrades = Set<String>()
    var lastPopupRerollAt = Date.distantPast
    var sawUnlimitedPopup = false
    var unlimitedPopupSince: Date?
    var lastScrollAt = Date.distantPast
    var acquireNoOpen = 0
    var rowTapRetries = 0
    var claimWaitStart: Date?
    var claimScrolled = false
    var falseReady: [String: Date] = [:]     // quests whose ✓ turned out to be a misread (ignored for 30 min)
    var inboxRefreshAt = Date.distantPast
    var claimingTrade = false
    let scrollSign = -1          // fixed: negative wheel = reveal content further down
    var qphase: QPhase = .navigate {
        didSet {
            switch qphase {
            case .navigate, .roundWait: questStep = currentQuest == nil ? 0 : 1
            case .filling: questStep = 2
            case .confirming: questStep = 3
            case .afterMerge: questStep = 4
            }
        }
    }
    /// 0 idle · 1 opening · 2 adding songs · 3 unlocking · 4 merging / reward
    var questStep = 0 { willSet { if newValue != questStep { objectWillChange.send() } } }
    var currentQuest: QuestRow?
    var questNeeds: Int?
    var triedAt: [String: Date] = [:]
    var shinyVotes: [String: Int] = [:]
    var rememberedQuests = 0 { willSet { if newValue != rememberedQuests { objectWillChange.send() } } }
    var refusedPopupAt = Date.distantPast
    var refusedCloseTries = 0
    var pickupTitle: String?
    var pickupSince = Date.distantPast
    var listStale = 0
    var lastListSignature = ""
    var listWaitUntil = Date.distantPast
    var passSeen = Set<String>()          // quests seen on the list in this pass
    var passStartedAt = Date()            // with "Constant" re-checks, a quest is tried once per pass
    var unknownSince: Date?
    var scrollCheck: (hits: [TextHit], down: Bool)?

    init() {
        if lifeSince == 0 { lifeSince = Date().timeIntervalSince1970 }
        if let old = rarityCounts.removeValue(forKey: "Lyric") { rarityCounts["Lyrics", default: 0] += old }
        if !Store.bool("migratedV4", false) {         // faster scans are now cheap: lower the old 1.5 s default
            if interval >= 1.5 { interval = 0.3 }
            Store.set(true, "migratedV4")
        }
        knownSongs = Set(history.compactMap { songKey($0.title, $0.artist) }); knownArtists = nil
    }

    func color(rarity r: String) -> Color { Color(hex: cats.rarities.first { $0.name == r }?.color) }
    func color(genre g: String) -> Color { Color(hex: cats.genres.first { $0.name == g }?.color) }
    func isKept(_ r: String) -> Bool { cats.rarities.first { $0.name == r }?.keep ?? false }

    func setKept(_ r: String, _ on: Bool) {
        guard let i = cats.rarities.firstIndex(where: { $0.name == r }) else { return }
        cats.rarities[i].keep = on
        saveCategories()
    }

    func saveCategories() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(cats).write(to: Categories.fileURL)
    }

    func editCategories() { NSWorkspace.shared.open(Categories.fileURL) }
    func reloadCategories() { cats = Categories.load(); note("Reloaded rarities & genres (\(cats.rarities.count) / \(cats.genres.count)).") }

    /// Average cost and sell value per rarity, from pull history.
    var economics: [Economics] {
        let names = cats.rarities.map(\.name) + ["Unknown"]
        return names.compactMap { r in
            let ps = history.filter { $0.rarity == r }
            guard !ps.isEmpty else { return nil }
            let costs = ps.map(\.cost).filter { $0 > 0 }
            let sells = ps.compactMap(\.sell)
            return Economics(rarity: r, pulls: ps.count,
                             avgCost: costs.isEmpty ? nil : costs.reduce(0, +) / costs.count,
                             avgSell: sells.isEmpty ? nil : sells.reduce(0, +) / sells.count)
        }
    }

    /// Average sell value of a rarity, once there are at least 5 samples.
    func expectedSell(_ r: String) -> Int? {
        let sells = history.filter { $0.rarity == r }.compactMap(\.sell)
        return sells.count >= 5 ? sells.reduce(0, +) / sells.count : nil
    }

    var avgCycle: Double? { cycleTimes.isEmpty ? nil : cycleTimes.reduce(0, +) / Double(cycleTimes.count) }

    /// Why a Drops run should end now (checked only between drops, never with a card on its way).
    func dropStopReason(_ now: Date) -> String? {
        switch dropStop {
        case .never: break
        case .pulls:
            if maxDrops > 0, dropsThisRun >= maxDrops { return "Done: pulled \(dropsThisRun) drops." }
        case .cooldown:
            if cooldownEndedThisRun { return "The cooldown ended: pulled \(dropsThisRun) drops." }
            if maxDrops > 0, cooldownSeenThisRun, dropsThisRun >= maxDrops { return "Pulled \(dropsThisRun) drops, the cooldown's count." }
        }
        if dropMinutes > 0, let st = runStartedAt, now.timeIntervalSince(st) >= Double(dropMinutes) * 60 {
            return "Time limit reached (\(dropMinutes) min): pulled \(dropsThisRun) drops."
        }
        return nil
    }

    /// True while a pull cooldown is running.
    var onCooldown: Bool {
        switch cooldownSource {
        case .game: return (gameCooldown ?? 0) > 0
        case .counters:
            return (sinceEpic >= 0 && sinceEpic < epicCooldown) || (sinceLyric >= 0 && sinceLyric < lyricCooldown)
        }
    }

    /// This run's pace, from Start to now.
    var questsPerHour: Int? {
        guard let started = runStartedAt, questsDone > 0 else { return nil }
        let hours = max((runEndedAt ?? Date()).timeIntervalSince(started) / 3600, 1.0 / 60)
        return Int((Double(questsDone) / hours).rounded())
    }

    /// Timers the Dashboard counts down to. Quest re-check only shows while every quest is waiting.
    /// Promo pictures (hidden switch): `defaults write local.soundmaptools promoCapture -bool YES`.
    /// While running, every ~3 s it saves what the game shows plus this app's window at the same moment,
    /// to ~/Library/Application Support/Soundmap Stat Tools/promo/, with a note of what the bot was doing.
    var promoLastAt = Date.distantPast
    func promoTick() async {
        guard running, Store.bool("promoCapture", false), Date().timeIntervalSince(promoLastAt) > 3,
              let (game, _) = lastFrame else { return }
        promoLastAt = Date()
        let dir = Categories.dataFolder.appendingPathComponent("promo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "HHmmss"
        let stamp = f.string(from: Date())
        Debug.writePNG(game, to: dir.appendingPathComponent("\(stamp)-game.png"))
        if let me = try? await Debug.captureOwnWindow() { Debug.writePNG(me, to: dir.appendingPathComponent("\(stamp)-app.png")) }
        try? "\(phaseText)\n\(questTitle)".write(to: dir.appendingPathComponent("\(stamp).txt"), atomically: true, encoding: .utf8)
    }

    func scheduledActions() -> [(name: String, at: Date)] {
        var out: [(name: String, at: Date)] = []
        if mode == .quests {
            if case .roundWait(let until) = qphase { out.append(("Quest re-check", until)) }
            if inboxOn { out.append(("Inbox", nextInbox)) }
            if listOn { out.append(("Offers", nextList)) }
        }
        return out
    }

    var phaseText: String {
        guard running else { return "Stopped" }
        if paused { return "Paused\(shortcuts[.pause].map { " — \($0.label) to resume" } ?? "")" }
        if waitingForYou { return "Waiting for you to pause the mouse…" }
        if mode == .quests { return questStatus }
        switch phase {
        case .searching: return sellDuringCooldown && onCooldown ? "Looking for a drop · cooldown: selling all" : "Looking for a drop…"
        case .opening: return "Opening drop…"
        case .collecting: return "Collecting…"
        case .selling: return "Selling…"
        }
    }

    func note(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        events.append(BotEvent(date: Date(), kind: EventKind.of(s), text: s))
        if events.count > 400 { events.removeFirst(events.count - 400) }
        log.insert("\(f.string(from: Date()))  \(s)", at: 0)
        if log.count > 300 { log.removeLast() }
        let d = DateFormatter(); d.dateFormat = "yyyy-MM-dd HH:mm:ss"
        Debug.log("\(d.string(from: Date()))  [\(mode.rawValue)] \(s)")
        if running && s.hasPrefix("Recovering") { healthRecovered += 1 }
    }

    /// Send a Mac notification if that kind is switched on (at most once every 2 min per kind, except rare pulls).
    func notify(_ kind: NotifyKind, _ title: String, _ body: String) {
        let phone = phoneOn && !phoneTopic.isEmpty
        guard notifyOn || phone, notifyKinds.contains(kind.rawValue) else { return }
        if kind != .rare && kind != .milestone, let t = lastNotified[kind.rawValue], Date().timeIntervalSince(t) < 120 { return }
        lastNotified[kind.rawValue] = Date()
        if notifyOn { Notify.send(title, body) }
        if phone { PhoneAlert.send(phoneTopic, title, body) }
    }

    func checkNotifyPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { st in
            let ok = st.authorizationStatus == .authorized || st.authorizationStatus == .provisional
            DispatchQueue.main.async { self.notifyAllowed = ok }
        }
    }

    func deleteReward(_ shot: RewardShot) {
        try? FileManager.default.removeItem(at: shot.url)
        rewardShots.removeAll { $0.id == shot.id }
    }
    func deleteAllRewards() {
        for r in rewardShots { try? FileManager.default.removeItem(at: r.url) }
        rewardShots = []
    }
    /// Pictures deleted outside the app (e.g. in Finder) disappear from the list.
    func pruneRewards() {
        let kept = rewardShots.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        if kept.count != rewardShots.count { rewardShots = kept }
    }

    // MARK: shiny memory (kept while the app is open)

    /// Remembers a song as shiny so it's never traded, merged, posted or sold — even when the glow
    /// can't be seen later (e.g. on a screen without the halo).
    /// Remembered as "title|artist" whenever the artist is known: songs called "Outro" or "Amazing" by other
    /// artists are not shinies. (Older entries are title-only; those only count where no artist can be read.)
    func rememberShiny(_ title: String?, artist: String? = nil, where place: String) {
        guard let t = title, squash(t).count >= 2, t != "?" else { return }
        let a = artist.map(squash) ?? ""
        let k = a.count >= 2 && artist != "?" ? squash(t) + "|" + a : squash(t)
        if shinySongs.insert(k).inserted {
            shinyNames[k] = a.count >= 2 && artist != "?" ? "\(t) — \(artist!)" : t
            shiniesThisRun += 1
            note("✨ Shiny spotted: \(t)\(a.count >= 2 ? " — \(artist!)" : "") (\(place)) — it will never be traded, merged, posted or sold")
            snapshot("shiny-spotted")
        }
    }
    /// Songs whose chip looked "maybe shiny" on some frame this run: never sold this run, even if a later frame looks plain
    /// (the shiny glow pulses, so one frame can catch it dim).
    var maybeShiny = Set<String>()
    func noteMaybeShiny(_ title: String?, artist: String?) {
        guard let t = title, squash(t).count >= 2 else { return }
        maybeShiny.insert(squash(t) + "|" + squash(artist ?? ""))
    }
    func isMaybeShiny(_ title: String?, artist: String?) -> Bool {
        guard let t = title else { return false }
        return maybeShiny.contains(squash(t) + "|" + squash(artist ?? ""))
    }
    func isShinyKnown(_ title: String?, artist: String? = nil) -> Bool {
        guard let t = title else { return false }
        if isMaybeShiny(t, artist: artist) { return true }
        let tk = squash(t)
        if let artist, artist != "?", squash(artist).count >= 2 {
            // Older title-only entries still count for distinctive titles ("margiela", "nightcore2"); short common
            // titles ("outro", "amazing") only count with the artist, so other artists' songs aren't blocked.
            return shinySongs.contains(tk + "|" + squash(artist)) || (tk.count >= 8 && shinySongs.contains(tk))
        }
        return shinySongs.contains(tk) || shinySongs.contains { $0.hasPrefix(tk + "|") }
    }

    /// A row in the collection's sell mode that may be sold: Common/Uncommon, not never-sell, clearly not shiny.
    func sellable(_ chip: TextHit, _ rarity: String, hits: [TextHit], img: CGImage, order: [String], artist: String? = nil) -> Bool {
        guard order.contains(rarity), !isKept(rarity) else { return false }
        let title = hits.first { t in t.box.maxX < chip.box.minX && abs(t.box.midY - chip.box.midY) < 0.03 && t.box.minX > 0.15 }?.text
        let sc = shinyCheck(chip, in: img)
        if sc == .shiny { rememberShiny(title, artist: artist, where: "your collection") }
        if sc == .unsure { noteMaybeShiny(title, artist: artist) }
        return sc == .normal && !isShinyKnown(title, artist: artist)
    }

    /// A song row the bot may use (merge, offer, sell): readable rarity, not never-sell, clearly not shiny.
    /// The game already lists only songs that fit the quest; of those, spend Commons before rarer songs.
    func cheapestFirst(_ rows: [SongRow]) -> SongRow? {
        let rank = ["common": 0, "uncommon": 1, "rare": 2]
        return rows.min { a, b in
            let ra = rank[a.rarity.lowercased()] ?? 3, rb = rank[b.rarity.lowercased()] ?? 3
            return ra != rb ? ra < rb : a.tapY > b.tapY        // same rarity: the higher row on screen
        }
    }

    func usable(_ r: SongRow) -> Bool {
        if r.shiny == .shiny {
            // Never tapped while it glows; remembered for the whole run once a second frame agrees.
            let k = squash(r.title)
            shinyVotes[k, default: 0] += 1
            if shinyVotes[k]! >= 2 { rememberShiny(r.title, artist: r.artist, where: "song list") }
        }
        if r.shiny != .normal || isShinyKnown(r.title, artist: r.artist) { return false }
        return !isKept(r.rarity)
    }

    /// Saves a kept card (Epic, Lyrics, anything on the keep list, or a confirmed shiny) to the Stats showcase.
    func addToShowcase(_ img: CGImage, _ s: Screen, source: String) {
        let r = s.rarity ?? "Unknown"
        let shiny = s.title.map { isShinyKnown($0, artist: s.artist) && !isMaybeShiny($0, artist: s.artist) } ?? false
        guard isKept(r) || shiny else { return }
        let title = s.title ?? "Unknown song", artist = s.artist ?? ""
        if let last = showcase.first(where: { squash($0.title) == squash(title) && squash($0.artist) == squash(artist) }),
           Date().timeIntervalSince(last.date) < 120 { return }            // the same card seen twice
        let tall = ShowcaseItem.isTallRarity(r)
        guard let pic = Showcase.savePicture(img, tall: tall) else { return }
        showcase.insert(ShowcaseItem(id: pic.art, file: pic.art, title: title, artist: artist, rarity: r, genre: s.genre ?? "",
                                     date: Date(), source: source, shiny: shiny, tint: pic.tint, cardFile: pic.card, tall: tall), at: 0)
        if showcase.count > 400 {
            for old in showcase.suffix(from: 400) { try? FileManager.default.removeItem(at: old.url); try? FileManager.default.removeItem(at: old.cardURL) }
            showcase = Array(showcase.prefix(400))
        }
        Showcase.write(showcase)
    }
    func removeFromShowcase(_ item: ShowcaseItem) {
        try? FileManager.default.removeItem(at: item.url)
        if item.cardURL != item.url { try? FileManager.default.removeItem(at: item.cardURL) }
        showcase.removeAll { $0.id == item.id }
        Showcase.write(showcase)
    }

    /// Keep a temporary picture of each quest reward (cleared when the app starts).
    func saveRewardShot(_ img: CGImage, _ s: Screen, quest: String?, sold: Bool) {
        let dir = RewardShot.folder
        let H = img.height, W = img.width
        // The song card sits in the middle of the screen.
        let crop = img.cropping(to: CGRect(x: 0, y: Int(Double(H) * 0.12), width: W, height: Int(Double(H) * 0.70))) ?? img
        let f = DateFormatter(); f.dateFormat = "HHmmss"
        let url = dir.appendingPathComponent("\(f.string(from: Date()))-\(UUID().uuidString.prefix(6)).png")
        if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, crop, nil); CGImageDestinationFinalize(dest)
        }
        rewardShots.insert(RewardShot(url: url, title: s.title ?? "Unknown song", artist: s.artist ?? quest ?? "",
                                      rarity: s.rarity ?? "Unknown", date: Date(), sold: sold), at: 0)
        if !sold { addToShowcase(img, s, source: quest != nil ? "Quest reward" : "Received") }
        if rewardShots.count > 60 {
            for old in rewardShots.suffix(from: 60) { try? FileManager.default.removeItem(at: old.url) }
            rewardShots = Array(rewardShots.prefix(60))
        }
    }

    /// Write stats for the desktop widget and ask it to refresh.
    func publishWidget(force: Bool = false) {
        if force { recordDay() }
        if !force, Date().timeIntervalSince(lastWidgetPush) < 5 { return }
        lastWidgetPush = Date()
        struct WidgetStats: Codable {
            var lifeQuests: Int, sessionQuests: Int, lifeMerged: Int, lifeTrades: Int, lifeOffers: Int
            var running: Bool, status: String, updated: Date
        }
        let st = WidgetStats(lifeQuests: lifeQuests, sessionQuests: questsDone, lifeMerged: lifeMerged, lifeTrades: lifeTrades,
                             lifeOffers: lifeOffers, running: running, status: phaseText, updated: Date())
        guard let group = Bundle.main.object(forInfoDictionaryKey: "SMTAppGroup") as? String, !group.isEmpty,
              let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
              let data = try? JSONEncoder().encode(st) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent("stats.json"), options: .atomic)
        WidgetCenter.shared.reloadTimelines(ofKind: "QuestWidget")
    }

    /// Save the last screen the bot read (at most once a minute per reason) for later inspection.
    func snapshot(_ label: String) {
        guard let (img, hits) = lastFrame else { return }
        if let t = lastSnapshot[label], Date().timeIntervalSince(t) < 60 { return }
        lastSnapshot[label] = Date()
        if running {
            if ["card-unreadable", "reroll-not-found", "quest-not-unlocking", "card-slow"].contains(label) { healthMisreads += 1 }
            if label.contains("unknown") || label == "event-screen" { healthUnknown += 1 }
        }
        Debug.snapshot(img, hits: hits, label: label)
    }

    // MARK: Permissions

    /// Asks macOS once (it only shows its prompt the first time), then opens the right Settings page.
    func requestPermissions() {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            openSettings("Privacy_ScreenCapture")
        } else if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            openSettings("Privacy_Accessibility")
        }
        refreshPermissions()
    }

    /// True when macOS is running this copy from a hidden temporary folder, because it was opened straight
    /// from Downloads. Permissions given to that copy don't stick: it has to be moved to Applications.
    var runningFromDownloads: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

    /// For when the switches in System Settings are on but macOS still says no. macOS tracks these permissions
    /// by the app's signature, so after an update (or switching between a downloaded and a self-built copy)
    /// the switch it shows can belong to the old copy. This clears this app's own entries and asks again.
    func resetPermissions() {
        let id = Bundle.main.bundleIdentifier ?? "local.soundmaptools"
        for service in ["ScreenCapture", "Accessibility"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = ["reset", service, id]
            try? p.run(); p.waitUntilExit()
        }
        note("Reset Screen Recording and Accessibility for this app — switch them on again in Settings, then press Relaunch.")
        CGRequestScreenCaptureAccess()
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        openSettings("Privacy_ScreenCapture")
        refreshPermissions()
    }

    func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    func refreshPermissions() {
        screenOK = CGPreflightScreenCaptureAccess()
        axOK = AXIsProcessTrusted()
    }

    /// Screen Recording changes only take effect after a relaunch.
    func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.5; open \"\(Bundle.main.bundlePath)\""]
        try? p.run()
        NSApp.terminate(nil)
    }

    // MARK: Resets

    func resetSession() {
        drops = 0; spent = 0; soldCount = 0; soldCoins = 0; skipped = 0; dupes = 0; cycleTimes = []
        startBalance = balance
        note("Session stats reset.")
    }

    func resetLifetime() {
        rarityCounts = [:]; genreCounts = [:]; sinceEpic = -1; sinceLyric = -1
        lifePulls = 0; lifeSpent = 0; lifeSold = 0; lifeSoldCoins = 0; lifeSkipped = 0; bestSale = 0; bestSaleName = ""
        lifeSince = Date().timeIntervalSince1970
        note("Lifetime stats reset.")
    }

    func clearHistory() {
        History.clear(); history = []; knownSongs = []; knownArtists = nil
        note("Pull history cleared (duplicate detection and coin economics start fresh).")
    }

    // MARK: Run loop

    func toggle() { running ? stop("Stopped.") : start() }

    func start() {
        refreshPermissions()
        guard screenOK, axOK else {
            note("Missing \(screenOK ? "" : "Screen Recording ")\(axOK ? "" : "Accessibility ")permission — use the banner above.")
            return
        }
        running = true
        phase = .searching
        bgFailed = false
        qphase = .navigate; currentQuest = nil; triedAt = [:]; listStale = 0; unknownSince = nil
        passSeen = []; passStartedAt = Date(); lastListSignature = ""
        goal = .quests; offerStage = 0; listLeaving = 0; cardWaitUntil = nil; recoverStep = 0
        // Keep the schedule across restarts; anything overdue runs shortly after Start.
        let lastInbox = Date(timeIntervalSince1970: Store.dbl("lastInboxAt", 0))
        let lastList = Date(timeIntervalSince1970: Store.dbl("lastListAt", 0))
        nextInbox = max(Date().addingTimeInterval(20), lastInbox.addingTimeInterval(Double(inboxEvery) * 60))
        nextList = max(Date().addingTimeInterval(8), lastList.addingTimeInterval(Double(listEvery) * 60))
        tradeTried = [:]; tradeDone = []; tradeRecorded = []; claimTried = [:]; claimingTrade = false
        lastClaimScan = .distantPast; scanningClaims = false; rowTapAt = nil; rowTapRetries = 0; rerollBlocked = false
        rerollPopupStrikes = 0; rerollPopupTaps = 0; acquireNoOpen = 0; sawUnlimitedPopup = false; lastPopupRerollAt = .distantPast; dropSeenAt = nil; openSeenAt = nil; dropPageSince = nil; dropBest = nil; dropShotsTaken = 0
        sellJob = nil; pickedRows = []
        questStatus = "Starting…"
        runStartedAt = Date()
        // "This run" numbers start from zero each Start (quests per hour used to divide the whole app session's
        // quests by just this run's time, giving numbers like 1,600 an hour).
        questsDone = 0; songsMerged = 0; questsSkipped = 0; tradesDone = 0; offersPosted = 0; rerollsDone = 0
        dropsAtStart = drops; cooldownEndedThisRun = false; cooldownSeenThisRun = false; cooldownZeroSince = nil; cooldownZeroReads = 0
        soldCount = 0; soldCoins = 0; spent = 0; maybeShiny = []; pendingRewardSale = nil; sellLooks = ("", 0, .distantPast)
        paused = false; pausedAt = nil; forceInbox = false; forceMarket = false
        waitUntil = nil; waitReason = ""; networkErrors = []; popupsHandled = 0; offersThisVisit = 0
        pendingPress = nil; pressMisses = [:]; tapsLearnedThisRun = 0; shiniesThisRun = 0
        healthMisreads = 0; healthUnknown = 0; healthRefused = 0; healthRecovered = 0; autoRecoverAt = nil
        let keys = [shortcuts[.stop].map { "\($0.label) to stop" }, shortcuts[.pause].map { "\($0.label) to pause" }].compactMap { $0 }
        note("Started \(mode == .quests ? "quests" : "drops").\(keys.isEmpty ? "" : " Press " + keys.joined(separator: ", ") + " from any app.")")
        publishWidget(force: true)
        refreshHotkeys()
        task = Task { [weak self] in
            while let self, !Task.isCancelled, self.running {
                if self.paused { await self.pausedTick(); try? await Task.sleep(for: .milliseconds(200)); continue }
                if self.mode == .quests { await self.questTick() } else { await self.tick() }
                await self.promoTick()
                // Mid-sequence: poll quickly. Waiting for drops: use the user's interval.
                let wait = self.mode == .quests ? 0.03 : self.phase == .searching ? self.interval : 0.15
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    func stop(_ why: String) {
        guard running else { return }
        DispatchQueue.global(qos: .utility).async { ShinyRefs.save() }
        Housekeeping.runInBackground()
        running = false
        phase = .searching
        task?.cancel(); task = nil
        paused = false; pausedAt = nil
        refreshHotkeys()
        Task { await feed.stop() }
        note(why)
        summarizeRun(why)
        publishWidget(force: true)
        if why != "Stopped." && !why.hasPrefix("Stopped (") { notify(.stopped, "Soundmap Stat Tools stopped", why) }
    }

    // MARK: Pause and shortcuts

    /// Pausing holds the run where it is: nothing is reset and it carries on from the same step.
    private var spendBlocks: [Date] = []
    /// A tap was refused because it could spend something. Logged with a screenshot; the bot pauses so you can
    /// close the screen yourself (on a shop or payment screen straight away, otherwise after 2 refusals in a minute).
    func spendBlocked(_ why: String, hit: TextHit) {
        let now = Date()
        spendBlocks = spendBlocks.filter { now.timeIntervalSince($0) < 60 } + [now]
        if running { healthRefused += 1 }
        note("🛑 Didn't tap \(hit.text.isEmpty ? "there" : "“\(hit.text)”") — \(why). The bot never spends gems, diamonds or money.")
        snapshot("spend-blocked")
        Blackbox.save(label: "spend-blocked")
        if why.hasPrefix("shop") || spendBlocks.count >= 2, running, !paused {
            paused = true; pausedAt = now
            recoveries = recoveries.filter { now.timeIntervalSince($0) < 600 }
            // Not a shop/payment screen, and it hasn't had to do this 3 times in 10 minutes: it closes it itself shortly.
            if autoRecover && !why.hasPrefix("shop") && recoveries.count < 3 {
                autoRecoverAt = now.addingTimeInterval(12)
                note("⏸ Paused: a screen that can spend gems or money is open. The bot will close it and carry on in 12 s (or close it yourself and press Resume).")
            } else {
                note("⏸ Paused: a screen that can spend gems or money is open. Close it in the game, then press Resume.")
            }
            notify(.stuck, "Paused: purchase screen", "Soundmap is showing something that costs gems or money. Close it, then resume the bot.")
            publishWidget(force: true)
        }
    }

    /// While paused after a refused tap: once its time comes, close the screen (a cancel-type button, else the back
    /// arrow) and resume. Shop and payment screens are always left to you.
    func pausedTick() async {
        guard paused, let at = autoRecoverAt, Date() >= at else { return }
        autoRecoverAt = nil
        guard let pair = try? await grab() else { return }
        let (win, img) = pair
        let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img)) ?? [] }.value
        lastFrame = (img, hits)
        if hits.contains(where: { h in SpendGuard.shopScreen.contains { h.low.contains($0) } || SpendGuard.price(h.text) }) {
            note("⏸ Still paused: that's a shop or payment screen, which is always left to you. Close it, then press Resume.")
            notify(.stuck, "Paused: purchase screen", "Close it in Soundmap, then resume the bot.")
            return
        }
        recoveries.append(Date()); healthRecovered += 1
        let closers = ["x", "close", "cancel", "not now", "no thanks", "maybe later", "no", "back"]
        var done = false
        if let c = hits.first(where: { closers.contains($0.low) && $0.box.midY > 0.065 && $0.box.midY < 0.9 }) { done = await press(c, in: win) }
        if !done { let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win) }
        try? await Task.sleep(for: .milliseconds(600))
        spendBlocks = []
        note("🔁 Recovered by itself: closed the screen and carried on (\(recoveries.count) of 3 allowed in 10 min)")
        resume()
    }

    func togglePause() {
        guard running else { return }
        if paused { resume(); return }
        paused = true; pausedAt = Date()
        note("⏸ Paused\(shortcuts[.pause].map { " — press \($0.label) again to resume" } ?? "")")
        publishWidget(force: true)
    }

    func resume() {
        guard paused else { return }
        let away = Int(Date().timeIntervalSince(pausedAt ?? Date()))
        paused = false; pausedAt = nil; autoRecoverAt = nil
        // These timers measure how long a screen has been up: don't let the pause look like the game being stuck.
        unknownSince = nil; unstableSince = nil; lastQuickKey = ""; waitUntil = nil; waitReason = ""
        note("▶︎ Resumed after \(away >= 60 ? "\(away / 60) min \(away % 60) s" : "\(away) s")")
        publishWidget(force: true)
    }

    static func loadShortcuts() -> [HotkeyAction: Shortcut] {
        guard let d = Store.d.data(forKey: "shortcuts"),
              let m = try? JSONDecoder().decode([String: Shortcut].self, from: d) else { return HotkeyAction.defaults }
        var out: [HotkeyAction: Shortcut] = [:]
        for (k, v) in m { if let a = HotkeyAction(rawValue: k) { out[a] = v } }
        return out
    }

    func setShortcut(_ sc: Shortcut?, for a: HotkeyAction) {
        // One shortcut, one action: take it off any other action first.
        if let sc { for (other, v) in shortcuts where other != a && v.keyCode == sc.keyCode && v.mods == sc.mods { shortcuts[other] = nil } }
        shortcuts[a] = sc
        saveShortcuts()
    }

    func resetShortcuts() { shortcuts = HotkeyAction.defaults; saveShortcuts() }

    private func saveShortcuts() {
        let m = Dictionary(uniqueKeysWithValues: shortcuts.map { ($0.key.rawValue, $0.value) })
        if let d = try? JSONEncoder().encode(m) { Store.d.set(d, forKey: "shortcuts") }
        refreshHotkeys()
    }

    /// Registers only the shortcuts that do something right now, so Esc and ⌘9 still reach other apps while stopped.
    func refreshHotkeys() {
        Hotkeys.shared.onFire = { [weak self] a in Task { @MainActor in self?.hotkey(a) } }
        let running = self.running, mode = self.mode
        Hotkeys.shared.register(shortcuts) { a in
            switch a {
            case .pause, .stop: return running
            case .startQuests, .startDrops: return !running
            case .checkInbox, .postOffers: return running && mode == .quests
            }
        }
        objectWillChange.send()
    }

    private func hotkey(_ a: HotkeyAction) {
        switch a {
        case .pause: togglePause()
        case .stop: stop("Stopped (\(shortcuts[.stop]?.label ?? "shortcut")).")
        case .startQuests: guard !running else { return }; mode = .quests; start()
        case .startDrops: guard !running else { return }; mode = .drops; start()
        case .checkInbox:
            guard running, mode == .quests else { return }
            forceInbox = true; nextInbox = Date(); note("Inbox check requested — it runs after the current quest.")
        case .postOffers:
            guard running, mode == .quests else { return }
            forceMarket = true; nextList = Date(); note("Posting offers requested — it runs after the current quest.")
        }
    }

    // MARK: Window capture

    private func findWindow() async throws -> SCWindow? {
        if let w = cachedWindow, Date().timeIntervalSince(cachedAt) < 1 { return w }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let me = ProcessInfo.processInfo.processIdentifier
        let name = targetApp.lowercased()
        cachedWindow = content.windows.filter { w in
            guard let app = w.owningApplication, app.processID != me,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return false }
            return app.applicationName.lowercased() == name && w.frame.width > 150 && w.frame.height > 150
        }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        cachedAt = Date()
        return cachedWindow
    }

    /// Latest picture of the game window: live feed if possible, else a one-off screenshot.
    func grab() async throws -> (SCWindow, CGImage)? {
        guard let win = try await findWindow() else { await feed.stop(); return nil }
        if liveFeed {
            do {
                try await feed.ensure(for: win)
                // A feed that has gone quiet for a few seconds may be stuck (it once showed the same screen for
                // minutes): take a fresh screenshot instead so the bot never acts on an old picture.
                if let img = feed.latest, feed.age < 3 { return (win, img) }
                // Quiet feed (a still screen sends no frames): one fresh screenshot a second is plenty.
                if let shot = quietShot, Date().timeIntervalSince(shot.at) < 1 { return (win, shot.img) }
            } catch {
                liveFeed = false
                note("Live feed unavailable (\(error.localizedDescription)) — using screenshots.")
            }
        }
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(win.frame.width * scale)
        cfg.height = Int(win.frame.height * scale)
        cfg.showsCursor = false
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        if liveFeed { quietShot = (img, Date()) }
        return (win, img)
    }
    private var quietShot: (img: CGImage, at: Date)?

    /// OCR off the main thread. Fast mode (~7 ms) for polling, accurate (~100+ ms) for decisions.
    private func read(_ img: CGImage, accurate: Bool) async -> Screen {
        let cats = self.cats, ol = openLabel, cl = collectLabel
        return await Task.detached(priority: .userInitiated) {
            let hits = (try? recognizeText(in: img, fast: !accurate)) ?? []
            return Screen(hits: hits, image: accurate ? img : nil, cats: cats, openLabel: ol, collectLabel: cl)
        }.value
    }

    private func updateTopBar(_ s: Screen) {
        if let d = s.diamonds { diamonds = d }
        // The full map top bar (with diamonds) is where the hourglass lives: no hourglass there = no cooldown.
        if s.diamonds != nil {
            let new = s.cooldown ?? 0
            let now = Date()
            if new == 0 {
                // The hourglass hides for a moment while a card animates in or out, which used to read as
                // "cooldown finished" with hundreds of pulls left. Only believe 0 with no card on screen, read
                // 3 times over 4 s — and, if the last count was well above 0 (it counts down one per pull),
                // only after 20 s of 0.
                if s.collectButton != nil || s.openButton == nil && (gameCooldown ?? 0) > 0 { return }
                if cooldownZeroSince == nil { cooldownZeroSince = now; cooldownZeroReads = 0 }
                cooldownZeroReads += 1
                let waited = now.timeIntervalSince(cooldownZeroSince!)
                let last = gameCooldown ?? 0
                if cooldownZeroReads < 3 || waited < 4 || (last > 3 && waited < 20) { return }
            } else {
                cooldownZeroSince = nil; cooldownZeroReads = 0
            }
            if new > 0 && (gameCooldown ?? 0) == 0 { note("⌛ Game cooldown started: \(new)") }
            if new == 0 && (gameCooldown ?? 0) > 0 {
                note("⌛ Game cooldown finished")
                if running && mode == .drops && dropStop == .cooldown { cooldownEndedThisRun = true }
            }
            gameCooldown = new
            if running && mode == .drops && dropStop == .cooldown {
                // Fill X in from the hourglass: the pulls left in the cooldown, counted from this run's pulls so far.
                if new > 0 { maxDrops = dropsThisRun + new; cooldownSeenThisRun = true }
                else if !cooldownSeenThisRun && !cooldownEndedThisRun {
                    stop("No cooldown is running, so there's nothing to wait for. Choose “After X pulls” to set a number instead.")
                }
            }
        }
    }

    /// False when the tap was refused (spend guard, Re-Roll without Trader+) or couldn't be sent.
    @discardableResult
    func press(_ hit: TextHit, in win: SCWindow) async -> Bool {
        // Re-roll only works with Trader+; without it the button just opens a popup — never tap it then.
        if !traderPlus || rerollBlocked, let hits = lastFrame?.1,
           hits.contains(where: { r in
               (squash(r.text).hasSuffix("reroll") || r.low == "re-roll")
                   && abs(r.box.midY - hit.box.midY) < 0.035
                   && hit.box.midX > r.box.minX - 0.12 && hit.box.midX < r.box.maxX + 0.12
           }) {
            Debug.log("blocked a tap on Re-Roll (Trader+ is off)")
            return false
        }
        // Spend guard: never tap anything that buys, costs gems/diamonds or real money (or coins outside Drops).
        guard let (img, hits) = lastFrame else { Debug.log("no screen read yet — tap skipped"); return false }
        if let why = SpendGuard.blockReason(tap: hit, hits: hits, image: img, allowCoins: mode == .drops) {
            spendBlocked(why, hit: hit)
            return false
        }
        lastTapAt = Date(); tapKey = lastQuickKey
        // Learning: a button that didn't respond a moment ago is tapped a little higher or lower this time,
        // and a position that worked before is remembered (Settings → Advanced can forget them).
        let label = squash(hit.text)
        var nudge = 0
        if (2...24).contains(label.count) {
            nudge = tapFixes[label] ?? 0
            if let m = pressMisses[label], Date().timeIntervalSince(m.at) < 20 {
                nudge = (nudge + m.count) % Engine.tapNudges.count
            }
            pendingPress = (label, lastQuickKey, Date(), nudge)
        }
        let f = win.frame  // global points, top-left origin (same space as CGEvent)
        // Safe zone: anything in the bottom ~6% can hit the home bar and close Soundmap.
        let y = min(max(hit.box.midY + Engine.tapNudges[nudge] * (hit.box.midY > 0.1 ? 1 : 0), 0.065), 0.92)
        if y != hit.box.midY && hit.box.midY < 0.065 { Debug.log("tap raised from y=\(String(format: "%.3f", hit.box.midY)) to the safe zone") }
        let p = CGPoint(x: f.minX + min(max(hit.box.midX, 0.04), 0.96) * f.width, y: f.minY + (1 - y) * f.height)
        guard let pid = win.owningApplication?.processID else { return false }
        if let t = bgTarget(win) {
            await waitForTypingPause()
            await BackgroundInput.click(t, at: p, hold: clickSpeed.hold); return true
        }
        _ = pid
        await borrowInput(win)
        guard running || !shareMouse else { return false }
        if let app = NSRunningApplication(processIdentifier: pid), !app.isActive {
            app.activate()
            try? await Task.sleep(for: .milliseconds(150))
        }
        await quickClick(at: p, clickSpeed)
        giveBack()
        return true
    }

    private var lastPopupAt = Date.distantPast
    private var networkErrors: [Date] = []
    @Published var popupsHandled = 0
    /// After an error the bot waits before acting again; this says until when and why.
    @Published var waitUntil: Date?
    @Published var waitReason = ""

    /// Handles a popup the bot recognises. True when one was on screen (pressed, or waiting on it).
    func handlePopup(_ hits: [TextHit], _ img: CGImage?, _ win: SCWindow) async -> Bool {
        guard let d = PopupKnowledge.read(hits, image: img) else { return false }
        let now = Date()
        if now.timeIntervalSince(lastPopupAt) < 1.5 { return true }       // give the last press time to work
        lastPopupAt = now
        unknownSince = nil
        guard let b = d.button else {
            switch d.kind {
            case .update where d.hasButtons, .signIn where d.hasButtons, .maintenance where d.hasButtons:
                // Only the user can deal with these: hold the run instead of guessing.
                if !paused {
                    note("⚠︎ Soundmap is showing a \(d.kind.rawValue): “\(d.message)” — pausing until you deal with it")
                    notify(.stopped, "Soundmap needs you", d.message)
                    snapshot("popup-\(d.kind)")
                    togglePause()
                }
                return true
            default:
                return false
            }
        }
        popupsHandled += 1
        note("⚠︎ Soundmap showed a \(d.kind.rawValue): “\(d.message)” — pressing \(b.text)")
        await press(b, in: win)
        // Patience afterwards: errors mean the game (or its server) needs a moment.
        switch d.kind {
        case .network:
            networkErrors = networkErrors.filter { now.timeIntervalSince($0) < 300 } + [now]
            let n = networkErrors.count
            if n >= 8 {
                note("⚠︎ \(n) connection errors in 5 minutes — pausing. Check your connection, then resume.")
                notify(.stopped, "Soundmap keeps losing its connection", "Paused after \(n) network errors in 5 minutes.")
                networkErrors = []
                togglePause()
            } else {
                let wait = [3.0, 8, 20, 45, 90, 120, 120][min(n - 1, 6)]
                holdOff(wait, "Waiting \(Int(wait)) s for the connection (error \(n) in 5 min)…")
            }
        case .maintenance: holdOff(120, "Soundmap is under maintenance — trying again in 2 min…")
        case .issue, .notEnough: holdOff(2, "Letting the game recover from an error…")
        default: break
        }
        return true
    }

    /// Did the last button press do anything? Once the game has had time to react: if the screen changed, the
    /// position worked (remember it if it took a nudge); if not, count a miss so the next press is nudged.
    func reviewLastPress(_ key: String, _ now: Date) {
        guard let p = pendingPress, now.timeIntervalSince(p.at) >= speed.reactWait + 0.5 else { return }
        pendingPress = nil
        if key != p.key {
            let hadMisses = pressMisses[p.label] != nil
            pressMisses[p.label] = nil
            if hadMisses && p.nudge != (tapFixes[p.label] ?? 0) {
                tapFixes[p.label] = p.nudge == 0 ? nil : p.nudge
                tapsLearnedThisRun += 1
                let d = Engine.tapNudges[p.nudge]
                note("🧠 Learned: “\(p.label)” responds when tapped \(d == 0 ? "in the middle" : d < 0 ? "a little lower" : "a little higher") — remembered for next time")
            }
        } else {
            let m = pressMisses[p.label]
            let count = (m.map { now.timeIntervalSince($0.at) < 20 ? $0.count : 0 } ?? 0) + 1
            pressMisses[p.label] = (count, now)
            // A remembered position that keeps missing is forgotten.
            if count >= 3, tapFixes[p.label] != nil { tapFixes[p.label] = nil; Debug.log("forgot the learned position for \(p.label)") }
        }
    }

    // MARK: Update check

    static let releasesAPI = URL(string: "https://api.github.com/repos/ZephyrPotts/soundmap-stat-tools/releases/latest")!
    static let releasesPage = URL(string: "https://github.com/ZephyrPotts/soundmap-stat-tools/releases/latest")!

    /// Asks GitHub for the latest release (no personal information is sent). Automatic checks run at most every 6 hours.
    func checkForUpdate(manual: Bool = false) async {
        guard manual || checkUpdates else { return }
        let last = Store.dbl("lastUpdateCheck", 0)
        if !manual && Date().timeIntervalSince1970 - last < 6 * 3600 {
            if let v = Store.d.string(forKey: "latestVersion"), Engine.isNewer(v, than: Engine.appVersion) {
                updateAvailable = UpdateInfo(version: v, url: URL(string: Store.str("latestURL", "")) ?? Engine.releasesPage,
                                             zip: URL(string: Store.str("latestZip", "")))
            }
            return
        }
        if manual { updateStatus = "Checking…" }
        var req = URLRequest(url: Engine.releasesAPI, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("SoundmapStatTools", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            if manual { updateStatus = "Couldn't reach GitHub. Try again later." }
            return
        }
        let v = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let url = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? Engine.releasesPage
        Store.set(Date().timeIntervalSince1970, "lastUpdateCheck"); Store.set(v, "latestVersion"); Store.set(url.absoluteString, "latestURL")
        // The release's .zip, for one-click install.
        let zip = (json["assets"] as? [[String: Any]])?.compactMap { $0["browser_download_url"] as? String }
            .first { $0.hasSuffix(".zip") }.flatMap(URL.init(string:))
        Store.set(zip?.absoluteString ?? "", "latestZip")
        if Engine.isNewer(v, than: Engine.appVersion) {
            if updateAvailable?.version != v { note("Version \(v) is available on GitHub.") }
            updateAvailable = UpdateInfo(version: v, url: url, zip: zip)
            updateStatus = "Version \(v) is available."
        } else {
            updateAvailable = nil
            updateStatus = "You have the latest version (\(Engine.appVersion))."
        }
    }

    static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // MARK: History, run summaries and schedule

    var lifeCounters: [Int] { [lifeQuests, lifeMerged, lifeTrades, lifeOffers, lifeRerolls, lifeSold] }

    /// Keeps today's start/end lifetime totals so the History chart can show per-day numbers.
    func recordDay() {
        let key = DayStats.key(Date()), cur = lifeCounters
        if var d = days[key] {
            guard d.end != cur else { return }
            d.end = cur; days[key] = d
        } else {
            let prev = days.keys.filter { $0 < key }.max().flatMap { days[$0]?.end } ?? cur
            days[key] = DayStat(start: prev.count == cur.count ? prev : cur, end: cur)
        }
        DayStats.save(days)
    }

    func summarizeRun(_ why: String) {
        guard let started = runStartedAt else { return }
        let r = RunSummary(start: started, end: Date(), mode: mode.rawValue, quests: questsDone, merged: songsMerged,
                           trades: tradesDone, offers: offersPosted, rerolls: rerollsDone, sold: soldCount, soldCoins: soldCoins,
                           spent: spent, shinies: shiniesThisRun, popups: popupsHandled, tapFixes: tapsLearnedThisRun, why: why,
                           pulls: mode == .drops ? drops - dropsAtStart : nil,
                           misreads: healthMisreads, unknown: healthUnknown, refused: healthRefused, recovered: healthRecovered)
        recordDay()
        guard r.duration >= 30 else { return }
        Runs.append(r); runs.append(r)
        if runs.count > 200 { runs.removeFirst(runs.count - 200) }
        note("Run summary: \(r.line)")
    }

    /// Start or stop at the hours set in Settings → Quests → Schedule (checked every couple of seconds).
    func scheduleTick() {
        let now = Date(), cal = Calendar.current
        let h = cal.component(.hour, from: now), m = cal.component(.minute, from: now)
        let day = DayStats.key(now)
        func once(_ tag: String, _ act: () -> Void) {
            let k = "\(day)-\(tag)"
            guard lastScheduleAction != k else { return }
            lastScheduleAction = k; Store.set(k, "lastScheduleAction"); act()
        }
        if startAtOn, !running, h == startAtHour, m < 10, screenOK, axOK {
            once("start\(h)") {
                if let m = Mode(rawValue: scheduleMode.capitalized) { mode = m }
                note("Schedule: starting \(mode.rawValue.lowercased()) at \(hourText(h))"); start()
            }
        }
        // Double XP ended: say what it earned, and switch back if the bot switched modes for it.
        let dbl = XPTracker.shared.doubleActive
        if doubleWasOn && !dbl {
            note("✴️ Double XP is over — +\(XPTracker.shared.eventXP.formatted()) XP counted during the event")
            if let back = modeBeforeDoubleXP {
                modeBeforeDoubleXP = nil
                if running && mode != back { stop("Double XP over: switching back to \(back.rawValue)."); mode = back; start() }
            }
        }
        doubleWasOn = dbl
        if stopAtOn, running, h == stopAtHour, m < 10 {
            once("stop\(h)") { stop("Schedule: stopped at \(hourText(h)).") }
        }
    }

    func hourText(_ h: Int) -> String {
        var c = DateComponents(); c.hour = h; c.minute = 0
        return Calendar.current.date(from: c).map { $0.formatted(date: .omitted, time: .shortened) } ?? "\(h):00"
    }

    private func holdOff(_ seconds: Double, _ why: String) {
        waitUntil = Date().addingTimeInterval(seconds); waitReason = why
        if seconds >= 8 { note(why) }
    }

    /// True while the bot is waiting after an error (it shows why instead of acting).
    func holdingOff(_ now: Date) -> Bool {
        guard let w = waitUntil else { return false }
        if now >= w { waitUntil = nil; waitReason = ""; return false }
        questStatus = waitReason
        return true
    }

    private var lastCaptureErrorAt = Date.distantPast
    /// Capturing the game window failed. A missing permission ends the run; anything else is logged once in a while.
    func captureFailed(_ error: Error) {
        let msg = error.localizedDescription
        if msg.lowercased().contains("tcc") || msg.lowercased().contains("declined") {
            refreshPermissions()
            stop("Screen Recording isn't allowed for Soundmap Stat Tools any more — allow it again (see the banner), then press Start.")
            return
        }
        if Date().timeIntervalSince(lastCaptureErrorAt) > 10 { lastCaptureErrorAt = Date(); note("Error: \(msg)") }
    }

    /// Called when a button needed a retry: background clicks may not be reaching the game.
    private func retried(_ tries: Int) {
        if backgroundClicks && !bgFailed && tries >= 2 {
            bgFailed = true
            note("⚠︎ Background clicks aren't reaching Soundmap — switching to normal clicks for this run.")
        }
    }

    /// Try to close a popup we decided not to pay for.
    func dismiss(_ win: SCWindow) {
        guard let pid = win.owningApplication?.processID else { return }
        for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.postToPid(pid) }
    }

    // MARK: Test scan

    func testScan() {
        Task {
            do {
                guard let (win, img) = try await grab() else { note("No visible “\(targetApp)” window found."); return }
                let t0 = Date()
                let quick = await read(img, accurate: false)
                let t1 = Date()
                let s = await read(img, accurate: true)
                let t2 = Date()
                updateTopBar(s)
                if let b = s.balance { balance = b }
                note("Window: \(win.owningApplication?.applicationName ?? "?") \(Int(win.frame.width))×\(Int(win.frame.height)) · fast read \(Int(t1.timeIntervalSince(t0) * 1000)) ms, accurate \(Int(t2.timeIntervalSince(t1) * 1000)) ms")
                note("Coins \(s.balance.map(fmt) ?? "—") · Diamonds \(s.diamonds.map(fmt) ?? "—") · Hourglass \(s.cooldown.map(String.init) ?? "—")")
                if let o = s.openButton {
                    note("Drop: “\(o.text)” cost \(s.openCost.map(fmt) ?? "?") · \(s.rarity ?? "?") · \(s.genre ?? "?") → \(skipReason(s) ?? "would open")")
                } else if s.rarity != nil {
                    note("Card: \(s.title ?? "?") — \(s.artist ?? "?") [\(s.rarity ?? "?") · \(s.genre ?? "?")], sell \(s.sellValue.map(fmt) ?? "?")")
                }
                if quick.openButton == nil && quick.collectButton == nil && s.openButton == nil && s.collectButton == nil {
                    note("No drop buttons on screen.")
                }
            } catch { note("Error: \(error.localizedDescription)") }
        }
    }

    // MARK: Decisions

    /// Why we shouldn't pay for this drop (nil = open it).
    func skipReason(_ s: Screen) -> String? {
        guard let cost = s.openCost else { return "couldn't read the price" }
        if cost > maxCost { return "costs more than \(fmt(maxCost))" }
        if let r = s.rarity {
            if skipRarities.contains(r) { return "\(r) is switched off" }
            if lossLimitOn, !isKept(r), let exp = expectedSell(r), cost - exp > maxLoss {
                return "\(r) usually sells for \(fmt(exp)), losing \(fmt(cost - exp))"
            }
        } else if !openUnreadable { return "couldn't read the rarity" }
        if let g = s.genre, skipGenres.contains(g) { return "\(g) is switched off" }
        return nil
    }

    // MARK: Sequence

    private func tick() async {
        let grabbed: (SCWindow, CGImage)?
        do { grabbed = try await grab() } catch { captureFailed(error); return }
        guard let (win, firstImg) = grabbed else { phase = .searching; return }
        var img = firstImg

        // Cheap fast read every tick; accurate read only when we need to decide something.
        let quick = await read(img, accurate: false)
        var s = quick
        let needsDetail: Bool
        switch phase {
        case .searching:
            needsDetail = quick.openButton != nil || quick.collectButton != nil || Date().timeIntervalSince(lastDetailRead) > 10
        case .opening:
            needsDetail = quick.collectButton != nil
        default:
            needsDetail = false
        }
        if needsDetail {
            if quick.collectButton != nil {
                // The card is still animating in when Collect first shows: wait, then read a fresh frame.
                try? await Task.sleep(for: .milliseconds(800))
                if let again = try? await grab() { img = again.1 }
            }
            s = await read(img, accurate: true)
            lastFrame = (img, s.hits)
            FramePixelCache.drop(); Blackbox.add(img, s.hits)
            if s.collectButton != nil && (s.rarity == nil || s.title == nil) && EventScreen.read(s.hits) == nil { snapshot("card-unreadable") }
            lastDetailRead = Date()
            updateTopBar(s)
            // A balance that jumps far from the last one is usually a misread (2,409,552 read as "20" stopped a run):
            // it's only believed once a second read agrees.
            var readBalance = s.balance
            if let b0 = s.balance, let old = balance {
                let fell = old - b0, rose = b0 - old
                if fell > max(1000, 3 * (pendingPrice ?? 100)) || rose > max(5000, old / 2) {
                    if let sus = balanceSuspect, abs(sus - b0) <= max(5, b0 / 50) { balanceSuspect = nil }
                    else { balanceSuspect = b0; healthMisreads += 1; Debug.log("balance read \(b0) looks wrong (was \(old)) — waiting for a second read"); readBalance = nil }
                } else { balanceSuspect = nil }
            }
            if let b = readBalance {
                if startBalance == nil { startBalance = b; note("Starting balance: \(fmt(b)) coins") }
                if let before = balanceBeforeOpen, case .searching = phase, b != before {
                    let actual = before - b + pendingSale
                    if let p = pendingPrice, p != actual {
                        if actual < 0 || actual > p * 3 {
                            // Coins came in from elsewhere (an event prize, a sale) or the number was misread: not a price.
                            Debug.log("balance change \(actual) doesn't fit a \(p)-coin drop — not counted")
                        } else {
                            note("⚠︎ Balance says that drop cost \(fmt(actual)), button said \(fmt(p))")
                            // Count what was really paid, so the budget stays right.
                            if actual > p { spent += actual - p; lifeSpent += actual - p }
                        }
                    }
                    balanceBeforeOpen = nil; pendingPrice = nil; pendingSale = 0
                }
                balance = b
            }
            // Fast read can be fooled; trust the accurate one for buttons.
            if s.openButton == nil && s.collectButton == nil && phase == .searching { return }
        }

        let now = Date()
        if await handlePopup(s.hits, img, win) { return }
        if await watchDoubleXP(s.hits, win) { return }
        if await eventRewardTick(s.hits, img, win) { return }
        if holdingOff(now) { return }
        switch phase {

        case .searching:
            if s.collectButton != nil { await handleCard(s, win); return }   // card already up
            // Stop rules (pulls, cooldown, time) — only between drops, never while a paid card may still be coming.
            if now >= holdOpenUntil, let why = dropStopReason(now) { stop(why); return }
            guard s.openButton != nil, needsDetail else { skipSignature = nil; return }
            let o = s.openButton!
            if let reason = skipReason(s) {
                let sig = "\(s.openCost ?? -1)|\(s.rarity ?? "?")|\(s.genre ?? "?")"
                if sig != skipSignature {
                    skipSignature = sig
                    skipped += 1; lifeSkipped += 1
                    note("Skipping drop (\(s.rarity ?? "?") · \(s.genre ?? "?") · \(s.openCost.map(fmt) ?? "?")): \(reason)")
                    dismiss(win)
                }
                return
            }
            skipSignature = nil
            let cost = s.openCost ?? 0
            if budget > 0, spent + cost > budget { stop("Budget reached: spent \(fmt(spent)) of \(fmt(budget))."); return }
            if keepCoins > 0, let b = balance, b - cost < keepCoins {
                stop("Keeping at least \(fmt(keepCoins)) coins: \(fmt(b)) left, this drop costs \(fmt(cost))."); return
            }
            if let b = balance, b < cost { stop("Not enough coins (\(fmt(b)) < \(fmt(cost)))."); return }
            guard now >= holdOpenUntil else { return }   // a paid drop's card may still be coming
            balanceBeforeOpen = balance
            dropOpenedAt = Date()
            pendingPrice = cost
            openCharged = false
            cycleStart = now
            await press(o, in: win)
            note("Opening \(s.rarity ?? "?") · \(s.genre ?? "?") drop for \(fmt(cost)) coins…")
            phase = .opening(since: now, tries: 1)

        case .opening(let since, let tries):
            if s.collectButton != nil && needsDetail {
                spent += pendingPrice ?? 0
                lifeSpent += pendingPrice ?? 0
                await handleCard(s, win); return
            }
            let waited = now.timeIntervalSince(since)
            // Soundmap takes the coins the moment Open is tapped, but the card can take 2–5 s to appear and the
            // Open screen stays up meanwhile. Tapping again then buys a second drop, so only tap again when the
            // balance shows the first tap didn't go through.
            if let o = s.openButton, waited > 2.5, !openCharged {
                let fresh = await read(img, accurate: true)
                guard let b = fresh.balance, let before = balanceBeforeOpen else {
                    if waited > 8 { note("No card appeared and the balance couldn't be read — not tapping Open again."); holdOpenUntil = now.addingTimeInterval(8); phase = .searching }
                    return
                }
                if b < before { openCharged = true; return }        // paid: the card is on its way
                guard b == before else { return }                    // misread: never risk paying twice
                if tries >= 3 { note("Open didn't respond after 3 tries — back to searching."); phase = .searching; return }
                retried(tries)
                await press(o, in: win)
                phase = .opening(since: now, tries: tries + 1)
            } else if waited > (openCharged ? 12 : 8) {
                note(openCharged ? "Paid for the drop but no card appeared yet — waiting before opening another." : "No card appeared — back to searching.")
                if openCharged { holdOpenUntil = now.addingTimeInterval(8) }
                phase = .searching
            }

        case .collecting(let since, let tries), .selling(let since, let tries):
            let isSell: Bool = { if case .selling = phase { return true } else { return false } }()
            // A "Sell?" confirmation popup, if the game shows one.
            if isSell, let confirm = s.hits.first(where: { ["sell", "confirm", "yes", "ok"].contains($0.low) }) {
                await press(confirm, in: win); return
            }
            let target = isSell ? s.sellButton : s.collectButton
            if let t = target {
                guard now.timeIntervalSince(since) > 1.2 else { return }
                if tries >= 3 { note("\(isSell ? "Sell" : "Collect") didn't respond after 3 tries — back to searching."); phase = .searching; return }
                retried(tries)
                await press(t, in: win)
                phase = isSell ? .selling(since: now, tries: tries + 1) : .collecting(since: now, tries: tries + 1)
            } else if s.collectButton == nil {
                if let c = cycleStart {
                    cycleTimes.append(now.timeIntervalSince(c))
                    if cycleTimes.count > 30 { cycleTimes.removeFirst() }
                    cycleStart = nil
                }
                phase = .searching
                if let why = dropStopReason(now) { stop(why) }
            }
        }
    }

    /// A new card is showing: record it, then sell or collect it.
    /// True the first time the bot sees a song by this artist (checked against every song it has recorded).
    func isNewArtist(_ artist: String?) -> Bool {
        guard let a = artist.map(squash), !a.isEmpty else { return false }
        if knownArtists == nil { knownArtists = Set(knownSongs.compactMap { $0.split(separator: "|", omittingEmptySubsequences: false).last.map(String.init) }) }
        return knownArtists!.insert(a).inserted
    }

    private func handleCard(_ s: Screen, _ win: SCWindow) async {
        // An event prize song wasn't paid for: it's not a drop pull.
        if !noteEventSong(s, lastFrame?.0) { drops += 1; lifePulls += 1 }
        let newArtist = isNewArtist(s.artist)
        let r = s.rarity ?? "Unknown"
        let g = s.genre ?? "Unknown"
        rarityCounts[r, default: 0] += 1
        genreCounts[g, default: 0] += 1
        if sinceEpic >= 0 { sinceEpic += 1 }
        if sinceLyric >= 0 { sinceLyric += 1 }
        if r == "Epic" { sinceEpic = 0 }
        if r == "Lyrics" { sinceLyric = 0 }

        let key = songKey(s.title, s.artist)
        let isDupe = key.map { knownSongs.contains($0) } ?? false
        if let key { knownSongs.insert(key) }
        if isDupe { dupes += 1 }
        if isKept(r) { notify(.rare, "★ \(r) pulled!", "\(s.title ?? "?") — \(s.artist ?? "?")") }

        var kept = isKept(r)
        if let img = lastFrame?.0, let chip = s.rarityHit {
            let sc = shinyCheck(chip, in: img)
            if sc == .shiny {
                rememberShiny(s.title, artist: s.artist, where: "drop")
                notify(.rare, "✨ Shiny pulled!", "\(s.title ?? "?") — \(s.artist ?? "?")")
            }
            if sc == .unsure { noteMaybeShiny(s.title, artist: s.artist) }
            if sc != .normal { kept = true }
        }
        if isShinyKnown(s.title, artist: s.artist) { kept = true }
        let pulledShiny = isShinyKnown(s.title, artist: s.artist) && !isMaybeShiny(s.title, artist: s.artist)
        if let img = lastFrame?.0 { addToShowcase(img, s, source: "Drop") }
        let name = "\(kept ? "★ " : "")\(s.title ?? "?") — \(s.artist ?? "?") [\(r) · \(g)]"

        // Never sell kept rarities. Otherwise sell during a cooldown, duplicates, and cards worth enough.
        var sellReason: String?
        if !kept {
            if sellDuringCooldown && onCooldown { sellReason = "cooldown" }
            else if sellDuplicates && isDupe { sellReason = "duplicate" }
            else if autoSell, let v = s.sellValue, v >= sellAt { sellReason = "worth ≥ \(fmt(sellAt))" }
        }

        var action = "collected"
        if let why = sellReason, let sb = s.sellButton {
            let v = s.sellValue ?? 0
            soldCount += 1; soldCoins += v; pendingSale += v
            lifeSold += 1; lifeSoldCoins += v
            if v > bestSale { bestSale = v; bestSaleName = "\(s.title ?? "?") — \(s.artist ?? "?")" }
            note("Selling \(name) for \(fmt(v)) (\(why))")
            action = "sold"
            await press(sb, in: win)
            phase = .selling(since: Date(), tries: 1)
        } else if let c = s.collectButton {
            note("Collecting \(name)\(isDupe ? " (duplicate)" : "")")
            await press(c, in: win)
            phase = .collecting(since: Date(), tries: 1)
        }

        // XP: songs count when collected from a drop (Soundmap's rule), plus a new artist seen.
        if action == "collected" { XPTracker.shared.add(XP.song(r, shiny: pulledShiny), "Drops", "\(pulledShiny ? "Shiny " : "")\(r) song") }
        if newArtist { XPTracker.shared.add(XP.newArtist, "Drops", "New artist: \(s.artist ?? "?")") }
        let p = Pull(t: Date().timeIntervalSince1970, cost: pendingPrice ?? 0, rarity: r, genre: g,
                     title: s.title ?? "", artist: s.artist ?? "", sell: s.sellValue, action: action)
        history.append(p)
        History.append(p)
    }
}
