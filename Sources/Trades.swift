// Soundmap Stat Tools — Trades.swift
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

// MARK: - Inbox trade offer

struct TradeView {
    var from: String?
    var theirs: [String] = []
    var mine: [String] = []
    var theirTitles: [String] = []
    var myTitles: [String] = []
    var accept: TextHit?
    var decline: TextHit?
    var confirm: TextHit?
    var handshake: CGPoint?          // Vision coords of the 🤝 button in the reaction row
    var myTip = false
    var theirTip = 0
    var myShiny: [ShinyCheck] = []
    var theirShiny: [ShinyCheck] = []

    /// Why this trade isn't fair (nil = fair). Fair = you get at least as many songs, each at least
    /// as rare as what you give; you never add coins; you never give a never-sell rarity. Tips from them are fine.
    func unfairReason(cats: Categories) -> String? {
        let rank = { (r: String) in cats.rarities.firstIndex { $0.name == r } ?? 0 }
        let kept = { (r: String) in cats.rarities.first { $0.name == r }?.keep ?? false }
        if theirs.isEmpty { return "I can't read what they're offering" }
        if myShiny.contains(.shiny) { return "you'd give away a shiny" }
        if myShiny.contains(.unsure) { return "not sure whether your song is a shiny" }
        if myTip { return "it asks you to add coins" }
        if let k = mine.first(where: kept) { return "you'd give away a \(k) (never-trade rarity)" }
        if mine.count > theirs.count { return "you'd give \(mine.count) songs for \(theirs.count)" }
        // A shiny is worth far more than a normal song: their shiny counts as at least the "Shiny" rank
        // (above every normal Common, Uncommon and Rare). Epic, Lyrics and the other special rarities rank higher still.
        let shinyRank = cats.rarities.firstIndex { $0.name == "Shiny" } ?? 3
        let theirRanks = theirs.enumerated().map { i, r in
            i < theirShiny.count && theirShiny[i] == .shiny ? max(rank(r), shinyRank) : rank(r)
        }
        let m = mine.map(rank).sorted(by: >), t = theirRanks.sorted(by: >)
        for (i, x) in m.enumerated() where t[i] < x {
            return "you'd give a \(cats.rarities[x].name) for a \(cats.rarities[t[i]].name)"
        }
        return nil
    }

    var signature: String { (from ?? "") + "|" + theirTitles.joined(separator: ",") + "|" + myTitles.joined(separator: ",") }

    /// "X wants to trade with you and is offering:" / "X requests for a trade and is offering:"
    static func isOfferHeader(_ h: TextHit) -> Bool {
        let t = h.low
        return t.contains("wants to trade") || t.contains("requests for a trade") || t.contains("request for a trade")
            || (t.contains("trade") && t.contains("is offering"))
    }

    static func isInbox(_ hits: [TextHit]) -> Bool {
        hits.contains { TradeView.isOfferHeader($0) }
            || (hits.contains { $0.low == "active" && $0.box.midY > 0.8 } && hits.contains { $0.low == "all" && $0.box.midY > 0.8 })
            || (hits.contains { $0.low == "active" && $0.box.midY > 0.8 } && hits.contains { $0.low.hasPrefix("nothing here yet") })
    }

    init(hits: [TextHit], image: CGImage?, cats: Categories) {
        guard let head = hits.first(where: { TradeView.isOfferHeader($0) }) else { return }
        from = head.text.split(separator: " ").first.map(String.init)
        let give = hits.first { squash($0.text).hasPrefix("youregiving") || squash($0.text).hasPrefix("youaregiving") }
        let giveY = give?.box.midY ?? 0
        var mineChipY: CGFloat?
        for chip in hits where chip.text.count <= 14 && chip.box.midY > 0.08 {
            guard let r = match(chip.text, in: cats.rarities) else { continue }
            let title = hits.filter { $0.box.midY > chip.box.midY + 0.04 && $0.box.midY < chip.box.midY + 0.07 && abs($0.box.minX - chip.box.minX) < 0.06 }
                .min { $0.box.midY < $1.box.midY }?.text ?? "?"
            let sc: ShinyCheck = image.map { shinyCheck(chip, in: $0) } ?? .unsure
            if chip.box.midY > giveY && chip.box.midY < head.box.midY {
                theirs.append(r); theirTitles.append(title); theirShiny.append(sc)
            } else if give != nil && chip.box.midY < giveY {
                mine.append(r); myTitles.append(title); myShiny.append(sc)
                mineChipY = min(mineChipY ?? 1, chip.box.midY)
            }
        }
        accept = hits.first { $0.low == "accept" }
        decline = hits.first { $0.low == "decline" }
        confirm = hits.first { $0.low == "confirm" }
        if let p = hits.first(where: { $0.low == "+" && $0.box.midY < giveY && $0.box.midY > 0.08 }) {
            handshake = CGPoint(x: p.box.midX + 0.132, y: p.box.midY)
        }
        _ = mineChipY   // the 🤝 position is only used when the reaction row's "+" is actually seen
        // Coin tips: a bare number with a gold coin icon beside it.
        if let image {
            for h in hits where h.box.midY > 0.08 && h.text.range(of: #"^[\d,\.]+[kK]?$"#, options: .regularExpression) != nil {
                guard icon(leftOf: h, in: image) == .coin else { continue }
                if h.box.midY < giveY { myTip = true }
                else if h.box.midY < head.box.midY { theirTip += number(in: h.text) ?? 0 }
            }
        }
    }
}

// MARK: - Market (Trade tab) and New Offer page

struct MarketView {
    var yours: Int?
    var newOffer: TextHit?
    static func isMarket(_ hits: [TextHit]) -> Bool {
        hits.contains { squash($0.text).hasPrefix("yours") && $0.box.midY > 0.85 }
            || (hits.contains { $0.low == "new offer" && $0.box.midY < 0.25 } && tabButton("trade", hits) != nil)
    }
    init(hits: [TextHit]) {
        yours = hits.first { squash($0.text).hasPrefix("yours") }.flatMap { number(in: $0.text) }
        newOffer = hits.first { $0.low == "new offer" && $0.box.midY < 0.25 }
    }
}

struct NewOfferView {
    var selected: [String] = []        // rarities already added to the offer
    var selectedChips: [(rarity: String, y: CGFloat)] = []   // where each added song's rarity chip is (top first)
    var selectionKnown = false         // false when scrolled so the offer area isn't visible
    var rows: [SongRow] = []
    var submit: TextHit?
    var title: TextHit?
    static func isNewOffer(_ hits: [TextHit]) -> Bool {
        hits.contains { $0.low.contains("add songs to offer") || $0.low.contains("open for 7 days") }
            || (hits.contains { $0.low.hasSuffix("new offer") && $0.box.midY > 0.8 } && hits.contains { $0.low == "+" && $0.box.minX > 0.75 })
    }
    init(hits: [TextHit], cats: Categories, image: CGImage? = nil) {
        title = hits.first { $0.low.hasSuffix("new offer") && $0.box.midY > 0.8 }
        submit = hits.first { $0.low == "submit offer" }
        rows = addableRows(hits, cats: cats, image: image)
        if let top = hits.first(where: { $0.low.contains("add songs to offer") })?.box.midY,
           let filtersY = hits.first(where: { $0.low == "filters" })?.box.midY {
            selectedChips = hits.filter { $0.box.midY < top && $0.box.midY > filtersY + 0.01 && $0.text.count <= 14 }
                .sorted { $0.box.midY > $1.box.midY }
                .compactMap { h in match(h.text, in: cats.rarities).map { (rarity: $0, y: h.box.midY) } }
            selected = selectedChips.map(\.rarity)
            selectionKnown = true
        }
    }
}
