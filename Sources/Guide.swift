// Soundmap Stat Tools — Guide.swift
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

// MARK: - Guide (how the game works and how the bot handles it)

struct GuideSection: Identifiable {
    let id = UUID()
    let title: String
    let icon: String
    let color: Color
    let items: [(String, String)]
}

let soundmapGuide: [GuideSection] = [
    GuideSection(title: "Getting started", icon: "play.circle.fill", color: .green, items: [
        ("Setup", "Open Soundmap through iPhone Mirroring and keep its window visible. In Settings → Game window, choose iPhone Mirroring."),
        ("Permissions", "Soundmap Stat Tools needs Screen Recording and Accessibility. If the banner appears, grant both and relaunch."),
        ("Starting", "Choose a mode and press Start. You can start from the map, the quest list or any quest page — the bot works out where it is."),
        ("Stopping and pausing", "Press Stop or Esc anywhere to end a run, or Pause (⌘9) to hold it where it is and carry on later. Change the shortcuts in Settings → Shortcuts. Settings can be changed while it runs."),
    ]),
    GuideSection(title: "Modes", icon: "switch.2", color: .blue, items: [
        ("Quests", "Claims finished quests, completes merge quests, checks the inbox for trades and posts offers on a schedule."),
        ("Drops", "Opens map drops that pass your price, rarity and genre filters, then collects or sells the card."),
    ]),
    GuideSection(title: "The quest list", icon: "list.clipboard.fill", color: .purple, items: [
        ("Card layout", "Each card shows the artist, the quest (one or two lines) and a progress line such as “2 more songs to silver”, “10 more radiants to radiant”, “Acquire shiny, epics or radiants” or “More levels soon”. The bot reads cards by this layout, so any wording or symbol works."),
        ("Merge quests", "“Merge 5 Rock songs that start with letter M”. The bot opens them, adds the listed songs with +, checks the count and merges."),
        ("Trade quests", "“Trade with 4 people whose username starts with \"x\"”. They progress as you trade; the bot claims them when finished."),
        ("Acquire quests", "“Acquire shiny, epics or radiants”. They have no › arrow and can't be opened; they complete as you pull Shiny, Epic or Radiant songs. Claimed when they show ✓."),
        ("Finished quests", "A green ✓ on the right of a card. The bot claims every ✓ it comes across while working through the quests one by one."),
        ("Undoable quests", "A quest with no matching songs isn't opened again until a new song arrives (quest reward, trade or drop), or after 15 minutes."),
        ("Artist tiers", "Bronze 5 songs, Silver 20, Gold 50, Platinum is the full catalog, then Diamond, Legendary, VIP, Shiny and Radiant need shinies on top. Quests come from your Fav Artists."),
        ("Trader+", "With Trader+ on, every quest (Acquire quests included) is re-rolled until it becomes “Trade with” your chosen number of people or fewer, open to any username. Re-rolls run in a fast loop, tapping Re-roll on Soundmap's “unlimited quest re-rolls” popup each time. The inbox and market offers follow only your Dashboard controls. Without Trader+ the game allows 5 free re-rolls a day, and the bot never uses them."),
        ("Reward pictures", "A picture of every quest reward is kept on the Dashboard until the app quits."),
        ("Skipped", "Only the two special quests at the top: Radiant Artist Quest and Weekly Shiny Quest."),
        ("Hidden rows", "Rows behind the floating “Add a new quest” button are ignored until scrolled into view."),
    ]),
    GuideSection(title: "Quest pages", icon: "doc.text.fill", color: .indigo, items: [
        ("Merge page", "Title, rarity/genre chips, the dashed box of selected songs, then Filters and the songs you can add (with +). Songs in the box show an X and are never touched."),
        ("No songs", "“No songs to merge” below Filters means you don't have enough matching songs; the quest is skipped and re-checked later."),
        ("Unlocking", "“You can unlock now!” with Open appears at the bottom when a quest is ready. The bot waits up to 4 s for it to load."),
        ("Bottom bar", "The artist bar at the bottom can show a Re-roll button. It is never pressed unless Trader+ is on."),
        ("Merge popup", "“Are you sure you want to merge these N songs?” — Let's Go! is pressed only if N matches the quest."),
        ("Rewards", "After unlocking: an “Open drop” chest, a “Lucky quest! Here's a gem” screen (Continue), or a song card (Collect)."),
    ]),
    GuideSection(title: "Rarities and variants", icon: "sparkles", color: .pink, items: [
        ("How to read a chip", "Every song shows a small capsule (chip) with an icon and its rarity in that rarity's colour. The chip is the only reliable way to tell variants apart; album art and titles are not."),
        ("Common", "Green chip with a green gem. Plain, no glow. The bot merges, posts and sells these."),
        ("Uncommon", "Purple chip with a purple gem. Plain, no glow. Merged, posted and sold like Commons."),
        ("Rare", "Orange chip reading RARE. Merged when a quest asks for it; never posted by default."),
        ("Shiny", "Any rarity whose chip has a soft glow in its own colour around it — e.g. a green Common chip with a green halo (like Marilyn Monroe's). A shiny is a special copy of the song, worth far more than the plain one. The filter list also has a separate white “Shiny” label."),
        ("How the bot spots a shiny", "It measures the halo just outside the chip and compares it to the chip's own colour: plain chips score 0, shinies about 0.4. Clear shinies are protected; anything in between counts as unsure and is left alone."),
        ("Shiny rules", "A shiny is never traded away, merged, posted on the market or sold — not by quests, cooldown selling, duplicates, auto-sell or the collection sell. Offers that would take one of your shinies are refused; offers where the bot can't tell are left for you. Receiving a shiny in a trade is fine."),
        ("Shiny memory", "Once a song is seen as shiny, its title is remembered for as long as the app is open, so it stays protected even on screens where the glow can't be seen. The Dashboard shows how many are remembered."),
        ("Epic", "Pink and white gradient chip with a white diamond. Never sold or traded by default."),
        ("Radiant", "Iridescent chip with a glowing border, purple and blue. The rarest variant; never touched."),
        ("Moment", "Black chip with a red badge. Never touched."),
        ("Lyrics", "Dark bronze chip with a gold badge. Never touched; starts the Lyrics cooldown."),
        ("Exclusive", "Grey chip with a gold diamond. Never touched."),
        ("Unsure", "If a rarity can't be read, or a shiny glow is borderline, the bot does nothing with that song."),
    ]),
    GuideSection(title: "Selling", icon: "coin", color: .yellow, items: [
        ("Quest rewards", "Always collected and kept. The bot never sells a song it got from a quest."),
        ("Full catalog", "“Error — No track found” means you own the artist's whole catalog. The bot opens the artist page → Your Collection → ⚙ → Select to sell, ticks 2 Commons/Uncommons, sells them and claims again."),
        ("Never sold", "Epic, Radiant, Moment, Lyrics and Exclusive (editable), and every shiny (a chip with a glow around it)."),
    ]),
    GuideSection(title: "Trading", icon: "arrow.left.arrow.right", color: .blue, items: [
        ("Inbox", "Offers read “X requests for a trade and is offering:” or “X wants to trade with you…”, then “You're giving away:”. The bot switches to Active and refreshes before reading."),
        ("Fair trades", "Accepted when you receive at least as many songs, each of equal or higher rarity (e.g. 2 Commons for 1). Tips from them are fine."),
        ("Declined", "Only when both sides are readable and clearly unfair (you'd give more songs, a higher rarity, coins or a never-sell rarity)."),
        ("Steps", "Accept or 🤝, then Confirm. A song card with “Request to trade” is swiped closed."),
    ]),
    GuideSection(title: "Market offers", icon: "tag.fill", color: .orange, items: [
        ("Posting", "Trade tab → New Offer → one Common or Uncommon (+) → Submit Offer. Several per visit, on your schedule."),
        ("Limit", "Stops when “Yours” reaches your limit. Your offers page (Open / Pending / Auctions) is never edited — Remove is never pressed."),
        ("When idle", "Once every quest has been checked, the bot tops up the market about once a minute."),
    ]),
    GuideSection(title: "Popups and recovery", icon: "lifepreserver.fill", color: .red, items: [
        ("OK popups", "“Quest unavailable” (skipped 30 min), “Quest updated” (re-read), “No track found” (sell 2 songs)."),
        ("Error popups", "“Error — Network request failed”, “There was an issue”, “Something went wrong” and similar: the bot reads the message, presses only a button that just closes it (OK, Understood, Close, Try again…), and never one that spends, sells, trades or signs in."),
        ("Connection trouble", "After a network error the bot waits before carrying on: 3 s, then 8, 20, 45, 90 s if errors keep coming. After 8 in 5 minutes it pauses and notifies you."),
        ("Needs you", "An update, sign-in or maintenance popup pauses the run and notifies you instead of guessing."),
        ("Speed", "Dashboard → Speed. Every tap waits for the game to react and for the next screen to finish loading. Patient gives a slow connection more time; Fast is for a quick one."),
        ("Re-roll popup", "“You have 5 free re-rolls” — closed by tapping just outside the box."),
        ("Trader+ re-roll popup", "“You have unlimited quest re-rolls while super trader booster is active” — its green Re-roll button is what re-rolls the quest, so with Trader+ on the bot taps it every time."),
        ("Lost", "On an unknown screen the bot presses OK if offered, otherwise taps the back arrow until it recognises the screen, and saves a snapshot."),
        ("App closed", "If the iPhone home screen appears, it opens Search, types Soundmap and presses Return."),
        ("Phone in use", "“iPhone in Use” — waits and presses Connect."),
        ("Safe zones", "Never taps the bottom 6.5% (home bar) or the top bezel."),
    ]),
    GuideSection(title: "Troubleshooting", icon: "wrench.and.screwdriver.fill", color: .gray, items: [
        ("Activity", "Every action is listed in Activity, with a Problems filter."),
        ("Log file", "Activity → Log file opens the full history."),
        ("Snapshots", "Activity → Snapshots shows screens the bot couldn't handle, with the text it read."),
        ("Version", "The bottom of the sidebar shows the installed version and build time."),
    ]),
]

struct GuidePage: View {
    @State private var query = ""
    var guide: [GuideSection] {
        soundmapGuide + [GuideSection(title: "Every screen the bot knows", icon: "rectangle.stack.fill", color: .gray, items: screenMemory)]
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(guide.filter { sec in query.isEmpty || sec.title.localizedCaseInsensitiveContains(query) || sec.items.contains { ($0.0 + " " + $0.1).localizedCaseInsensitiveContains(query) } }) { sec in
                    Card(title: sec.title, icon: sec.icon, tint: sec.color) {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(sec.items.enumerated()).filter { query.isEmpty || sec.title.localizedCaseInsensitiveContains(query) || ($0.element.0 + " " + $0.element.1).localizedCaseInsensitiveContains(query) }, id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(item.0).font(.callout.weight(.semibold)).frame(width: 130, alignment: .leading)
                                    Text(item.1).font(.callout).subtle().fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search guide")
    }
}

/// Every screen the bot recognises and what it does there (shown in Settings).
let screenMemory: [(String, String)] = [
    ("Map", "Taps Quest (or the Inbox / Trade tab when a check is due)."),
    ("Drop popup “Open for N”", "Drops mode: opens it if the price, rarity and genre pass your filters."),
    ("Song card (Collect)", "A quest reward is always collected. Other cards follow your selling rules (cooldown, duplicates, worth ≥ X). Never sells never-sell rarities."),
    ("Quest list", "Claims any ✓ finished quest it comes across while working down the list; tries merge quests (cheapest first); skips only the two special quests at the top (Radiant Artist Quest, Weekly Shiny Quest); ignores rows behind “Add a new quest”."),
    ("Quest page (merge)", "Adds songs with + below Filters (never removes), taps Open when ready; skips if no songs."),
    ("Quest page (trade)", "Taps Open when “You can unlock now!”; with Trader+ re-rolls to ≤ X people."),
    ("“Merge these N songs?”", "Taps Let's Go! only if N matches the quest. To close it without merging, taps just above the box (over the quest title)."),
    ("“Open drop” reward", "Taps Open drop."),
    ("“Lucky quest! Here's a gem”", "Taps Continue to claim the gem."),
    ("“Quest unavailable” popup", "Presses OK and skips that quest for 30 min."),
    ("“Quest updated” popup", "Presses OK and re-reads the changed quest straight away."),
    ("“Error — No track found”", "Presses OK, then: artist name → Your Collection → ⚙ → Select to sell → ticks 2 Commons/Uncommons (never never-sell or shiny) → Sell selected Songs → Sell (only if the count matches) → back → claims again."),
    ("Artist page", "Only during a sell: scrolls to “Your Collection” and opens it. Never taps Shiny Loot Box or Market."),
    ("Inbox trade offer", "Accepts / confirms fair trades incl. 2-for-1 (🤝, Accept, Confirm); declines only clearly unfair ones it can fully read — never one it can't read."),
    ("Trade market (Yours N)", "On schedule: New Offer → one Common/Uncommon song → Submit Offer, several per visit, up to your “Yours” limit."),
    ("New Offer page", "Waits for your songs to load, adds one song with + (never a shiny, never a never-sell rarity), waits until it shows in the offer, takes out any extra song with its ✕, then taps Submit Offer."),
    ("Error popup (“Network request failed”, “There was an issue”…)", "Presses OK / Understood / Close, then waits longer after each connection error. Update, sign-in and maintenance popups pause the run."),
    ("Add-new-artist page", "Taps the back arrow."),
    ("Shiny song (chip with a glow)", "Remembered for the session; never traded, merged, posted or sold. Unsure glow = left alone."),
    ("“Acquire shiny, epics or radiants” quest", "Can't be opened (no ›); completes passively. Claimed when it shows ✓."),
    ("Inbox offer wording", "“X requests for a trade and is offering:” and “X wants to trade with you…” are both recognised."),
    ("Profile tab", "Nothing to do here — taps Map."),
    ("Re-roll popup (“5 free re-rolls”)", "Taps outside the box to close it — never uses a re-roll."),
    ("Trader+ popup (“unlimited quest re-rolls”)", "With Trader+ on: taps its green Re-roll button (that's what re-rolls the quest). Off: closes it."),
    ("iPhone home screen", "Soundmap was closed: opens Search, types Soundmap, presses Return."),
    ("Spin the wheel", "Left for you to spin or close. The bot waits and sends a notification."),
    ("Event banner on the map", "e.g. “50% Trade Boost, 05:43:36 left” — shown under Next up on the Dashboard."),
    ("Fav Artists page", "Taps the back arrow."),
    ("Offer to someone else's listing (“X is offering”)", "Taps the back arrow — never changed."),
    ("Song card “Request to trade”", "Swipes it down to close."),
    ("“iPhone in Use” (Mirroring paused)", "Waits and presses Connect every 15 s."),
    ("Your offers (Open / Pending)", "Taps the back arrow — never Remove."),
]

/// Simple wrapping row of views.
struct FlowChips<V: View>: View {
    let items: [String]
    @ViewBuilder let content: (String) -> V
    var body: some View {
        FlowLayout(spacing: 6) { ForEach(items, id: \.self) { content($0) } }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW { y += row + spacing; x = 0; row = 0 }
            x += sz.width + spacing; row = max(row, sz.height); widest = max(widest, x)
        }
        return CGSize(width: min(maxW, widest), height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing; row = max(row, sz.height)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        if Store.bool("notifyOn", true) { Notify.requestPermission() }
        Backup.autoIfUpdated()
        Housekeeping.runInBackground()
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}
