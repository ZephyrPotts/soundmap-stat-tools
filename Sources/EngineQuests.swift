// Soundmap Stat Tools — EngineQuests.swift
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

// MARK: - Quests & trades cycle

enum Mode: String, CaseIterable { case drops = "Drops", quests = "Quests" }

enum Goal { case quests, inbox, market }

enum QPhase: Equatable {
    case navigate                                // get to the quest list and pick a quest
    case filling(taps: Int, scrolls: Int)        // adding songs on a quest page
    case confirming(since: Date)                 // tapped Open, waiting for "Are you sure…"
    case afterMerge(since: Date)                 // tapped Let's Go, waiting to come back
    case roundWait(until: Date)                  // every quest checked, nothing doable yet
}

extension Engine {
    func questTick() async {
        let grabbed: (SCWindow, CGImage)?
        do { grabbed = try await grab() } catch { captureFailed(error); return }
        guard let (win, img) = grabbed else { questStatus = "Soundmap window not found"; return }
        let cats = self.cats
        let now = Date()
        // Cheap check first (~10 ms): has the screen stopped moving? Only then do the accurate read.
        let quick = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img, fast: true)) ?? [] }.value
        let quickKey = quick.map { "\(squash($0.text).prefix(14))@\(Int($0.box.midY * 150))" }.joined(separator: "|")
        if quickKey != lastQuickKey {
            lastQuickKey = quickKey; keyChangedAt = now
            if unstableSince == nil { unstableSince = now }
        }
        reviewLastPress(quickKey, now)
        // Patience: after a tap, give the game time to react, then let the new screen finish loading.
        let sinceTap = now.timeIntervalSince(lastTapAt)
        if sinceTap < speed.afterTap { return }
        if quickKey == tapKey && sinceTap < speed.reactWait { return }            // the game hasn't reacted yet
        if now.timeIntervalSince(keyChangedAt) < speed.still,
           now.timeIntervalSince(unstableSince ?? now) < 2.5 { return }            // still loading (a screen that never stops moving gets through after 2.5 s)
        let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img)) ?? [] }.value
        lastFrame = (img, hits)
        FramePixelCache.drop()
        Blackbox.add(img, hits)

        unstableSince = nil

        if await handlePopup(hits, img, win) { return }
        if await watchDoubleXP(hits, win) { return }
        if await eventRewardTick(hits, img, win) { return }
        // "Are you sure to quicksell this song for coins?" (No / Yes) after pressing "Sell for" on a reward card.
        // The game splits the question over two lines, so any line mentioning quicksell / want to sell counts.
        if sellJob == nil, hits.contains(where: { $0.low.contains("quicksell") || $0.low.contains("quick sell")
                                               || $0.low.contains("want to sell") || $0.low.contains("sell this") }) {
            unknownSince = nil
            let yes = hits.first(where: { ["yes", "sell", "confirm"].contains($0.low) && $0.box.midY < 0.8 && $0.box.midY > 0.1 })
            let no = hits.first(where: { ["no", "cancel"].contains($0.low) && $0.box.midY < 0.8 && $0.box.midY > 0.1 })
            let sale = pendingRewardSale
            // Last look before it's final: the song must not be a shiny we know of, and the bot must have asked to sell it.
            let known = sale.map { isShinyKnown($0.title, artist: $0.artist) } ?? true
            if let b = yes, let sale, now.timeIntervalSince(rewardSellAt) < 15, !known {
                pendingRewardSale = nil; rewardSellAt = .distantPast
                note("Confirming the quicksell of \(sale.title ?? "?") — \(sale.artist ?? "?") [\(sale.rarity ?? "?")] for \(fmt(sale.coins)) coins")
                if await press(b, in: win) {
                    soldCount += 1; soldCoins += sale.coins; lifeSold += 1; lifeSoldCoins += sale.coins
                    ArtistBook.shared.rewardSold(sale.artist ?? "")
                    QuestLog.add(["event": "reward-sold", "artist": sale.artist ?? "", "title": sale.title ?? "",
                                  "rarity": sale.rarity ?? "", "coins": sale.coins])
                }
                await settle(); return
            }
            if let b = no {
                note(known && sale != nil ? "⚠︎ That song is a known shiny — not quickselling it" : "Closing a quicksell popup the bot didn't ask for")
                pendingRewardSale = nil; rewardSellAt = .distantPast
                await press(b, in: win); await settle(); return
            }
            return
        }
        if pendingRewardSale != nil, now.timeIntervalSince(rewardSellAt) > 15 { pendingRewardSale = nil }
        if holdingOff(now) { return }

        var moved: Bool?
        if let sc = scrollCheck { moved = checkScroll(before: sc, after: hits); scrollCheck = nil }

        // A song card (merge reward or a song received in a trade): always collect it, then carry on.
        if hits.contains(where: { $0.low == "collect" }) {
            let ol = openLabel, cl = collectLabel
            let s = await Task.detached(priority: .userInitiated) { Screen(hits: hits, image: img, cats: cats, openLabel: ol, collectLabel: cl) }.value
            if let c = s.collectButton {
                unknownSince = nil
                // The card arrives blank and fills in: wait for its price, rarity and artwork, then a little
                // longer for the picture to finish fading in, so the saved picture is complete.
                if cardFirstSeen == nil { cardFirstSeen = now; cardLoadedAt = nil; questStatus = "Waiting for the reward card to load…"; return }
                let waited = now.timeIntervalSince(cardFirstSeen!)
                let textReady = s.rarity != nil && hits.contains { $0.low.hasPrefix("sell for") || $0.low.hasPrefix("sell") }
                let art = await Task.detached(priority: .userInitiated) { cardArtDetail(img) }.value
                let loaded = textReady && (art > 10 || waited > 4)
                if !loaded && waited < 8 { questStatus = "Waiting for the reward picture to load…"; return }
                if cardLoadedAt == nil { cardLoadedAt = now; return }
                if now.timeIntervalSince(cardLoadedAt!) < 0.6 || waited < 1.0 { return }
                if !loaded { note("The reward card didn't fully load after 8 s — collecting it anyway"); snapshot("card-slow") }
                cardFirstSeen = nil; cardLoadedAt = nil; rewardDropAt = .distantPast; dropBest = nil; dropPageSince = nil
                // Already acted on this card a moment ago: the game is still animating it away.
                let cardKey = squash(s.title ?? "") + "|" + squash(s.artist ?? "")
                if cardKey == lastCardKey, now.timeIntervalSince(lastCardAt) < 4 {
                    if now.timeIntervalSince(lastCardAt) > 1.5, lastCardRetries < 2 {
                        lastCardRetries += 1; lastCardAt = now
                        if lastCardSold, let sb = s.sellButton { await press(sb, in: win) } else { await press(c, in: win) }
                    }
                    return
                }
                // A card the bot may sell: look at its chip on 3 frames ≥ 0.4 s apart before deciding (the shiny glow
                // pulses, so one dim frame can look plain). Any frame that isn't clearly plain keeps the card.
                let mightSell = sellFullCatalogRewards && s.sellButton != nil
                    && ["common", "uncommon", "rare"].contains((s.rarity ?? "").lowercased())
                    && (fullCatalog.contains(squash(s.artist ?? "")) || currentQuest.map { fullCatalog.contains(squash($0.artist)) } == true
                        || ArtistBook.shared.nearFull(s.artist ?? "") || currentQuest.map { ArtistBook.shared.nearFull($0.artist) } == true)
                if mightSell {
                    let look: ShinyCheck = s.rarityHit.map { shinyCheck($0, in: img) } ?? .unsure
                    if look == .shiny, !isShinyKnown(s.title, artist: s.artist) { rememberShiny(s.title, artist: s.artist, where: "quest reward (sell check)") }
                    if look == .unsure { noteMaybeShiny(s.title, artist: s.artist) }
                    if sellLooks.key != cardKey { sellLooks = (cardKey, look == .normal ? 1 : -1, now); return }
                    if sellLooks.count >= 1 && sellLooks.count < 3 {
                        if now.timeIntervalSince(sellLooks.at) < 0.4 { return }
                        sellLooks = (cardKey, look == .normal ? sellLooks.count + 1 : -1, now)
                        if sellLooks.count < 3 && sellLooks.count > 0 { return }
                    }
                }
                lastCardKey = cardKey; lastCardAt = now; lastCardRetries = 0; lastCardSold = false
                if s.rarity == nil || s.title == nil { snapshot("card-unreadable") }
                recordReceived(s)
                let artistForShot = currentQuest?.artist
                let cardShiny: ShinyCheck = s.rarityHit.map { shinyCheck($0, in: img) } ?? .unsure
                if cardShiny == .shiny {
                    rememberShiny(s.title, artist: s.artist, where: "quest reward"); note("✨ Shiny reward: \(s.title ?? "?") — keeping it")
                    notify(.rare, "✨ Shiny received!", "\(s.title ?? "?") — \(s.artist ?? "?")")
                }
                // Quest rewards are kept — except, when switched on, a plain Common/Uncommon/Rare from an artist whose
                // catalog is complete: selling it keeps their quests going without a trip to the artist page.
                let cardArtist = squash(s.artist ?? artistForShot ?? "")
                if mightSell, sellLooks.key == cardKey, sellLooks.count < 0, cardShiny != .shiny {
                    note("Keeping \(s.title ?? "?") — its chip didn't look plain on every check (could be a shiny)")
                }
                let sellableRarity = ["common", "uncommon", "rare"].contains((s.rarity ?? "").lowercased()) && !isKept(s.rarity ?? "Epic")
                if sellFullCatalogRewards, !cardArtist.isEmpty, mightSell,
                   sellableRarity, cardShiny == .normal, sellLooks.key == cardKey, sellLooks.count >= 3,
                   !isShinyKnown(s.title, artist: s.artist), let sb = s.sellButton {
                    let v = s.sellValue ?? 0
                    note("Selling \(s.title ?? "?") — \(s.artist ?? "?") [\(s.rarity ?? "?")] for \(fmt(v)) coins (full catalog: keeps their quests going; chip checked plain on 3 frames)")
                    saveRewardShot(img, s, quest: artistForShot, sold: true)
                    lastCardSold = true; rewardSellAt = now
                    pendingRewardSale = (s.title, s.artist, s.rarity, v)
                    await press(sb, in: win)
                } else {
                    saveRewardShot(img, s, quest: artistForShot, sold: false)
                    // Kept a reward from an artist the bot made room for: one free spot fewer.
                    if let a = s.artist ?? artistForShot, let left = ArtistBook.shared.rewardKept(a) {
                        note(left == 0 ? "🧠 \(a)'s catalog is full again — the bot will make room when their next quest finishes"
                                       : "🧠 \(a) is now \(left) song\(left == 1 ? "" : "s") from a full catalog")
                    }
                    await press(c, in: win)
                }
                if currentQuest != nil {
                    switch qphase {
                    case .confirming, .afterMerge: finishQuest()
                    default: break
                    }
                }
                await settle(); return
            }
        }
        cardWaitUntil = nil; cardFirstSeen = nil; cardLoadedAt = nil

        // Soundmap got closed (iPhone home screen): reopen it through Search.
        if isHomeScreen(hits) || hits.contains(where: { $0.low == "soundmap" && $0.box.midY > 0.5 }) && hits.contains(where: { $0.low.contains("search") }) {
            unknownSince = nil
            questStatus = "Reopening Soundmap…"
            if now.timeIntervalSince(lastReopenTry) > 6 {
                lastReopenTry = now
                snapshot("home-screen")
                note("Soundmap was closed — reopening it")
                notify(.closed, "Soundmap was closed", "Reopening it now.")
                await borrowInput(win)
                defer { giveBack() }
                if let app = win.owningApplication.flatMap({ NSRunningApplication(processIdentifier: $0.processID) }) { app.activate() }
                try? await Task.sleep(for: .milliseconds(200))
                if let search = hits.first(where: { $0.low.hasSuffix("search") && $0.box.midY < 0.3 }) {
                    await press(search, in: win)
                } else {
                    pressKey(20, flags: .maskCommand)            // ⌘3 = Spotlight in iPhone Mirroring
                }
                try? await Task.sleep(for: .milliseconds(700))
                typeText("Soundmap")
                try? await Task.sleep(for: .milliseconds(600))
                pressKey(36)                                      // Return opens the top hit
                await settle()
            }
            return
        }

        // A song's detail card ("Request to trade"): swipe it down to close.
        if hits.contains(where: { $0.low == "request to trade" }) {
            unknownSince = nil
            note("Closing a song card")
            let f = win.frame
            let a = CGPoint(x: f.midX, y: f.minY + f.height * 0.3), b = CGPoint(x: f.midX, y: f.minY + f.height * 0.85)
            await borrowInput(win); await bringGameForward(win, force: true); drag(from: a, to: b); giveBack()
            await settle(); return
        }

        // iPhone Mirroring paused because the phone is in use: wait, then press Connect.
        if hits.contains(where: { $0.low.contains("iphone in use") || $0.low.contains("mirroring ended") }) {
            unknownSince = nil
            questStatus = "iPhone in use — waiting to reconnect"
            if now.timeIntervalSince(lastConnectTry) > 15, let c = hits.first(where: { $0.low == "connect" }) {
                lastConnectTry = now
                note("iPhone Mirroring paused — pressing Connect")
                notify(.closed, "iPhone Mirroring paused", "Your iPhone is in use — the bot will reconnect when it's locked.")
                await press(c, in: win)
            }
            return
        }

        // "Error — No track found" while claiming: that artist's whole catalog is collected; rewards can't be given.
        if hits.contains(where: { $0.low.contains("no track found") }), let ok = hits.first(where: { $0.low == "ok" }) {
            unknownSince = nil
            // The same popup read twice (before OK took effect) must not start a second job for another artist.
            let repeatPopup = sellJob != nil || now.timeIntervalSince(lastNoTrackAt) < 5
            lastNoTrackAt = now
            let artist = currentQuest?.artist
            if repeatPopup {
                // already handled — just close it
            } else if let a = artist, a != "Current quest", !a.isEmpty, sellFromCollection {
                fullCatalog.insert(squash(a)); ArtistBook.shared.catalogFull(a)
                QuestLog.add(["event": "catalog-full", "artist": a, "action": "sell 2"])
                note("\(a): full catalog collected (No track found) — selling 2 of their songs to keep the quest going")
                sellJob = SellJob(artist: a, questKey: currentQuest?.key)
                pickedRows = []
            } else if let a = artist, a != "Current quest", !a.isEmpty {
                completeArtists.insert(squash(a)); fullCatalog.insert(squash(a)); ArtistBook.shared.catalogFull(a)
                QuestLog.add(["event": "catalog-full", "artist": a, "action": "skip"])
                note("⚠︎ \(a): full catalog collected (No track found) — skipping their quests from now on")
            } else {
                note("⚠︎ No track found — that artist's catalog is complete")
            }
            if let q = currentQuest, sellJob == nil { claimTried[q.key] = now.addingTimeInterval(6 * 3600); triedAt[q.key] = now.addingTimeInterval(6 * 3600) }
            currentQuest = nil; claimingTrade = false; claimVisit = false; qphase = .navigate
            questTitle = ""; questAdded = 0; questNeeded = 0
            await press(ok, in: win); await settle(); return
        }

        // "Quest updated — changed on the server" popup: press OK, then re-read the (updated) quest straight away.
        if hits.contains(where: { $0.low.contains("quest updated") || $0.low.contains("changed on the server") }),
           let ok = hits.first(where: { $0.low == "ok" }) {
            unknownSince = nil
            note("Quest changed on the server — pressing OK and re-reading it")
            currentQuest = nil; claimingTrade = false; claimVisit = false; claimWaitStart = nil
            qphase = .navigate; questTitle = ""; questAdded = 0; questNeeded = 0
            leftDetailAt = .distantPast            // allow picking the updated quest up right away
            await press(ok, in: win); await settle(); return
        }

        // "Quest unavailable / no longer available" popup: press OK, leave the quest, don't retry it for a while.
        if hits.contains(where: { $0.low.contains("quest unavailable") || $0.low.contains("no longer available") }),
           let ok = hits.first(where: { $0.low == "ok" }) {
            unknownSince = nil
            let blockUntil = now.addingTimeInterval(30 * 60)
            if let q = currentQuest {
                claimTried[q.key] = blockUntil; triedAt[q.key] = blockUntil
                note("\(q.artist)'s quest is no longer available — pressing OK and skipping it for 30 min")
                currentQuest = nil; claimingTrade = false; qphase = .navigate
                questTitle = ""; questAdded = 0; questNeeded = 0
            } else {
                note("Quest no longer available — pressing OK")
            }
            leftDetailAt = now
            await press(ok, in: win); await settle(); return
        }

        // "Lucky quest! Here's a gem for you" → Continue (claims the gem).
        if hits.contains(where: { $0.low.contains("lucky quest") || $0.low.contains("gem for you") }),
           let c = hits.first(where: { $0.low == "continue" }) {
            unknownSince = nil
            luckyGems += 1
            note("💎 Lucky quest gem — claiming it (Continue)")
            await press(c, in: win); await settle(); return
        }

        // "Spin the wheel" (Shiny wheel): a reward that's yours to spin — wait, and tell the user once.
        if hits.contains(where: { $0.low.contains("spin the wheel") }) {
            unknownSince = nil
            questStatus = "Waiting — Spin the wheel is open for you"
            if now.timeIntervalSince(wheelNotified) > 600 {
                wheelNotified = now
                note("⚠︎ A Spin the wheel screen is open — waiting for you to spin or close it")
                notify(.stuck, "Spin the wheel is waiting", "Soundmap is showing a Shiny wheel. Spin or close it to let the bot continue.")
            }
            return
        }
        // Map event banner, e.g. "50% Trade Boost · 05:43:36 Left"
        if let b = hits.first(where: { $0.low.contains("boost") && $0.low.contains("left") }) {
            eventBanner = b.text.replacingOccurrences(of: "·", with: "–")
        }

        // Trader+ popup after tapping Re-roll: "You have unlimited quest re-rolls while super trader booster is active"
        // with a green Re-roll button — that button is what actually re-rolls the quest.
        if let p = Engine.unlimitedRerollPopup(hits) {
            unknownSince = nil
            if traderPlus && !rerollBlocked, let b = p.button {
                unlimitedPopupSince = nil
                if now.timeIntervalSince(lastPopupRerollAt) < 1.0 { questStatus = "Re-rolling…"; return }   // tapped; closing
                if !sawUnlimitedPopup { sawUnlimitedPopup = true; note("✓ Trader+ confirmed by Soundmap (unlimited quest re-rolls) — tapping Re-roll on its popup each time") }
                lastPopupRerollAt = now; lastRerollAt = now; rerollPopupStrikes = 0
                await press(b, in: win); await settle(); return
            }
            // Button not readable yet (popup still sliding in/out): wait for it rather than undo our own re-roll.
            if traderPlus && !rerollBlocked {
                if unlimitedPopupSince == nil { unlimitedPopupSince = now }
                if now.timeIntervalSince(unlimitedPopupSince!) < 3 { questStatus = "Re-rolling…"; return }
                snapshot("reroll-popup-no-button")
            }
            unlimitedPopupSince = nil
            // Trader+ is off in the bot: close it without re-rolling.
            note("Closing the re-roll popup (tapping just outside it)")
            let pt = outsidePopupPoint(hits, anchor: p.text)
            await tapAt(pt.x, pt.y, in: win)
            await settle(); return
        }
        // Re-roll popup ("You have 5 free re-rolls…"): never use a re-roll here — tap outside the box to close it.
        if let box = hits.first(where: { $0.low.contains("free re-roll") || $0.low.contains("re-rolls for all") || $0.low.contains("unlimited re-roll") }) {
            unknownSince = nil
            // Trader+ (Super Trader Boost) holders can still see this popup's text — Soundmap says to ignore the copy,
            // re-rolls stay unlimited. With Trader+ on: use the popup's own free Re-roll button if it has one (never
            // anything with a price, coins or a purchase), and only give up after it keeps blocking re-rolls.
            if traderPlus && !rerollBlocked && now.timeIntervalSince(lastRerollAt) < 6 {
                if rerollPopupStrikes == 0 && rerollPopupTaps == 0 { snapshot("reroll-popup-traderplus") }
                let paid = ["$", "£", "€", "buy", "get ", "subscribe", "upgrade", "boost", "trader", "premium", "pro", "coin", "gem", "price", "month", "week", "year"]
                let button = hits.first { h in
                    let q = squash(h.text)
                    return h.box.midY < box.box.midY && h.box.midY > box.box.midY - 0.35 && h.box.midY > 0.12
                        && (q == "reroll" || q == "rerollquest" || q == "usereroll" || q == "usefreereroll" || q == "confirm" || q == "yes")
                        && !paid.contains { h.low.contains($0) } && !h.text.contains(where: \.isNumber)
                }
                if let b = button, rerollPopupTaps < 3 {
                    rerollPopupTaps += 1
                    note("Re-roll popup: tapping “\(b.text)” (free re-roll with Trader+)")
                    lastRerollAt = now
                    await press(b, in: win); await settle(); return
                }
                rerollPopupStrikes += 1
                if rerollPopupStrikes >= 3 {
                    rerollBlocked = true
                    note("⚠︎ Re-roll keeps opening the free-re-rolls popup — Trader+ doesn't seem active on this account, so re-rolls are paused for this run")
                    notify(.stuck, "Re-rolls paused", "Soundmap keeps showing the free re-rolls popup. Check that Trader+ is active, then restart the bot.")
                }
            }
            // (Trader+ off: never use a re-roll here — just close it.)
            note("Closing the re-roll popup (tapping just outside it)")
            let pt = outsidePopupPoint(hits, anchor: box)
            await tapAt(pt.x, pt.y, in: win)
            await settle(); return
        }

        // Pages we never want: back out with the arrow.
        if let stray = strayPage(hits) {
            unknownSince = nil
            note("On the \(stray) — going back")
            let p = backArrowPoint(hits)
            await tapAt(p.x, p.y, in: win); await settle(); return
        }

        // Quest reward chest: free "Open drop" button (never "Open for <coins>").
        if let od = hits.first(where: { $0.low == "open drop" && $0.box.midY < 0.3 }) {
            unknownSince = nil
            if now.timeIntervalSince(rewardDropAt) < 2.5 { questStatus = "Opening reward…"; return }   // tapped; animating
            // Hold on the drop for 1 s first so the screen is complete before it's opened.
            if dropSeenAt == nil { dropSeenAt = now }
            if now.timeIntervalSince(dropSeenAt!) < 1.0 { questStatus = "Opening the reward in a moment…"; return }
            note("Opening the reward drop")
            questStatus = "Opening reward…"
            rewardDropAt = now; dropSeenAt = nil; dropPageSince = nil; dropBest = nil
            await press(od, in: win); await settle(); return
        }
        dropSeenAt = nil

        let v = await Task.detached(priority: .userInitiated) { QuestView(hits: hits, cats: cats, image: img) }.value
        // Drop opened: the quest page can show again for a moment before the reward card slides in.
        // Don't leave straight away (that skips the card and its picture): wait for the card, but stop waiting
        // once the quest page / list has sat there unchanged for 2.5 s (the game sometimes shows no card).
        if now.timeIntervalSince(rewardDropAt) < 8, v.kind == .detail || v.kind == .list || v.kind == .unknown,
           !hits.contains(where: { ["continue", "ok", "done", "claim"].contains($0.low) }) {
            unknownSince = nil
            if v.kind == .unknown {
                dropPageSince = nil
                // Keep the most detailed in-between frame: the song reveal, if the game shows one.
                let art = await Task.detached(priority: .userInitiated) { cardArtDetail(img) }.value
                if art > (dropBest?.art ?? 10) { dropBest = (img, hits, art) }
            } else if dropPageSince == nil { dropPageSince = now }
            if dropPageSince == nil || now.timeIntervalSince(dropPageSince!) < 2.5 {
                questStatus = "Waiting for the reward card…"
                return
            }
        }
        if rewardDropAt != .distantPast, now.timeIntervalSince(rewardDropAt) >= 2.5, dropPageSince != nil || now.timeIntervalSince(rewardDropAt) >= 8 {
            // The drop was opened but no Collect card came: keep the best frame we saw as the reward picture.
            if let b = dropBest {
                let ol = openLabel, cl = collectLabel
                let s = await Task.detached(priority: .userInitiated) { Screen(hits: b.hits, image: b.img, cats: cats, openLabel: ol, collectLabel: cl) }.value
                saveRewardShot(b.img, s, quest: currentQuest?.artist ?? lastQuestArtist, sold: false)
            }
            if dropShotsTaken < 2 {
                dropShotsTaken += 1
                if let b = dropBest { _ = Debug.snapshot(b.img, hits: b.hits, label: "drop-reveal") } else { snapshot("drop-no-card") }
            }
            dropBest = nil; dropPageSince = nil; rewardDropAt = .distantPast
        }
        if sellJob != nil, await sellJobTick(hits, v, img, win, now) { unknownSince = nil; return }
        if v.kind == .confirm, let sure = hits.first(where: { $0.low.contains("are you sure") }),
           hits.contains(where: { abs($0.box.midY - sure.box.midY) < 0.07 && ($0.low.contains("re-roll") || squash($0.text).contains("reroll")) && $0.box.midY > 0.2 }) {
            // "Are you sure you want to re-roll…?" — this is not a merge popup.
            unknownSince = nil
            let paid = ["$", "£", "€", "buy", "subscribe", "upgrade", "coin", "gem"]
            if traderPlus && !rerollBlocked && now.timeIntervalSince(lastRerollAt) < 6 && rerollPopupTaps < 3,
               let b = hits.first(where: { h in
                   let q = squash(h.text)
                   return h.box.midY < sure.box.midY && h.box.midY > 0.12 && ["reroll", "yes", "confirm", "letsgo"].contains(q)
                       && !paid.contains { h.low.contains($0) } && !h.text.contains(where: \.isNumber) }) {
                rerollPopupTaps += 1; lastRerollAt = now
                note("Confirming the re-roll (“\(b.text)”)")
                await press(b, in: win); await settle(); return
            }
            note("Closing a re-roll popup without re-rolling")
            let pt = outsidePopupPoint(hits, anchor: sure, preferAbove: true)
            await tapAt(pt.x, pt.y, in: win); await settle(); return
        }
        if v.kind == .confirm { unknownSince = nil; await onMergeConfirm(v, win, now); return }

        pickGoal(now)

        if NewOfferView.isNewOffer(hits) {
            unknownSince = nil
            let o = await Task.detached(priority: .userInitiated) { NewOfferView(hits: hits, cats: cats, image: img) }.value
            await onNewOffer(o, win, now, moved); return
        }
        if TradeView.isInbox(hits) {
            unknownSince = nil
            let t = await Task.detached(priority: .userInitiated) { TradeView(hits: hits, image: img, cats: cats) }.value
            await onInbox(t, hits, win, now); return
        }
        if MarketView.isMarket(hits) {
            unknownSince = nil; await onMarket(MarketView(hits: hits), hits, win, now); return
        }

        switch v.kind {
        case .map:
            unknownSince = nil
            await onMap(v, hits, win, now)
        case .list:
            unknownSince = nil
            if goal == .quests { await onQuestList(v, win, now, moved) } else { await leaveQuestList(v, win) }
        case .detail:
            unknownSince = nil
            rowTapAt = nil; rowTapRetries = 0
            if currentQuest == nil && goal == .quests && now.timeIntervalSince(leftDetailAt) > 2.5 {
                // Started (or landed) on a quest page: pick it up and carry on from here.
                let t = v.title ?? "this quest"
                // Right after a claim the old quest's title can still be on screen: wait until it settles.
                if pickupTitle != t { pickupTitle = t; pickupSince = now; questStatus = "Waiting for the next quest to load…"; return }
                if now.timeIntervalSince(pickupSince) < 0.8 { return }
                pickupTitle = nil
                // Soundmap often opens the same artist's next quest right after a claim: keep the artist and tier count.
                let banner = v.hits.first { $0.low.contains("can unlock now") }
                let bannerArtist = banner.flatMap { b in v.hits.first { $0.box.midY > b.box.midY && $0.box.midY < b.box.midY + 0.04 && abs($0.box.minX - b.box.minX) < 0.05 }?.text }
                let recent = now.timeIntervalSince(lastQuestFinishedAt) < 15
                var row = QuestRow(artist: bannerArtist ?? (recent ? (lastQuestArtist ?? "Current quest") : "Current quest"), requirement: t, hit: TextHit(text: t, box: .zero))
                if recent && (bannerArtist == nil || squash(bannerArtist!) == squash(lastQuestArtist ?? "")) { row.moreToTier = lastQuestMore }
                currentQuest = row
                questNeeds = v.required
                rerolls = 0
                qphase = v.openButton != nil ? .filling(taps: v.required ?? 0, scrolls: 0) : .filling(taps: 0, scrolls: 0)
                note("Picking up the quest already open: \(t)\(currentQuest!.artist != "Current quest" ? " (\(currentQuest!.artist)\(currentQuest!.moreToTier.map { ", \($0) to next tier" } ?? ""))" : "")")
            }
            if currentQuest != nil { await onQuestDetail(v, win, now, moved) } else { await goBack(v, win) }
        default:
            if let b = hits.first(where: { $0.low == "continue" && $0.box.midY < 0.3 })
                ?? { if case .afterMerge = qphase { return hits.first(where: { ["done", "claim", "ok", "close", "next", "nice", "awesome", "got it", "great"].contains($0.low) }) }; return nil }() {
                note("Tapping “\(b.text)” on the reward screen")
                await press(b, in: win); await settle(); return
            }
            if now.timeIntervalSince(lastSellAt) < 6,
               let b = hits.first(where: { ["sell", "confirm", "yes"].contains($0.low) && $0.box.midY > 0.15 && $0.box.midY < 0.85 }) {
                note("Confirming the sale"); await press(b, in: win); await settle(); return
            }
            if let ok = hits.first(where: { $0.low == "ok" && $0.box.midY > 0.2 && $0.box.midY < 0.8 }) {
                note("Pressing OK on a popup"); await press(ok, in: win); await settle(); return
            }
            if unknownSince == nil { unknownSince = now; recoverStep = 0; snapshot("unknown-screen") }
            questStatus = "Waiting for a screen I know…"
            // Give reward animations a moment; otherwise back out quickly.
            let patience: Double = { switch qphase { case .afterMerge, .confirming: return 5; default: return 1.5 } }()
            if now.timeIntervalSince(unknownSince!) > patience { await recover(hits, win, now) }
        }
    }

    // MARK: scheduling

    /// Between quests, go check the inbox / post an offer when they're due.
    private func pickGoal(_ now: Date) {
        guard currentQuest == nil, offerStage == 0, goal == .quests else { return }
        // Only the Dashboard controls decide when: "Check inbox every N min" and "Post offers every N min".
        // A shortcut can ask for one visit now, even when that control is off.
        let inboxDue = (inboxOn || forceInbox) && now >= nextInbox
        let marketDue = (listOn || forceMarket) && now >= nextList
        if inboxDue && marketDue { goal = nextList <= nextInbox ? .market : .inbox }   // whichever has waited longer
        else if marketDue { goal = .market }
        else if inboxDue { goal = .inbox }
        if goal == .inbox { forceInbox = false }
        if goal == .market { forceMarket = false }
    }

    private func finishGoal(_ now: Date) {
        goal = .quests
        pickGoal(now)
    }

    private func onMap(_ v: QuestView, _ hits: [TextHit], _ win: SCWindow, _ now: Date) async {
        if case .afterMerge = qphase { finishQuest() }
        listLeaving = 0
        switch goal {
        case .inbox:
            questStatus = "Checking trade offers…"
            if let t = tabButton("inbox", hits) {
                // Twice, to be sure it opened (a second tap on the open tab does no harm).
                await press(t, in: win)
                try? await Task.sleep(for: .milliseconds(600))
                await press(t, in: win); await settle()
                inboxEnteredAt = Date(); inboxStep = 0; inboxSeenSig = ""; inboxButtonScrolls = 0
            }
        case .market:
            questStatus = "Checking your market offers…"
            if let t = tabButton("trade", hits) { await press(t, in: win); await settle() }
        case .quests:
            if case .roundWait(let until) = qphase, now < until {
                questStatus = "All quests checked — next look at \(clock(until))"; return
            }
            if let q = v.questButton {
                questStatus = "Opening quests…"
                await press(q, in: win); await settle()
            }
        }
    }

    /// Unknown screen: tap the top-left back arrow until a known screen shows up
    /// (with the Map tab, a tap outside popups and Esc as occasional alternatives).
    private func recover(_ hits: [TextHit], _ win: SCWindow, _ now: Date) async {
        guard now.timeIntervalSince(lastRecover) > 0.8 else { return }
        lastRecover = now
        recoverStep += 1
        questStatus = "Finding my way back… (try \(recoverStep))"
        if let m = tabButton("map", hits) { note("Recovering: tapping Map"); await press(m, in: win); await settle(); return }
        // Lost for a long time: stop guessing and let you look (guessed taps on an unknown screen can land on a buy button).
        if recoverStep >= 12, !paused {
            snapshot("still-lost"); Blackbox.save(label: "lost")
            paused = true; pausedAt = now
            note("⏸ Paused: I couldn't get back to a screen I know after 12 tries. Go back to the map in the game, then press Resume.")
            notify(.stuck, "Soundmap Stat Tools paused", "It couldn't find its way back to a known screen. Go to the map, then resume.")
            recoverStep = 0; return
        }
        switch recoverStep % 4 {
        case 3: note("Recovering: pressing Esc"); dismiss(win)
        default:
            let p = backArrowPoint(hits)
            note("Recovering: tapping the back arrow")
            await tapAt(p.x, p.y, in: win)
        }
        await settle()
        if recoverStep == 6 { snapshot("still-lost") }
    }

    private func goToMap(_ hits: [TextHit], _ win: SCWindow) async {
        if let m = tabButton("map", hits) { await press(m, in: win); await settle() }
    }

    // MARK: inbox trades

    func unfairReason(_ t: TradeView) -> String? {
        for (title, sc) in zip(t.theirTitles, t.theirShiny) where sc == .shiny { rememberShiny(title, where: "their side of a trade") }
        for (title, sc) in zip(t.myTitles, t.myShiny) where sc == .shiny { rememberShiny(title, where: "your side of a trade") }
        var why = t.unfairReason(cats: cats)
        if let known = t.myTitles.first(where: { isShinyKnown($0) }) { why = "you'd give away \(known), which is a shiny" }
        if let w = why, w.contains("shiny"), protectedOffers.insert(t.signature).inserted { shiniesProtected += 1 }
        return why
    }

    private func onInbox(_ t: TradeView, _ hits: [TextHit], _ win: SCWindow, _ now: Date) async {
        guard goal == .inbox else { await goToMap(hits, win); return }
        let doneHere = {
            self.nextInbox = now.addingTimeInterval(Double(self.inboxEvery) * 60)
            Store.set(now.timeIntervalSince1970, "lastInboxAt")
            self.finishGoal(now)
        }
        // Completed-trade view ("You traded the following songs with X"): count it once.
        if let done = hits.first(where: { $0.low.hasPrefix("you traded the following") }) {
            let name = hits.first { $0.box.midY < done.box.midY && $0.box.midY > done.box.midY - 0.05 }?.text
                .trimmingCharacters(in: CharacterSet(charactersIn: ": ")) ?? "someone"
            let key = "done|" + name + "|" + hits.filter { match($0.text, in: cats.rarities) == nil }.prefix(8).map(\.text).joined()
            if !tradeRecorded.contains(key) { tradeRecorded.insert(key); tradesDone += 1; lifeTrades += 1; if !traders.contains(name) && name != "someone" { XPTracker.shared.add(XP.newTrader, "Trades", "New trader") }; traders.insert(name); note("✓ Trade completed with \(name)"); publishWidget(force: true); notify(.trades, "🤝 Trade completed", "With \(name)") }
        }
        // Trade requests take a few seconds to load after a refresh.
        if now.timeIntervalSince(inboxRefreshAt) < 3 { questStatus = "Waiting for trade requests to load…"; return }
        // Nothing is tapped until the inbox has held still: the same offer (and buttons) in two looks 1.2 s apart.
        // A list that's still loading or refreshing can move a button under the tap — that's how a wrong Decline happens.
        let buttons: [CGPoint?] = [t.accept, t.decline, t.confirm].map { $0.map { CGPoint(x: $0.box.midX, y: $0.box.midY) } }
        let samePlaces = buttons.count == inboxSeenButtons.count && zip(buttons, inboxSeenButtons).allSatisfy { a, b in
            switch (a, b) {
            case (nil, nil): return true
            case let (p?, q?): return abs(p.x - q.x) < 0.012 && abs(p.y - q.y) < 0.012
            default: return false
            }
        }
        if t.signature != inboxSeenSig || !samePlaces {
            inboxSeenSig = t.signature; inboxSeenButtons = buttons; inboxSeenSince = now
            questStatus = "Reading trade offers…"; return
        }
        if now.timeIntervalSince(inboxSeenSince) < 1.2 { return }
        guard let from = t.from else {
            if inboxStep == 0, let a = hits.first(where: { $0.low == "active" && $0.box.midY > 0.8 }) {
                inboxStep = 1; await press(a, in: win); await settle(); return          // make sure we're on Active
            }
            if inboxStep <= 2 {
                // Trade requests can be slow to appear in the game: pull down to refresh (twice if needed).
                inboxStep += 1
                await pullToRefresh(hits, win)
                inboxRefreshAt = Date(); inboxSeenSig = ""; questStatus = "Refreshing trade requests…"; return
            }
            // Give it at least 8 s in the inbox before deciding it's empty.
            if now.timeIntervalSince(inboxEnteredAt) < 8 { questStatus = "Waiting for trade requests to load…"; return }
            note("Inbox: no open trade offers.")
            inboxStep = 0
            doneHere(); await goToMap(hits, win); return
        }
        inboxStep = 0
        let sig = t.signature
        if tradeDone.contains(sig) {            // already handled but still showing: move on
            doneHere(); await goToMap(hits, win); return
        }
        let desc = "\(from)'s offer: their \(t.theirs.joined(separator: "+"))\(t.theirTip > 0 ? " + \(fmt(t.theirTip)) coins" : "") for your \(t.mine.isEmpty ? "nothing" : t.mine.joined(separator: "+"))"
        let why = unfairReason(t)
        questStatus = "Trading with \(from)…"

        if let a = t.accept {
            if why == nil {
                guard let fresh = await steadyTradeButton(\.accept, a, t, win) else { return }
                note("🤝 Accepting \(desc)"); logTrade(t, .accepted)
                await press(fresh, in: win); recordTrade(t)
                tradeTried[sig] = now
            } else if declineUnfair, !t.theirs.isEmpty, why != "I can't read what they're offering", !(why ?? "").hasPrefix("not sure"), let d = t.decline {
                guard let fresh = await steadyTradeButton(\.decline, d, t, win) else { return }
                note("Declining \(desc) — \(why!)"); logTrade(t, .declined, why)
                await press(fresh, in: win); tradeDone.insert(sig)
            } else {
                note("Leaving \(desc) — \(why!)"); logTrade(t, .left, why)
                tradeDone.insert(sig); doneHere(); await goToMap(hits, win); return
            }
            await settle(); return
        }
        if let c = t.confirm {
            if why == nil {
                guard let fresh = await steadyTradeButton(\.confirm, c, t, win) else { return }
                note("🤝 Confirming \(desc)"); logTrade(t, .confirmed)
                await press(fresh, in: win); recordTrade(t); tradeDone.insert(sig)
            } else {
                note("Not confirming \(desc) — \(why!)"); logTrade(t, .left, why)
                tradeDone.insert(sig); doneHere(); await goToMap(hits, win); return
            }
            await settle(); return
        }
        if let tried = tradeTried[sig] {
            if now.timeIntervalSince(tried) < 6 { return }          // waiting for Accept/Confirm to show up
            note("Couldn't finish \(desc) — leaving it."); logTrade(t, .unfinished, "Accept/Confirm didn't appear")
            tradeDone.insert(sig); doneHere(); await goToMap(hits, win); return
        }
        if why == nil, let hs = t.handshake {
            // Same check as the buttons: the 🤝 must be in the same place on a fresh look of the same offer.
            guard let (fresh, _) = await freshTrade(win), fresh.signature == t.signature, let hs2 = fresh.handshake,
                  hypot(hs2.x - hs.x, hs2.y - hs.y) < 0.012 else {
                Debug.log("inbox moved before the 🤝 tap — not tapping"); inboxSeenSig = ""; return
            }
            note("🤝 Starting \(desc)")
            tradeTried[sig] = now
            await tapAt(hs2.x, hs2.y, in: win); await settle(); return
        }
        // No buttons on screen: leave it (the bot doesn't scroll down in the inbox).
        inboxButtonScrolls = 0
        note("Leaving \(desc)\(why.map { " — \($0)" } ?? "")"); logTrade(t, .left, why ?? "no Accept or Confirm button showed")
        tradeDone.insert(sig); doneHere(); await goToMap(hits, win)
    }

    /// A fresh look at the inbox, read as a trade.
    private func freshTrade(_ win: SCWindow) async -> (TradeView, [TextHit])? {
        guard let pair = try? await grab() else { return nil }
        let (_, img) = pair
        let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img)) ?? [] }.value
        lastFrame = (img, hits)
        let cats = self.cats
        let t = await Task.detached(priority: .userInitiated) { TradeView(hits: hits, image: img, cats: cats) }.value
        return (t, hits)
    }

    /// Right before tapping Accept, Decline or Confirm: looks again and returns the button only if it's the same
    /// offer with the same button in the same place (within about 1% of the screen). Anything else — the list
    /// refreshed, scrolled, or a different offer slid up — and nothing is tapped this time.
    private func steadyTradeButton(_ which: KeyPath<TradeView, TextHit?>, _ was: TextHit, _ t: TradeView, _ win: SCWindow) async -> TextHit? {
        guard Date().timeIntervalSince(inboxRefreshAt) > 3 else { return nil }
        guard let (fresh, _) = await freshTrade(win), fresh.signature == t.signature, let b = fresh[keyPath: which],
              b.low == was.low, abs(b.box.midX - was.box.midX) < 0.012, abs(b.box.midY - was.box.midY) < 0.012 else {
            Debug.log("inbox moved before tapping \(was.text) — not tapping, reading again")
            inboxSeenSig = ""
            return nil
        }
        return b
    }

    /// Pull-to-refresh in the inbox: a slow drag down from just under the Active/All tabs, started on a spot with
    /// no button under it (so it can't press Accept, Decline or a 🤝 by mistake).
    private func pullToRefresh(_ hits: [TextHit], _ win: SCWindow) async {
        let tabsY = hits.first(where: { ["active", "all"].contains($0.low) && $0.box.midY > 0.75 })?.box.midY ?? 0.85
        let buttons = hits.filter { ["accept", "decline", "confirm", "counter", "trade"].contains($0.low) || $0.text.contains("🤝") }
        // Vision coords (y up). Try the middle, then the edges, and use the first spot well clear of any button.
        let startY = tabsY - 0.06
        let candidates: [CGFloat] = [0.5, 0.12, 0.88]
        guard let sx = candidates.first(where: { x in !buttons.contains { abs($0.box.midY - startY) < 0.07 && abs($0.box.midX - x) < 0.2 } }) else {
            Debug.log("no button-free spot to pull from — refresh skipped"); return
        }
        let f = win.frame
        let from = CGPoint(x: f.minX + sx * f.width, y: f.minY + (1 - startY) * f.height)
        let to = CGPoint(x: from.x, y: from.y + f.height * 0.35)
        await borrowInput(win)
        guard running else { return }
        await bringGameForward(win, force: true)
        let src = CGEventSource(stateID: .hidSystemState)
        func post(_ t: CGEventType, _ p: CGPoint) {
            lastSyntheticAt = Date()
            CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        post(.mouseMoved, from); try? await Task.sleep(for: .milliseconds(40))
        post(.leftMouseDown, from); try? await Task.sleep(for: .milliseconds(80))
        for i in 1...20 {
            let k = CGFloat(i) / 20
            post(.leftMouseDragged, CGPoint(x: from.x, y: from.y + (to.y - from.y) * k))
            try? await Task.sleep(for: .milliseconds(18))
        }
        try? await Task.sleep(for: .milliseconds(300))      // hold past the refresh point, then let go
        post(.leftMouseUp, to)
        giveBack()
        lastScrollAt = Date()
    }

    private func recordTrade(_ t: TradeView) {
        let sig = t.signature
        guard !tradeRecorded.contains(sig) else { return }
        tradeRecorded.insert(sig)
        tradesDone += 1; lifeTrades += 1
        inventoryChangedAt = Date()
        publishWidget(force: true)
        notify(.trades, "🤝 Trade with \(t.from ?? "someone")", "Their \(t.theirs.joined(separator: "+")) for your \(t.mine.isEmpty ? "nothing" : t.mine.joined(separator: "+"))")
        if let f = t.from {
            if !traders.contains(f) { XPTracker.shared.add(XP.newTrader, "Trades", "New trader") }
            traders.insert(f)
        }
    }

    // MARK: market offers

    private func onMarket(_ m: MarketView, _ hits: [TextHit], _ win: SCWindow, _ now: Date) async {
        guard goal == .market else {
            if goal == .inbox, let t = tabButton("inbox", hits) { await press(t, in: win); await settle() }
            else { await goToMap(hits, win) }
            return
        }
        if offerStage == 2 {                   // came back after submitting
            offerStage = 0
            offersPosted += 1; lifeOffers += 1
            offersThisVisit += 1
            publishWidget(force: true)
            note("✓ Offer posted (\(offersThisVisit)/\(offersPerVisit) this visit)\(m.yours.map { " — \($0) open" } ?? "")")
            if offersThisVisit >= offersPerVisit {
                offersThisVisit = 0
                nextList = now.addingTimeInterval(Double(listEvery) * 60); Store.set(now.timeIntervalSince1970, "lastListAt")
                finishGoal(now); await goToMap(hits, win); return
            }
        }
        if let y = m.yours, y >= keepOpen {
            note("Market: you have \(y) offers open (max \(keepOpen)).")
            offersThisVisit = 0
            nextList = now.addingTimeInterval(Double(listEvery) * 60); Store.set(now.timeIntervalSince1970, "lastListAt")
            finishGoal(now); await goToMap(hits, win); return
        }
        guard let n = m.newOffer else {
            note("Market: couldn't find the New Offer button.")
            nextList = now.addingTimeInterval(Double(listEvery) * 60); Store.set(now.timeIntervalSince1970, "lastListAt")
            finishGoal(now); await goToMap(hits, win); return
        }
        questStatus = "Posting offer \(offersThisVisit + 1) of \(offersPerVisit)…"
        offerStage = 1; offerTaps = 0; offerScrolls = 0; offerFixes = 0
        offerOpenedAt = now; offerTapAt = .distantPast
        await press(n, in: win); await settle()
    }

    private func onNewOffer(_ o: NewOfferView, _ win: SCWindow, _ now: Date, _ moved: Bool?) async {
        func leave(_ why: String?) async {
            if let why { note("Market: \(why)") }
            offerStage = 0; offersThisVisit = 0
            nextList = now.addingTimeInterval(Double(listEvery) * 60); Store.set(now.timeIntervalSince1970, "lastListAt")
            finishGoal(now)
            await tapAt(0.05, o.title?.box.midY ?? 0.92, in: win)     // the ⌄ next to "New Offer"
            await settle()
        }
        guard goal == .market, offerStage > 0 else { await leave(nil); return }

        if offerStage == 2 {                   // submitted but still here
            if let s = offerSubmittedAt, now.timeIntervalSince(s) > 8 { await leave("the offer didn't go through.") }
            else { questStatus = "Waiting for the offer to post…" }
            return
        }
        questStatus = "Posting offer \(offersThisVisit + 1) of \(offersPerVisit)…"
        let sinceTap = now.timeIntervalSince(offerTapAt)
        // Wrong songs in the offer (a tap landed on the wrong row, or one was left from before): take them out
        // with their ✕, bottom first, instead of giving up on the visit.
        let wrong = o.selectedChips.enumerated().filter { !listRarities.contains($0.element.rarity) || isKept($0.element.rarity) }
        let extra = o.selectedChips.count - wrong.count > 1
        if !wrong.isEmpty || extra {
            if sinceTap < 1.5 { return }                     // the last ✕ is still being handled
            if offerFixes >= 4 {
                snapshot("offer-unexpected")
                await leave("couldn't take the extra songs out of the offer (\(o.selected.joined(separator: ", "))) — not submitting; trying again shortly.")
                nextList = now.addingTimeInterval(30)
                return
            }
            let chip = wrong.last?.element ?? o.selectedChips.last!
            offerFixes += 1
            note("Offer has \(o.selected.count) songs (\(o.selected.joined(separator: ", "))) — removing the \(chip.rarity)")
            offerTapAt = now
            await tapAt(0.856, chip.y + 0.026, in: win); await settle(); return
        }
        if o.selected.count == 1, let s = o.submit {
            if sinceTap < 0.8 { return }                     // let the added song settle in first
            note("Posting offer: \(offerSongName)")
            offerStage = 2; offerSubmittedAt = now
            await press(s, in: win); await settle(); return
        }
        if offerTaps >= 1 && !o.selectionKnown, let s = o.submit {
            // Added one song while scrolled down, so the offer area isn't visible. Give the game time to add it,
            // then submit without scrolling back up.
            if sinceTap < 1.5 { return }
            note("Posting offer: \(offerSongName)")
            offerStage = 2; offerSubmittedAt = now
            await press(s, in: win); await settle(); return
        }
        // Tapped + but nothing is in the offer yet: wait for the game before tapping again.
        if offerTaps > 0 && o.selected.isEmpty && sinceTap < 2.5 { questStatus = "Adding the song…"; return }
        if offerTaps >= 3 { await leave("adding a song to the offer didn't work."); return }
        if let row = o.rows.first(where: { listRarities.contains($0.rarity) && usable($0) }) {
            offerSongName = "\(row.title) — \(row.artist) [\(row.rarity)]"
            offerTaps += 1; offerTapAt = now
            await tapAt(0.885, row.tapY, in: win); await settle(); return
        }
        // Your songs may still be loading: give the list a few seconds before deciding there's nothing to post.
        if o.rows.isEmpty && offerScrolls == 0 && now.timeIntervalSince(offerOpenedAt) < 4 {
            questStatus = "Waiting for your songs to load…"; return
        }
        if offerScrolls >= 8 || (offerScrolls > 0 && moved == false) {
            await leave("no \(listRarities.sorted().joined(separator: "/")) songs to put up (shinies are never posted)."); return
        }
        offerScrolls += 1
        await scroll(win, down: true); await settle()
    }

    // MARK: quests

    private func onMergeConfirm(_ v: QuestView, _ win: SCWindow, _ now: Date) async {
        // Just got "No track found": the artist's catalog is complete — close this popup instead of merging.
        if now.timeIntervalSince(lastNoTrackAt) < 12 {
            note("Closing the merge popup — this artist's catalog is complete")
            qphase = .navigate
            let pt = outsidePopupPoint(v.hits, anchor: v.hits.first { $0.low.contains("are you sure") }, preferAbove: true)
            await tapAt(pt.x, pt.y, in: win); await settle(); return
        }
        guard let go = v.letsGo else { return }
        let n = v.confirmCount
        let artist = currentQuest?.artist ?? "this quest"

        // Already tapped Let's Go: give it a moment, then tap again if the popup is still there.
        if case .afterMerge(let since) = qphase {
            if now.timeIntervalSince(since) < 1.5 { questStatus = "Merging…"; return }
            if letsGoTaps >= 4 {
                note("⚠︎ Let's Go didn't respond after 4 taps — leaving the popup open")
                snapshot("letsgo-not-responding"); qphase = .navigate; currentQuest = nil; letsGoTaps = 0
                return
            }
            letsGoTaps += 1
            note("Let's Go didn't register — tapping it again (\(letsGoTaps + 1))")
            await press(go, in: win); qphase = .afterMerge(since: now); await settle(); return
        }

        // Only close it when we know the quest and the song count clearly doesn't match.
        if case .confirming = qphase, let need = questNeeds, !claimingTrade, let c = n, c != need, let q = currentQuest {
            note("⚠︎ Popup wants to merge \(c) songs but the quest needs \(need) — closing it without merging.")
            snapshot("merge-count-mismatch")
            refusedPopupAt = now
            abandon(q, "the merge count didn't match")
            let pt = outsidePopupPoint(v.hits, anchor: v.hits.first { $0.low.contains("are you sure") }, preferAbove: true)
            await tapAt(pt.x, pt.y, in: win); await settle(); return
        }

        // We just refused this popup: keep closing it, never merge it.
        if now.timeIntervalSince(refusedPopupAt) < 10 {
            refusedCloseTries += 1
            questStatus = "Closing a popup it shouldn't merge…"
            if refusedCloseTries > 3 { let p = backArrowPoint(v.hits); await tapAt(p.x, p.y, in: win); await settle(); return }
            let pt = outsidePopupPoint(v.hits, anchor: v.hits.first { $0.low.contains("are you sure") }, preferAbove: refusedCloseTries % 2 == 1)
            await tapAt(pt.x, pt.y, in: win); await settle(); return
        }
        refusedCloseTries = 0
        // A popup with no quest behind it is only claimed right after Start (it was open before the bot ran).
        if currentQuest == nil, let started = runStartedAt, now.timeIntervalSince(started) > 20 {
            note("Closing a merge popup the bot didn't open")
            let pt = outsidePopupPoint(v.hits, anchor: v.hits.first { $0.low.contains("are you sure") }, preferAbove: true)
            await tapAt(pt.x, pt.y, in: win); await settle(); return
        }
        // Otherwise claim it — including popups opened before the bot started.
        if currentQuest == nil {
            currentQuest = QuestRow(artist: v.hits.first { $0.box.midY < 0.6 && $0.box.midY > 0.3 && $0.text.count > 1 && $0.low != "let's go!" && !$0.low.contains("let") }?.text ?? "Current quest",
                                    requirement: "Merge \(n.map(String.init) ?? "?") songs", hit: go)
            questNeeds = n
        }
        note(claimingTrade ? "Confirming the quest reward" : "Merging \(n.map(String.init) ?? "") songs for \(currentQuest?.artist ?? artist)…")
        questStatus = "Merging…"
        letsGoTaps = 0
        await press(go, in: win)
        qphase = .afterMerge(since: now)
        await settle()
    }

    /// Only the two special quests at the top of the list are avoided (the word "radiant" under an
    /// artist, e.g. "… more songs to radiant", is just a tier name and doesn't count).
    private func isIgnored(_ q: QuestRow) -> Bool {
        let a = squash(q.artist), r = q.requirement.lowercased()
        return a.contains("radiantartistquest") || a.contains("weeklyshinyquest")
            || r.hasPrefix("evolve shiny") || r.hasPrefix("select a shiny")
    }

    private func onQuestList(_ v: QuestView, _ win: SCWindow, _ now: Date, _ moved: Bool?) async {
        // Just tapped "Claim" on a card: give the reward a moment to come up before counting the quest as done.
        if case .afterMerge(let since) = qphase, claimingTrade, currentQuest?.claimButton != nil, now.timeIntervalSince(since) < 3 {
            questStatus = "Claiming…"; return
        }
        if case .afterMerge = qphase { finishQuest() }
        if case .roundWait(let until) = qphase {
            if now < until { await leaveQuestList(v, win); return }        // idle on the map, not here
            qphase = .navigate
        }
        // Just tapped a quest: the page takes a moment to open — don't move on to another quest meanwhile.
        if let tappedAt = rowTapAt, let q = currentQuest {
            let waited = now.timeIntervalSince(tappedAt)
            if waited < 2.5 { questStatus = "Opening \(q.artist)…"; return }
            if rowTapRetries < 1, let row = v.quests.first(where: { $0.key == q.key }) {
                rowTapRetries += 1; rowTapAt = now
                note("\(q.artist)'s quest didn't open — tapping its › arrow")
                await tapAt(0.87, row.hit.box.midY, in: win); await settle(); return
            }
            note("\(q.artist)'s quest wouldn't open — moving on")
            if q.kind == "acquire" { acquireNoOpen += 1 }
            rowTapAt = nil; rowTapRetries = 0
            claimTried[q.key] = now; triedAt[q.key] = now
            currentQuest = nil; claimVisit = false; qphase = .navigate
        }
        if case .filling = qphase { qphase = .navigate }
        if case .confirming = qphase { qphase = .navigate }
        listLeaving = 0
        // Just scrolled: the list keeps gliding for a moment — tapping now can miss the quest.
        if now.timeIntervalSince(lastScrollAt) < 0.5 { return }

        // Which quests to open: merge quests, and (with Trader+) trade quests that need too many people.
        func wanted(_ q: QuestRow) -> Bool {
            if isIgnored(q) { return false }
            if completeArtists.contains(squash(q.artist)) { return false }
            if q.kind == "merge" { return true }
            if q.kind == "trade" { return traderPlus && !rerollBlocked && !goodTrade(q.requirement) }
            // Trader+: Acquire quests only finish with lucky pulls — re-roll them into trades instead (if they open).
            if q.kind == "acquire" { return traderPlus && !rerollBlocked && q.openable && acquireNoOpen < 2 }
            return false
        }
        for q in v.quests where q.kind == "trade" {
            if q.ready { keptTrades.remove(q.key) } else if goodTrade(q.requirement) { keptTrades.insert(q.key) }
        }
        tradeQuestsOpen = keptTrades.count
        for q in v.quests where !wanted(q) && due(q.key, now) {
            triedAt[q.key] = now
            let why = isIgnored(q) ? "special Radiant / Weekly Shiny quest"
                : q.kind == "acquire" ? "completes when you pull shiny/Epic/Radiant songs — claimed once it shows ✓"
                : q.kind == "trade" ? "trade quest — your trades count toward it" : "not a quest type I handle"
            let group = isIgnored(q) ? "special" : q.kind == "acquire" ? "acquire" : q.kind == "trade" ? "trade" : "other"
            passSkips[group, default: []].insert(q.key)
            if group == "other", passOddExamples.count < 2, !passOddExamples.contains(q.requirement) { passOddExamples.append("\(q.artist): \(q.requirement)") }
            _ = why
        }
        readyQuestsSeen = v.quests.filter { $0.ready && !isIgnored($0) }.count
        passSeen.formUnion(v.quests.map(\.key))
        // Finished quests (green ✓) first: open them and claim the reward.
        // (The quest just finished can still show ✓ for a moment while the list refreshes — skip it for 30 s.)
        if let q = v.quests.first(where: { $0.ready && !isIgnored($0) && !completeArtists.contains(squash($0.artist))
                                           && (falseReady[$0.key].map { now.timeIntervalSince($0) > 1800 } ?? true)
                                           && !(($0.key == lastFinishedKey || squash($0.artist) == squash(lastQuestArtist ?? "")) && now.timeIntervalSince(lastQuestFinishedAt) < 30)
                                           && (claimTried[$0.key].map { now.timeIntervalSince($0) > 60 } ?? true) }) {
            claimTried[q.key] = now
            currentQuest = q
            questNeeds = firstNumber(q.requirement)
            rerolls = 0; listStale = 0
            note("✓ \(q.artist)'s quest is finished — claiming the reward")
            claimVisit = true; claimWaitStart = nil
            questTitle = "\(q.artist) — claiming reward"; questAdded = 0; questNeeded = 0
            questStatus = "Claiming \(q.artist)…"
            rowTapAt = now; rowTapRetries = 0
            if let c = q.claimButton {
                // "Claim" on the card: the reward comes straight up, no quest page in between.
                note("\(q.artist): tapping Claim on the quest card")
                claimVisit = false; claimingTrade = true
                await press(c, in: win)
                qphase = .afterMerge(since: now)
                await settle(); return
            }
            await press(q.hit, in: win)
            qphase = .filling(taps: 0, scrolls: 0)
            await settle(); return
        }
        // (No separate sweep for ✓ quests: any ✓ on screen is claimed above as the bot works down the list.)
        if now.timeIntervalSince(passSummaryAt) > 600 { logPassSummary(now) }
        let candidates = v.quests.filter { wanted($0) && due($0.key, now) }
        if let q = candidates.min(by: { questCost($0) < questCost($1) }) {
            currentQuest = q
            questNeeds = firstNumber(q.requirement)
            rerolls = 0
            listStale = 0
            note("Trying \(q.artist): \(q.requirement)")
            questTitle = "\(q.artist) — \(q.requirement)"; questAdded = 0; questNeeded = questNeeds ?? 0
            questStatus = "Checking \(q.artist)…"
            rowTapAt = now; rowTapRetries = 0
            await press(q.hit, in: win)
            qphase = .filling(taps: 0, scrolls: 0)
            await settle(); return
        }

        if now < listWaitUntil { questStatus = "Waiting for more quests to load…"; return }
        if moved == false || v.signature == lastListSignature { listStale += 1 } else { listStale = 0 }
        lastListSignature = v.signature
        // The list didn't move. Before deciding this is the bottom: give the game time to load more quests
        // (compared again after the wait), then try a drag instead of the scroll wheel. A third still list ends the pass.
        if listStale == 1 { listWaitUntil = now.addingTimeInterval(2.5); questStatus = "Waiting for more quests to load…"; return }
        if listStale >= 3 {
            let constant = questRetryMin == 0
            let until = now.addingTimeInterval(constant ? 2 : Double(questRetryMin) * 60)
            logPassSummary(now)
            let noSongs = skipKind.values.filter { $0 == "nosongs" }.count
            rememberedQuests = triedAt.filter { now.timeIntervalSince($0.value) < 6 * 3600 }.count
            let seen = passSeen.count
            if constant {
                note("Went through all \(seen) quests on the list — starting again from the top (re-check: constant).")
            } else {
                note("Checked all \(seen) quests on the list — nothing doable right now (\(noSongs) need songs you don't have yet; they're re-tried when a new song arrives). Next look at \(clock(until)).")
            }
            qphase = .roundWait(until: until)
            listStale = 0; passSeen = []; passStartedAt = now
            await leaveQuestList(v, win); return
        }
        questStatus = "Looking for a quest I can do… (\(passSeen.count) quests looked at)"
        scrollCheck = (v.hits, true)
        if listStale == 2 { await dragScroll(win, down: true) } else { await scroll(win, down: true, ticks: 11) }
        await settle()
    }

    /// Quest list → map: scroll to the top, then tap the back arrow above the first card.
    private func leaveQuestList(_ v: QuestView, _ win: SCWindow) async {
        listLeaving += 1
        if listLeaving > 6 { snapshot("cant-leave-quest-list"); note("Still on the quest list — trying again."); listLeaving = 0 }
        if listLeaving == 4 { dismiss(win); await settle(); return }        // try Esc
        if let b = v.back { await press(b, in: win); await settle(); return }
        let p = backArrowPoint(v.hits)
        await tapAt(p.x, p.y, in: win)
        await settle()
    }

    /// A trade quest worth keeping (Trader+): "Trade with ≤ X people", and — unless turned off — open to any username.
    /// "Trade with 7 people 69 Trade" → "Trade with 7 people" (drops the next line's text the read picked up).
    func tidyTradeTitle(_ t: String) -> String {
        guard t.lowercased().hasPrefix("trade"), let p = t.range(of: "people", options: .caseInsensitive) else { return t }
        if t.range(of: "whose", options: .caseInsensitive) != nil,
           let open = t.firstIndex(where: { $0 == "\"" || $0 == "“" }),
           let close = t[t.index(after: open)...].firstIndex(where: { $0 == "\"" || $0 == "”" }) {
            return String(t[...close])
        }
        return String(t[..<p.upperBound])
    }

    func goodTrade(_ title: String) -> Bool {
        let l = title.lowercased()
        guard l.hasPrefix("trade"), let n = firstNumber(title), n <= tradeMaxPeople else { return false }
        if tradeAnyName && (l.contains("username") || l.contains("whose") || l.contains("starts with") || l.contains("start with")) { return false }
        return true
    }

    /// Soundmap's Trader+ re-roll popup: "You have unlimited quest re-rolls / while super trader booster is active"
    /// and a green "Re-roll" button right under the text (the quest page's own Re-roll button sits much lower).
    nonisolated static func unlimitedRerollPopup(_ hits: [TextHit]) -> (text: TextHit, button: TextHit?)? {
        let lines = hits.filter { h in
            let q = squash(h.text)
            return q.contains("unlimitedquestre") || q.contains("unlimitedrer") || q.contains("supertrader") || q.contains("boosterisactive")
        }
        guard let top = lines.max(by: { $0.box.midY < $1.box.midY }), let low = lines.min(by: { $0.box.midY < $1.box.midY }) else { return nil }
        let button = hits.filter { h in
            squash(h.text) == "reroll" && h.box.midY < low.box.midY - 0.01 && h.box.midY > low.box.midY - 0.25 && h.box.midY > 0.1
        }.max(by: { $0.box.midY < $1.box.midY })
        return (top, button)
    }

    /// Title of the open quest from a quick read: the top "Merge…/Trade…/Acquire…" line plus its wrapped lines.
    nonisolated static func quickQuestTitle(_ hits: [TextHit]) -> String {
        let starts = ["merge", "trade", "acquire", "collect", "evolve", "select", "pull", "get ", "open ", "claim"]
        guard let t = hits.filter({ h in h.box.midY > 0.7 && h.box.minX < 0.3 && starts.contains { h.low.hasPrefix($0) } })
            .max(by: { $0.box.midY < $1.box.midY }) else { return "" }
        var lines = [t]
        for h in hits.sorted(by: { $0.box.midY > $1.box.midY })
        where h.box.midY < lines.last!.box.midY && h.box.midY > lines.last!.box.midY - 0.04 && h.box.minX < 0.15 && lines.count < 3 {
            lines.append(h)
        }
        return lines.map(\.text).joined(separator: " ")
    }

    /// Trader+: after a re-roll, keep re-rolling with quick reads (~20 ms) while each new quest is clearly not a
    /// keeper, instead of a full screen read per re-roll. Anything else (a keeper, a popup, another page, no change)
    /// goes back to the normal loop, which double-checks with the accurate read.
    private func fastRerolls(_ q: QuestRow, button: TextHit, win: SCWindow, from firstTitle: String) async {
        var last = squash(firstTitle)
        var pending = ""
        var since = Date()
        while running, traderPlus, !rerollBlocked, rerolls < maxRerolls {
            try? await Task.sleep(for: .milliseconds(50))
            guard let (_, img) = try? await grab() else { return }
            let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img, fast: true)) ?? [] }.value
            // Trader+ popup ("unlimited quest re-rolls…"): its green Re-roll button is what re-rolls the quest.
            if let p = Engine.unlimitedRerollPopup(hits) {
                guard let b = p.button else { return }                    // can't see the button: normal loop handles it
                if Date().timeIntervalSince(lastPopupRerollAt) > 0.8 {
                    if !sawUnlimitedPopup { sawUnlimitedPopup = true; note("✓ Trader+ confirmed by Soundmap (unlimited quest re-rolls) — tapping Re-roll on its popup each time") }
                    lastPopupRerollAt = Date(); lastRerollAt = Date(); since = Date()
                    await press(b, in: win)
                }
                continue
            }
            guard hits.contains(where: { squash($0.text).hasSuffix("reroll") && $0.box.midY < 0.2 }) else { return }
            if hits.contains(where: { $0.low.contains("re-rolls") || $0.low.contains("are you sure") || $0.low.contains("unlock now") || $0.low.contains("unlimited") }) { return }
            let t = Engine.quickQuestTitle(hits)
            let k = squash(t)
            if k.isEmpty || k == last {
                pending = ""
                if Date().timeIntervalSince(since) > 2.0 { return }      // didn't change: let the normal loop retry
                continue
            }
            if k != pending { pending = k; continue }                    // read it twice so it has settled
            // A new quest has loaded. Anything that could be a keeper goes back for an accurate read.
            let l = t.lowercased()
            if k.contains("radewith") || l.hasPrefix("trade") {
                let n = firstNumber(t) ?? 0
                let lettered = l.contains("user") || l.contains("whose") || l.contains("start")
                if n == 0 || n <= tradeMaxPeople && !(tradeAnyName && lettered) { return }
            }
            rerolls += 1; rerollsDone += 1; lifeRerolls += 1
            lastRerollAt = Date(); lastRerollTitle = t
            rerollPopupStrikes = 0
            last = k; pending = ""; since = Date()
            if rerolls % 10 == 0 { note("Re-rolling \(q.artist) — \(rerolls)") }
            questStatus = "Re-rolling \(q.artist)… \(rerolls)"
            await press(button, in: win)
        }
    }

    private func reroll(_ v: QuestView, _ q: QuestRow, _ win: SCWindow, _ why: String) async -> Bool {
        guard traderPlus, !rerollBlocked, rerolls < maxRerolls,
              let r = v.hits.first(where: { squash($0.text).hasSuffix("reroll") && $0.box.midY < 0.2 }) else { return false }
        // Same title as the last re-roll's? The new quest hasn't loaded yet — wait for it instead of tapping again.
        let title = v.title ?? ""
        if rerolls > 0, title == lastRerollTitle, Date().timeIntervalSince(lastRerollAt) < 1.5 { return true }
        if rerolls > 0 && title != lastRerollTitle { rerollPopupStrikes = 0 }   // the last re-roll worked
        rerolls += 1; rerollsDone += 1; lifeRerolls += 1
        lastRerollAt = Date(); lastRerollTitle = title; noSongsSeenAt = nil
        if rerolls == 1 || rerolls % 10 == 0 { note("Re-rolling \(q.artist) (\(why)) — \(rerolls)") }
        questStatus = "Re-rolling \(q.artist)… \(rerolls)"
        questNeeds = nil
        await press(r, in: win)
        qphase = .filling(taps: 0, scrolls: 0)
        await fastRerolls(q, button: r, win: win, from: title)
        return true
    }

    /// Trader+ and re-rolls left, but the Re-roll button wasn't read this time: true while it's still worth waiting
    /// (up to 3 s) for it to show, so a doable re-roll isn't given up on.
    private func waitForReroll(_ q: QuestRow, _ now: Date) async -> Bool {
        guard traderPlus, !rerollBlocked, rerolls < maxRerolls else { noSongsSeenAt = nil; return false }
        if noSongsSeenAt == nil { noSongsSeenAt = now }
        if now.timeIntervalSince(noSongsSeenAt!) < 3 { questStatus = "\(q.artist): not enough songs — looking for Re-roll…"; return true }
        snapshot("reroll-not-found")
        note("⚠︎ \(q.artist): couldn't see the Re-roll button for 3 s — leaving the quest for now")
        noSongsSeenAt = nil
        return false
    }

    /// Double XP: the map banner ("DOUBLE XP HOUR · 08:36:44 Left") switches the XP multiplier on for that long, and
    /// the info popup about it ("During the double XP event…") is closed with Got it! True when it pressed something.
    func watchDoubleXP(_ hits: [TextHit], _ win: SCWindow) async -> Bool {
        if hits.contains(where: { $0.low.contains("double xp event") || $0.low.contains("double amount the xp") || $0.low.contains("base level xp") }),
           let ok = hits.first(where: { $0.low.hasPrefix("got it") }) {
            unknownSince = nil
            if !XPTracker.shared.doubleActive { XPTracker.shared.sawDoubleXP(left: nil) }
            note("✴️ Double XP event info — pressing Got it!")
            await press(ok, in: win); await settle(); return true
        }
        if let left = XPTracker.doubleXPBanner(hits) {
            let x = XPTracker.shared
            if x.sawDoubleXP(left: left) {
                planDoubleXPSwitch()
                note("✴️ Double XP is on\(left.map { " for \(Int($0) / 3600) h \(Int($0) % 3600 / 60) min" } ?? "") — XP counts \(x.multiplierText) until it ends")
            }
        }
        return false
    }

    /// Double XP just started: switch modes if you chose that in Settings (switched back when it ends).
    func planDoubleXPSwitch() {
        guard running, doubleXPSwitch != "keep", let target = Mode(rawValue: doubleXPSwitch.capitalized), target != mode else { return }
        let from = mode
        DispatchQueue.main.async { [self] in
            guard running else { return }
            modeBeforeDoubleXP = from
            stop("Double XP: switching from \(from.rawValue) to \(target.rawValue) for the event.")
            mode = target; start()
        }
    }

    /// A song card right after an event's "You found …" screen is that event's prize: save it to Event rewards.
    /// True when it was one (so it isn't counted as a paid drop).
    @discardableResult
    func noteEventSong(_ s: Screen, _ img: CGImage?) -> Bool {
        // Only a card that replaces the event screen itself counts: seen within 4 s of it, with no drop opened since.
        guard let f = eventFound, Date().timeIntervalSince(eventSeenAt) < 4, eventSeenAt > dropOpenedAt, s.title != nil else { return false }
        let name = "\(s.title ?? "?") — \(s.artist ?? "?")"
        let pic = eventPicture ?? img.flatMap { EventRewards.savePicture($0) }
        let r = EventReward(id: UUID().uuidString, date: Date(), event: f.event, found: f.item.isEmpty ? nil : f.item,
                            prize: name, amount: nil, kind: "song", file: pic?.file, tint: pic?.tint ?? "#E0453A")
        eventRewards.insert(r, at: 0); EventRewards.write(eventRewards)
        QuestLog.add(["event": "event-reward", "name": f.event, "found": f.item, "prize": name, "rarity": s.rarity ?? ""])
        note("🎁 \(f.event) event: won a song — \(name) [\(s.rarity ?? "?")] — saved to Stats")
        eventFound = nil; eventPicture = nil
        return true
    }

    /// Seasonal event screens: Continue past "You found …", note the prize and Collect it. True when one was on screen.
    func eventRewardTick(_ quickHits: [TextHit], _ img: CGImage, _ win: SCWindow) async -> Bool {
        guard EventScreen.read(quickHits) != nil else { eventUnknownSince = nil; return false }
        unknownSince = nil
        let now = Date()
        if now.timeIntervalSince(eventPressAt) < 2.5 { return true }       // the last tap is still taking effect
        // Drops reads the screen quickly (and roughly): read an event screen properly before noting the prize.
        let full = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img)) ?? [] }.value
        let hits = full.isEmpty ? quickHits : full
        lastFrame = (img, hits)
        // The prize can be a song: its card fades in over the event screen. Once it's a plain song card, the normal
        // card handling takes it (and it's saved as this event's prize there).
        guard let ev = EventScreen.read(hits) else { return false }
        eventSeenAt = now
        switch ev.page {
        case .found(let item):
            eventUnknownSince = nil
            if eventFound?.item != item || now.timeIntervalSince(eventFound!.at) > 60 {
                note("🎁 \(ev.event) event: found \(item.isEmpty ? "a prize" : item) — continuing")
                eventPicture = EventRewards.savePicture(img)
            }
            eventFound = (ev.event, item, now)
            questStatus = "\(ev.event) event: opening the \(item.isEmpty ? "prize" : item)…"
        case .won(let prize):
            eventUnknownSince = nil
            let name = prize.isEmpty ? "a prize" : prize
            let dup = eventRewards.first.map { $0.prize == name && now.timeIntervalSince($0.date) < 30 } ?? false
            if !dup {
                let pic = eventPicture ?? EventRewards.savePicture(img)
                let found = eventFound.flatMap { now.timeIntervalSince($0.at) < 120 ? $0.item : nil }
                let r = EventReward(id: UUID().uuidString, date: now, event: ev.event, found: found, prize: name,
                                    amount: firstNumber(name), kind: EventScreen.kind(of: name), file: pic?.file, tint: pic?.tint ?? "#E0453A")
                eventRewards.insert(r, at: 0)
                if eventRewards.count > 500 { eventRewards = Array(eventRewards.prefix(500)) }
                EventRewards.write(eventRewards)
                // Coins won here land in the balance: credit them so the next drop's cost check isn't thrown off.
                if r.kind == "coins", let a = r.amount, mode == .drops { pendingSale += a }
                QuestLog.add(["event": "event-reward", "name": ev.event, "found": found ?? "", "prize": name])
                note("🎁 \(ev.event) event: won \(name)\(found.map { " from the \($0)" } ?? "") — saved to Stats, collecting")
                notify(.rare, "🎁 \(ev.event) reward", "You won \(name)")
                eventPicture = nil; eventFound = nil
            }
            questStatus = "\(ev.event) event: collecting \(name)…"
        case .unknown:
            if eventUnknownSince == nil {
                eventUnknownSince = now
                note("🎁 \(ev.event) event screen the bot doesn't know yet — \(ev.button.map { "pressing \($0.text)" } ?? "waiting")")
                snapshot("event-screen")
            }
            if ev.button == nil, now.timeIntervalSince(eventUnknownSince!) > 20 {
                eventUnknownSince = now.addingTimeInterval(600)
                notify(.stuck, "\(ev.event) event screen", "The bot doesn't know this event screen — close it to let it continue.")
            }
        }
        guard let b = ev.button else { return true }
        eventPressAt = now
        if await press(b, in: win) { await settle() }
        return true
    }

    private func onQuestDetail(_ v: QuestView, _ win: SCWindow, _ now: Date, _ moved: Bool?) async {
        guard let q = currentQuest else { await goBack(v, win); return }

        switch qphase {
        case .afterMerge:
            finishQuest()
            await goBack(v, win)

        case .confirming(let since):
            if let o = v.openButton, now.timeIntervalSince(since) > 3 {
                await press(o, in: win); qphase = .confirming(since: now); await settle()
            } else if now.timeIntervalSince(since) > 12 {
                abandon(q, "the merge popup never appeared"); await goBack(v, win)
            }

        case .filling(let taps, let scrolls):
            let title = v.title ?? ""
            let lowTitle = title.lowercased()
            if claimVisit && v.openButton == nil && lowTitle.hasPrefix("merge") && claimWaitStart.map({ now.timeIntervalSince($0) > 1.5 }) == true
                && v.hits.contains(where: { $0.low == "filters" || $0.low.contains("no songs to merge") }) {
                // The ✓ on the list was a misread: this is an ordinary merge quest still waiting for songs. Work it normally.
                note("\(q.artist): not finished after all (the ✓ was misread) — working on the quest instead")
                falseReady[q.key] = now
                claimVisit = false; claimWaitStart = nil; claimScrolled = false
                questTitle = "\(q.artist) — \(title)"; questNeeds = firstNumber(title); questNeeded = questNeeds ?? 0
            }
            if claimVisit && v.openButton == nil {
                // The unlock banner takes a moment to load: wait up to 7 s, scrolling once halfway in case the
                // banner sits below the fold, before giving up on this claim.
                if claimWaitStart == nil { claimWaitStart = now; claimScrolled = false }
                let waited = now.timeIntervalSince(claimWaitStart!)
                if waited > 3.5 && !claimScrolled {
                    claimScrolled = true; questStatus = "Looking further down for \(q.artist)'s unlock button…"
                    await scroll(win, down: true, ticks: 8); await settle(); return
                }
                if waited < 7 { questStatus = "Waiting for \(q.artist)'s reward to load…"; return }
                note("\(q.artist): no unlock button appeared — will check again later")
                snapshot("claim-no-unlock")
                claimVisit = false; claimWaitStart = nil; claimScrolled = false
                abandon(q, "reward not ready yet"); await goBack(v, win); return
            }
            if v.openButton == nil { openSeenAt = nil }
            if let o = v.openButton {
                // Hold for 1 s on the ready-to-unlock page so the screen is complete before opening it.
                if openSeenAt == nil { openSeenAt = now }
                if now.timeIntervalSince(openSeenAt!) < 1.0 { questStatus = "Unlocking \(q.artist) in a moment…"; return }
                openSeenAt = nil
                claimVisit = false; claimWaitStart = nil
                note(lowTitle.hasPrefix("trade") ? "\(q.artist): trade quest complete — unlocking" : "All songs added for \(q.artist) — unlocking")
                if lowTitle.hasPrefix("trade") { claimingTrade = true }
                await press(o, in: win)
                qphase = .confirming(since: now)
                await settle(); return
            }
            if isIgnored(q) || lowTitle.hasPrefix("evolve shiny") || lowTitle.hasPrefix("select a shiny")
                || (q.artist == "Current quest" && lowTitle.contains("shiny songs") && lowTitle.contains("letter")) {
                abandon(q, "it's one of the special Radiant / Weekly Shiny quests"); await goBack(v, win); return
            }
            // Just re-rolled and the page's Re-roll button isn't readable (the popup is opening/closing over it):
            // wait for the new quest instead of giving up on it.
            if traderPlus && !rerollBlocked && now.timeIntervalSince(max(lastRerollAt, lastPopupRerollAt)) < 3,
               !v.hits.contains(where: { squash($0.text).hasSuffix("reroll") && $0.box.midY < 0.2 }) {
                questStatus = "Re-rolling \(q.artist)…"; return
            }
            // Trader+ with "finish doable quests first": a merge quest is tried first. If there turn out to be
            // too few songs, it's marked and re-rolled on the next visit.
            lastDetailTitle = title
            let hopeless = QuestStats.shared.hopeless(title)
            if hopeless.0 && traderPlus && lastHopelessNote != q.key {
                lastHopelessNote = q.key
                note("🧠 \(q.artist): you've rarely had songs for “\(title)” (\(hopeless.1) tries) — re-rolling it straight away")
            }
            let finishFirst = traderPlus && traderFinishFirst && lowTitle.hasPrefix("merge") && skipKind[q.key] != "reroll" && !hopeless.0
            if finishFirst && taps == 0 && scrolls == 0 && rerolls == 0 && lastFinishFirstNote != q.key {
                lastFinishFirstNote = q.key
                note("\(q.artist): finishing “\(title)” first (Trader+ re-rolls it only if you don't have the songs)")
            }
            // Trader+: re-roll every quest until it becomes "Trade with ≤ X people".
            if traderPlus && !rerollBlocked && !finishFirst {
                // (Also look at every header line, in case the "whose username starts with" part wrapped away from the title.)
                let lettered = v.hits.contains { $0.box.midY > 0.7 && ($0.low.contains("username") || $0.low.hasPrefix("whose") || $0.low.hasPrefix("starts with")) }
                if goodTrade(title) && !(tradeAnyName && lettered) {
                    keptTrades.insert(QuestKeyBook.canonical(artist: q.artist, requirement: title)); tradeQuestsOpen = keptTrades.count
                    note("✓ \(q.artist): “\(tidyTradeTitle(title))” — kept\(rerolls > 0 ? " after \(rerolls) re-roll\(rerolls == 1 ? "" : "s")" : "")")
                    rerollsStreak = 0
                    abandon(q, "trade quest kept"); await goBack(v, win); return
                }
                if await reroll(v, q, win, "want Trade with ≤ \(tradeMaxPeople) people\(tradeAnyName ? ", any username" : "")") { return }
            }
            // Trade quest (as listed, or after a re-roll)
            if lowTitle.hasPrefix("trade") {
                let n = firstNumber(title) ?? 99
                if n > tradeMaxPeople, await reroll(v, q, win, "needs \(n) people, want ≤ \(tradeMaxPeople)") { return }
                if n <= tradeMaxPeople { note("✓ \(q.artist) is now “\(title)” — your trades will count toward it") }
                abandon(q, n <= tradeMaxPeople ? "trade quest kept" : "trade quest needs \(n) people"); await goBack(v, win); return
            }
            let needs = v.required ?? questNeeds
            questNeeds = needs
            if let r = v.headerRarity, isKept(r) {
                if taps == 0, await reroll(v, q, win, "needs \(r) songs") { return }
                abandon(q, "it uses \(r) songs, which are on your never-sell list"); await goBack(v, win); return
            }
            if v.noSongs {
                if await reroll(v, q, win, "no matching songs") { return }
                // Trader+: one read that missed the Re-roll button (the list still moving, a popup fading) isn't a reason
                // to back out — keep looking for it for a few seconds and re-roll right here.
                if await waitForReroll(q, now) { return }
                if finishFirst { abandon(q, "you don't have matching songs"); skipKind[q.key] = "reroll"; await goBack(v, win); return }
                abandon(q, "you don't have matching songs"); await goBack(v, win); return
            }
            if let o = v.openButton {
                note("All \(needs.map(String.init) ?? "") songs added for \(q.artist) — unlocking")
                await press(o, in: win)
                qphase = .confirming(since: now)
                await settle(); return
            }
            guard let n = needs else { abandon(q, "I couldn't read how many songs it needs"); await goBack(v, win); return }
            if let left = v.toUnlock { questAdded = max(0, n - left); questNeeded = n }
            // Keep going past n taps while the game's own "N more songs to unlock" is still falling.
            let allowance = v.toUnlock.map { taps + $0 + 1 } ?? (n + 2)
            if taps >= max(n + 2, min(allowance, n + 8)) {
                // Not enough songs after all: with Trader+ swap the quest for a new one here instead of leaving it
                // (nothing has been merged — the added songs stay in your collection).
                if await reroll(v, q, win, "not enough songs (\(questAdded) of \(n))") { return }
                if await waitForReroll(q, now) { return }
                snapshot("quest-not-unlocking")
                abandon(q, "not enough eligible songs — \(v.toUnlock.map { "still \($0) more needed" } ?? "it still wasn't ready to unlock") (nothing merged)")
                if finishFirst { skipKind[q.key] = "reroll" }
                await goBack(v, win); return
            }
            if let row = cheapestFirst(v.rows.filter { usable($0) }) {
                questStatus = "\(q.artist): adding songs \(taps + 1)/\(n)"
                questTitle = q.artist == "Current quest" ? q.requirement : "\(q.artist) — \(q.requirement)"
                questAdded = v.toUnlock.map { max(0, n - $0) } ?? (taps + 1); questNeeded = n
                await tapAt(0.885, row.tapY, in: win)
                // Keep adding in a tight loop with quick reads instead of a full cycle per song.
                let done = await fastFill(need: n, taps: taps + 1, win: win)
                qphase = .filling(taps: done, scrolls: 0)
                return
            }
            if scrolls >= 3 || (scrolls > 0 && moved == false) {
                if await reroll(v, q, win, "not enough songs (found \(taps) of \(n))") { return }
                if await waitForReroll(q, now) { return }
                abandon(q, "not enough eligible songs (found \(taps) of \(n))")
                if finishFirst { skipKind[q.key] = "reroll"; note("\(q.artist): will re-roll this quest on the next visit (Trader+)") }
                await goBack(v, win); return
            }
            scrollCheck = (v.hits, true)
            await scroll(win, down: true, ticks: 8)
            qphase = .filling(taps: taps, scrolls: scrolls + 1)
            await settle()

        default:
            await goBack(v, win)
        }
    }

    // MARK: helpers

    private func due(_ key: String, _ now: Date) -> Bool {
        guard let t = triedAt[key] else { return true }
        if skipKind[key] == "reroll" && traderPlus && !rerollBlocked { return now.timeIntervalSince(t) > 3 }   // couldn't finish it: re-roll it now
        if skipKind[key] == "nosongs" {
            // No matching songs last time: only worth another look once a new song has arrived (or after 15 min).
            return inventoryChangedAt > t || now.timeIntervalSince(t) > 15 * 60
        }
        if questRetryMin == 0 { return t < passStartedAt }     // Constant: once per pass through the list
        return now.timeIntervalSince(t) > Double(questRetryMin) * 60
    }

    /// Cheapest quest first: fewest songs to merge, then closest to the artist's next tier, then top of the list.
    /// Trade quests that only get opened to re-roll (Trader+) go after merges.
    func questCost(_ q: QuestRow) -> Double {
        let songs = q.kind == "merge" ? Double(firstNumber(q.requirement) ?? 40) : 60
        let tier = Double(q.moreToTier ?? 20)
        // Kinds of merge quest you rarely have songs for go later in the order (learned from past quests).
        let learned = q.kind == "merge" ? (QuestStats.shared.failRate(q.requirement) ?? 0) * 2500 : 0
        return songs * 100 + tier + learned + Double(1 - q.hit.box.midY)
    }

    private func finishQuest() {
        guard let q = currentQuest else { qphase = .navigate; return }
        if q.artist != "Current quest" { lastQuestArtist = q.artist }
        lastQuestMore = q.moreToTier
        lastQuestFinishedAt = Date(); lastFinishedKey = q.key
        let n = claimingTrade ? 0 : (questNeeds ?? 0)
        questsDone += 1; lifeQuests += 1
        if notifyEveryQuests > 0, lifeQuests % notifyEveryQuests == 0 {
            notify(.milestone, "✓ \(lifeQuests) quests completed", "\(questsDone) this run · \(fmt(lifeMerged)) songs merged in total")
        }
        songsMerged += n; lifeMerged += n
        note(claimingTrade ? "✓ Quest done: claimed \(q.artist)'s reward" : "✓ Quest done: merged \(n) songs for \(q.artist)")
        ArtistBook.shared.questDone(q.artist)
        XPTracker.shared.add(XP.quest, "Quests", "Quest: \(q.artist)")
        QuestLog.add(["event": "done", "artist": q.artist, "quest": q.requirement, "title": lastDetailTitle, "kind": claimingTrade ? "trade" : "merge",
                      "songs": n, "rerolls": rerolls])
        if !claimingTrade && !lastDetailTitle.isEmpty { QuestStats.shared.add(lastDetailTitle, failed: false) }
        lastDetailTitle = ""
        claimingTrade = false
        questTitle = ""; questAdded = 0; questNeeded = 0
        publishWidget(force: true)
        currentQuest = nil
        qphase = .navigate
        if stopAfterQuests > 0 && questsDone >= stopAfterQuests {
            stop("Schedule: finished \(questsDone) quests — stopped.")
        }
    }

    private func abandon(_ q: QuestRow, _ why: String) {
        triedAt[q.key] = Date()
        if why.contains("don't have matching songs") || why.contains("not enough eligible songs") { skipKind[q.key] = "nosongs" }
        else { skipKind[q.key] = nil }
        claimingTrade = false; claimVisit = false; claimWaitStart = nil
        questTitle = ""; questAdded = 0; questNeeded = 0
        if why != "trade quest kept" { questsSkipped += 1; note("Skipping \(q.artist): \(why)") }
        QuestLog.add(["event": why == "trade quest kept" ? "kept-trade" : "skipped", "artist": q.artist, "quest": q.requirement,
                      "title": lastDetailTitle, "why": why, "rerolls": rerolls])
        if QuestStats.isNoSongs(why) && !lastDetailTitle.isEmpty { QuestStats.shared.add(lastDetailTitle, failed: true) }
        lastDetailTitle = ""
        noSongsSeenAt = nil
        currentQuest = nil
        qphase = .navigate
    }

    /// A song card shown after a merge or trade: count it in your collection stats.
    private func recordReceived(_ s: Screen) {
        inventoryChangedAt = Date()
        let r = s.rarity ?? "Unknown", g = s.genre ?? "Unknown"
        rarityCounts[r, default: 0] += 1
        genreCounts[g, default: 0] += 1
        let isKeptR = isKept(r)
        if isNewArtist(s.artist) { XPTracker.shared.add(XP.newArtist, "Quests", "New artist: \(s.artist ?? "?")") }
        noteEventSong(s, lastFrame?.0)
        note("\(isKeptR ? "★ " : "")Collecting \(s.title ?? "?") — \(s.artist ?? "?") [\(r) · \(g)]")
        if isKeptR { notify(.rare, "★ \(r) received!", "\(s.title ?? "?") — \(s.artist ?? "?")") }
        let p = Pull(t: Date().timeIntervalSince1970, cost: 0, rarity: r, genre: g,
                     title: s.title ?? "", artist: s.artist ?? "", sell: s.sellValue, action: "received")
        history.append(p); History.append(p)
        if let k = songKey(s.title, s.artist) { knownSongs.insert(k) }
        // An artist skipped because nothing of theirs could be sold now has a Common/Uncommon song: their quests
        // are back on (the bot can sell it to make room when the catalog is full).
        if let a = s.artist, ["common", "uncommon"].contains(r.lowercased()), completeArtists.contains(squash(a)),
           ArtistBook.shared.note(a)?.noSellableAt != nil {
            completeArtists.remove(squash(a))
            note("🧠 \(a): got a \(r) song they can spare — their quests are back on")
        }
    }

    func goBackPublic(_ v: QuestView, _ win: SCWindow) async { await goBack(v, win) }

    /// Adds songs one after another using quick reads (~10 ms each). Waits for the list to stop
    /// moving between taps (the "Filters" row settles), only taps rows below Filters whose rarity is
    /// readable and not on the never-sell list, and stops as soon as the quest can be unlocked.
    func fastFill(need: Int, taps start: Int, win: SCWindow) async -> Int {
        var taps = start
        var lastY: CGFloat = -1
        var lastTapRow: CGFloat = -1
        let deadline = Date().addingTimeInterval(max(8, Double(need) * 0.9))
        try? await Task.sleep(for: .milliseconds(90))
        while running && taps < need + 8 && Date() < deadline {
            guard let (_, img) = try? await grab() else { break }
            let hits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img, fast: true)) ?? [] }.value
            if hits.contains(where: { $0.low.contains("unlock now") || $0.low.contains("are you sure") || $0.low.contains("no songs") }) { break }
            guard let f = hits.first(where: { $0.low == "filters" }) else { break }
            var bannerLeft: Int?
            if let h = hits.first(where: { $0.low.contains("more song") && $0.low.contains("unlock") }), let left = firstNumber(h.text) {
                bannerLeft = left
                questAdded = max(0, need - left)
                if left == 0 { break }
            }
            if abs(f.box.midY - lastY) > 0.002 {                 // still moving: look again
                lastY = f.box.midY
                try? await Task.sleep(for: .milliseconds(35)); continue
            }
            // Accurate read of just the song list (below and including Filters) — exact chips for the shiny check.
            let roi = CGRect(x: 0, y: 0.04, width: 1, height: max(0.05, min(f.box.maxY + 0.02, 0.95) - 0.04))
            let listHits = await Task.detached(priority: .userInitiated) { (try? recognizeText(in: img, region: roi)) ?? [] }.value
            let catsCopy = self.cats
            let found = await Task.detached(priority: .userInitiated) { addableRows(listHits, cats: catsCopy, image: img) }.value
            let rows = found.filter { usable($0) }
            // Autoclick: tap several songs in one burst. Every one was just read and checked (rarity, never-sell,
            // shiny chip, remembered shinies). They're tapped top to bottom: an added song moves up above Filters,
            // which only shifts the rows above it, so the rows still to tap stay where they were read.
            // Never more than both the game's own count and need − taps (taps ≥ songs really added), so a burst can't overshoot.
            let left = min(bannerLeft ?? Int.max, need - taps)
            if autoAddSongs, rows.count >= 2, left >= 2 {
                let rank = ["common": 0, "uncommon": 1, "rare": 2]
                let pick = rows.sorted { a, b in
                    let ra = rank[a.rarity.lowercased()] ?? 3, rb = rank[b.rarity.lowercased()] ?? 3
                    return ra != rb ? ra < rb : a.tapY > b.tapY
                }.prefix(min(left, 6)).sorted { $0.tapY > $1.tapY }
                for (i, r) in pick.enumerated() {
                    if i > 0 { try? await Task.sleep(for: .milliseconds(clickSpeed.burstGap)) }
                    guard running else { break }
                    await tapAt(0.885, r.tapY, in: win)
                    taps += 1
                    questStatus = "Adding songs \(min(taps, need))/\(need) (autoclick)"
                }
                lastTapRow = -1; lastY = -1
                try? await Task.sleep(for: .milliseconds(max(120, clickSpeed.burstGap)))
                continue
            }
            guard let row = cheapestFirst(rows) else { break }
            // Same spot as the last tap and the list hasn't changed yet: give it a moment.
            if abs(row.tapY - lastTapRow) < 0.004, abs(f.box.midY - lastY) < 0.002, taps > start {
                lastTapRow = -1; try? await Task.sleep(for: .milliseconds(60)); continue
            }
            await tapAt(0.885, row.tapY, in: win)
            taps += 1
            questStatus = "Adding songs \(min(taps, need))/\(need)"
            lastTapRow = row.tapY; lastY = -1
            try? await Task.sleep(for: .milliseconds(80))
        }
        return taps
    }

    private func goBack(_ v: QuestView, _ win: SCWindow) async {
        leftDetailAt = Date()
        if let b = v.back { await press(b, in: win) }
        else if let t = v.trade { await tapAt(0.045, t.box.midY, in: win) }   // back arrow sits on the Trade row
        else { let p = backArrowPoint(v.hits); await tapAt(p.x, p.y, in: win) }
        await settle()
    }

    /// Give the game time to finish its animation before the next read (so we never tap a stale position).
    func settle() async { try? await Task.sleep(for: .milliseconds(speed.settleMs)) }

    func tapAt(_ x: CGFloat, _ y: CGFloat, in win: SCWindow) async {
        await press(TextHit(text: "", box: CGRect(x: x, y: y, width: 0, height: 0)), in: win)
    }

    /// Scroll the game window. Direction self-corrects if the system flips it.
    func scroll(_ win: SCWindow, down: Bool, ticks: Int = 4) async {
        lastScrollAt = Date(); lastTapAt = Date(); tapKey = lastQuickKey
        // Scroll-wheel events go to whatever window is under the pointer, so the game has to be in front
        // (a tap already brings it forward; a scroll used to land on this app's window instead).
        let f = win.frame
        let p = CGPoint(x: f.midX, y: f.minY + f.height * 0.55)
        let step = Int32(45 * (down ? scrollSign : -scrollSign))
        // iPhone Mirroring ignores scrolls and swipes sent in the background (only taps work), so these always use
        // the real mouse — after waiting for a pause in your own use when "Share the mouse" is on.
        await borrowInput(win)
        guard running || !shareMouse else { return }
        await bringGameForward(win, force: true)
        lastSyntheticAt = Date()
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        for _ in 0..<ticks {
            lastSyntheticAt = Date()
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(16))
        }
        giveBack()
    }

    /// The game's process when input should go to it directly (background clicks on and working).
    func bgPid(_ win: SCWindow) -> pid_t? {
        backgroundClicks && !bgFailed && BackgroundInput.available ? win.owningApplication?.processID : nil
    }
    func bgTarget(_ win: SCWindow) -> BackgroundInput.Target? {
        guard let pid = bgPid(win) else { return nil }
        return .init(pid: pid, window: win.windowID, origin: win.frame.origin)
    }
    /// For the split second the game is active it receives the keyboard: hold off while you're typing.
    func waitForTypingPause() async {
        while running && CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) < 0.5 {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Before the bot uses the real mouse/keyboard: wait until you pause (0.8 s without moving, clicking or typing),
    /// and remember where your pointer was and which app you were in. `giveBack()` returns both.
    func borrowInput(_ win: SCWindow) async {
        guard shareMouse else { return }
        giveBackTask?.cancel(); giveBackTask = nil
        while running && userIdleSeconds() < 0.8 {
            if waitingForYouSince == nil {
                waitingForYouSince = Date()
                waitingForYou = true
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        waitingForYouSince = nil
        if waitingForYou { waitingForYou = false }
        guard running, borrowed == nil else { return }
        let gamePid = win.owningApplication?.processID
        let front = NSWorkspace.shared.frontmostApplication
        borrowed = (CGEvent(source: nil)?.location ?? .zero, front?.processIdentifier == gamePid ? nil : front)
    }

    /// After the bot's input: the pointer goes straight back; your app comes back to the front once the bot has
    /// paused for a moment (or at once if you start using the Mac), so a burst of taps doesn't flicker.
    func giveBack() {
        guard shareMouse, let b = borrowed else { return }
        CGWarpMouseCursorPosition(b.point)
        CGAssociateMouseAndMouseCursorPosition(1)
        giveBackTask?.cancel()
        giveBackTask = Task { @MainActor [weak self] in
            for _ in 0..<8 {
                if Task.isCancelled { return }
                if userIdleSeconds() < 0.2 { break }        // you're back: hand over now
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, let self, let b = self.borrowed else { return }
            self.borrowed = nil
            if let app = b.app, !app.isTerminated, !app.isActive { app.activate() }
        }
    }

    /// Makes the game the frontmost app (and waits a moment) when it isn't already.
    func bringGameForward(_ win: SCWindow, force: Bool = false) async {
        guard force || bgPid(win) == nil else { return }     // background mode: leave your front app alone
        guard let pid = win.owningApplication?.processID,
              let app = NSRunningApplication(processIdentifier: pid), !app.isActive else { return }
        app.activate()
        try? await Task.sleep(for: .milliseconds(200))
    }

    /// A finger-style drag on the game (used when the scroll wheel doesn't move a list).
    func dragScroll(_ win: SCWindow, down: Bool) async {
        lastScrollAt = Date(); lastTapAt = Date(); tapKey = lastQuickKey
        await bringGameForward(win)
        // The finger goes down at 22% from the bottom: check that spot like a tap first.
        guard let (img, hits) = lastFrame else { return }
        let start = TextHit(text: "", box: CGRect(x: 0.5, y: down ? 0.22 : 0.68, width: 0, height: 0))
        if let why = SpendGuard.blockReason(tap: start, hits: hits, image: img, allowCoins: mode == .drops) { spendBlocked(why, hit: start); return }
        let f = win.frame
        let top = CGPoint(x: f.midX, y: f.minY + f.height * 0.32), bottom = CGPoint(x: f.midX, y: f.minY + f.height * 0.78)
        await borrowInput(win); guard running || !shareMouse else { return }
        await bringGameForward(win, force: true)
        if down { drag(from: bottom, to: top) } else { drag(from: top, to: bottom) }
        giveBack()
    }

    /// Did the content move after a scroll? (Used to notice the end of a list.)
    private func checkScroll(before: (hits: [TextHit], down: Bool), after: [TextHit]) -> Bool {
        // Only lines that appear exactly once on both screens: a list full of identical "Trade with 9 people"
        // rows otherwise matches a row to a different row at the same height and looks like it didn't move.
        func once(_ hs: [TextHit]) -> [String: TextHit] {
            var c: [String: Int] = [:], m: [String: TextHit] = [:]
            for h in hs where h.text.count >= 4 && h.box.midY < 0.88 && h.box.midY > 0.1 { c[h.text, default: 0] += 1; m[h.text] = h }
            return m.filter { c[$0.key] == 1 }
        }
        let b0 = once(before.hits), a0 = once(after)
        var deltas: [CGFloat] = []
        for (t, a) in a0 { if let b = b0[t] { deltas.append(a.box.midY - b.box.midY) } }
        guard !deltas.isEmpty else { return true }
        let d = deltas.sorted()[deltas.count / 2]
        if abs(d) < 0.01 { return false }
        return true
    }

    private func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
}
