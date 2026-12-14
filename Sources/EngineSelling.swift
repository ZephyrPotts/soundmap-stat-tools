// Soundmap Stat Tools — EngineSelling.swift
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

// MARK: - Sell from Collection (keeps an artist's quests going once their catalog is complete)

enum SellStage: String { case findArtist, artistPage, collection, selecting, backOut }

struct SellJob {
    var artist: String
    var questKey: String?
    var want = 2
    var stage: SellStage = .findArtist
    var selected = 0
    var scrolls = 0
    var started = Date()
    var soldCoins = 0
    var allowRare = false     // second pass: plain Rares (only when switched on in Settings)
}

extension Engine {
    /// Runs one step of the sell-from-collection job. Returns true if it handled this screen.
    func sellJobTick(_ hits: [TextHit], _ v: QuestView, _ img: CGImage, _ win: SCWindow, _ now: Date) async -> Bool {
        guard var job = sellJob else { return false }
        if now.timeIntervalSince(job.started) > 180 {
            note("⚠︎ Selling \(job.artist)'s songs took too long — giving up; their quests will be skipped")
            completeArtists.insert(squash(job.artist)); sellJob = nil; return false
        }
        func save() { sellJob = job }
        let top = hits.filter { $0.box.midY > 0.8 }

        // Confirmation: "Are you sure you want to sell N songs for X coins?"
        if let ask = hits.first(where: { $0.low.contains("want to sell") }) {
            let text = hits.filter { abs($0.box.midY - ask.box.midY) < 0.05 }.map(\.text).joined(separator: " ")
            let n = firstNumber(text)
            if n == job.selected, job.selected > 0, let sell = hits.first(where: { $0.low == "sell" }) {
                let coins = number(in: text.components(separatedBy: "for").last ?? "") ?? 0
                note("Selling \(n!) of \(job.artist)'s songs for \(fmt(coins)) coins")
                soldCount += n!; soldCoins += coins; lifeSold += n!; lifeSoldCoins += coins
                job.soldCoins = coins; job.stage = .backOut; save()
                await press(sell, in: win); await settle()
            } else if let cancel = hits.first(where: { $0.low == "cancel" }) {
                note("⚠︎ Sell popup says \(n.map(String.init) ?? "?") songs but I picked \(job.selected) — cancelling")
                job.stage = .backOut; save()
                await press(cancel, in: win); await settle()
            }
            return true
        }
        // A merge popup still open from before: close it (tap just above the box).
        if v.kind == .confirm {
            let pt = outsidePopupPoint(hits, anchor: hits.first { $0.low.contains("are you sure") }, preferAbove: true)
            await tapAt(pt.x, pt.y, in: win); await settle(); return true
        }
        // "Select to sell" popup after the ⚙
        if let sel = hits.first(where: { $0.low.contains("select to sell") }) {
            job.stage = .selecting; job.selected = 0; job.scrolls = 0; save()
            await press(sel, in: win); await settle(); return true
        }
        // Selection mode: tick songs, then "Sell selected Songs"
        if let sellBtn = hits.first(where: { $0.low.contains("sell selected song") }) {
            if job.stage == .backOut {
                // Already sold: leave selection mode.
                if let done = top.first(where: { $0.low == "done" }) { await press(done, in: win) }
                else { let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win) }
                await settle(); return true
            }
            if job.selected >= job.want {
                job.stage = .selecting; save()
                await press(sellBtn, in: win); await settle(); return true
            }
            let order = job.allowRare ? ["Rare"] : ["Common", "Uncommon"]
            let rows = hits.filter { $0.box.midY > sellBtn.box.maxY + 0.02 && $0.box.midY < 0.85 && $0.text.count <= 14 }
                .compactMap { chip -> (TextHit, String)? in match(chip.text, in: cats.rarities).map { (chip, $0) } }
                .filter { pair in sellable(pair.0, pair.1, hits: hits, img: img, order: order, artist: job.artist) }
                .filter { r in !pickedRows.contains(Int(r.0.box.midY * 200)) }
                .sorted { (order.firstIndex(of: $0.1)!, -$0.0.box.midY) < (order.firstIndex(of: $1.1)!, -$1.0.box.midY) }
            if let (chip, rarity) = rows.first {
                pickedRows.insert(Int(chip.box.midY * 200))
                job.selected += 1; save()
                note("Ticking a \(rarity) song to sell (\(job.selected)/\(job.want))")
                await tapAt(min(chip.box.maxX + 0.05, 0.93), chip.box.midY, in: win)
                await settle(); return true
            }
            if job.scrolls < 3 {
                job.scrolls += 1; save()
                pickedRows.removeAll()
                await scroll(win, down: true); await settle(); return true
            }
            if job.selected > 0 { job.want = job.selected; save(); return true }   // sell what we could tick
            if sellRaresFromCollection && !job.allowRare {
                // No Common/Uncommon to spare: look again from the top for plain (never shiny) Rares.
                job.allowRare = true; job.scrolls = 0; save(); pickedRows.removeAll()
                note("No Common/Uncommon songs of \(job.artist) to spare — looking for plain Rares (Settings → Quests)")
                for _ in 0..<4 { await scroll(win, down: false, ticks: 8) }
                await settle(); return true
            }
            note("⚠︎ No \(job.allowRare ? "Common/Uncommon/Rare" : "Common/Uncommon") songs of \(job.artist) to sell — skipping their quests until one arrives")
            completeArtists.insert(squash(job.artist)); ArtistBook.shared.noSellable(job.artist)
            QuestLog.add(["event": "no-sellable", "artist": job.artist])
            job.stage = .backOut; save()
            let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win); await settle(); return true
        }
        // Collection list (Filters / Faves / Non-faves): back out if done, else tap the ⚙ in the top-right
        if let nf = hits.first(where: { $0.low.hasPrefix("non-fave") && $0.box.midY > 0.8 }) {
            if job.stage == .backOut {
                let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win); await settle(); return true
            }
            job.stage = .collection; save()
            note("Opening sell mode in \(job.artist)'s collection")
            await tapAt(0.928, nf.box.midY, in: win); await settle(); return true
        }
        // Artist page (Fans / Badges / Discography / Your Collection)
        let isArtistPage = hits.contains { $0.low.contains("your collection") || $0.low == "discography" || $0.low.contains("top fans") || $0.low == "badges" || $0.low.contains("quests completed") }
        if isArtistPage && tabButton("map", hits) == nil {
            if job.stage == .backOut {
                let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win); await settle(); return true
            }
            job.stage = .artistPage; save()
            if let c = hits.first(where: { $0.low.contains("your collection") }) {
                await press(c, in: win); await settle(); return true
            }
            if job.scrolls < 8 {
                job.scrolls += 1; save()
                await scroll(win, down: true); await settle(); return true
            }
            note("⚠︎ Couldn't find “Your Collection” on \(job.artist)'s page")
            job.stage = .backOut; save()
            let p = backArrowPoint(hits); await tapAt(p.x, p.y, in: win); await settle(); return true
        }
        // Quest list: done → retry the claim; otherwise tap the artist's name
        if v.kind == .list {
            if job.stage == .backOut {
                if job.soldCoins > 0 || job.selected > 0 {
                    note("✓ Sold \(job.selected) of \(job.artist)'s songs — claiming their quest again")
                    completeArtists.remove(squash(job.artist)); fullCatalog.insert(squash(job.artist))
                    ArtistBook.shared.madeRoom(job.artist, job.selected)
                    QuestLog.add(["event": "made-room", "artist": job.artist, "sold": job.selected, "coins": job.soldCoins])
                    note(sellFullCatalogRewards
                         ? "🧠 Remembered: \(job.artist) is \(job.selected) song\(job.selected == 1 ? "" : "s") from a full catalog — their plain Common/Uncommon/Rare quest rewards will be sold from now on"
                         : "🧠 Remembered: \(job.artist) is \(job.selected) song\(job.selected == 1 ? "" : "s") from a full catalog")
                    if let k = job.questKey { claimTried[k] = nil; triedAt[k] = nil }
                    lastClaimScan = .distantPast
                }
                sellJob = nil; pickedRows.removeAll(); return false
            }
            if let row = v.quests.first(where: { squash($0.artist) == squash(job.artist) }), let a = row.artistHit {
                job.stage = .artistPage; job.scrolls = 0; save()
                note("Opening \(job.artist)'s artist page to sell 2 songs")
                await press(a, in: win); await settle(); return true
            }
            if job.scrolls < 10 {
                job.scrolls += 1; save()
                scrollCheck = (v.hits, true); await scroll(win, down: true); await settle(); return true
            }
            note("⚠︎ Couldn't find \(job.artist) on the quest list — skipping their quests")
            completeArtists.insert(squash(job.artist)); sellJob = nil; return false
        }
        // Quest page (where "No track found" appeared) or map: head back to the quest list
        if v.kind == .detail { await goBackPublic(v, win); return true }
        if v.kind == .map, let q = v.questButton { await press(q, in: win); await settle(); return true }
        return false
    }
}

func fmt(_ n: Int) -> String {
    let f = NumberFormatter(); f.numberStyle = .decimal
    return f.string(from: NSNumber(value: n)) ?? "\(n)"
}

extension Color {
    init(hex: String?) {
        guard let hex, let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), radix: 16) else {
            self = .gray; return
        }
        self = Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}
