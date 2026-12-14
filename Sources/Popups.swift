// Soundmap Stat Tools — Popups.swift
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

// MARK: - Popup knowledge

/// What a popup is about, worked out from its words.
enum PopupKind: String {
    case network = "connection problem", maintenance = "server maintenance", update = "update request",
         signIn = "sign-in request", rateApp = "rating request", notEnough = "not enough coins", issue = "error"
}

struct PopupDecision {
    let kind: PopupKind
    let button: TextHit?        // nil: no button the bot may safely press
    let message: String
    var hasButtons = true       // false: nothing under the message looks like a button, so it may just be words on a screen
}

/// What the bot knows about Soundmap's (and iOS's) popups: how to recognise one, which button only closes it,
/// and which buttons it must never press. A popup it doesn't recognise is left alone, never pressed blindly.
enum PopupKnowledge {
    /// Phrases (letters and digits only, lower case) by what they mean. More specific kinds come first.
    static let phrases: [(PopupKind, [String])] = [
        (.network, ["networkrequestfailed", "networkerror", "networkconnection", "nointernet", "nointernetconnection",
                    "noconnection", "connectionlost", "connectionfailed", "connectionerror", "lostconnection",
                    "youreoffline", "youareoffline", "appearstobeoffline", "requesttimedout", "timedout",
                    "couldnotconnect", "couldntconnect", "unabletoconnect", "checkyourconnection", "checkyourinternet",
                    "servernotresponding", "serverisnotresponding", "servererror", "toomanyrequests", "ratelimit",
                    "requestfailed", "failedtofetch", "failedtoload", "couldntload", "couldnotload", "unabletoload",
                    "badgateway", "gatewaytimeout"]),
        (.maintenance, ["maintenance", "serverdown", "serversaredown", "temporarilyunavailable", "serviceunavailable",
                        "underconstruction", "comebacklater"]),
        (.update, ["updaterequired", "newversion", "pleaseupdate", "updateavailable", "updatetheapp", "updatesoundmap",
                   "outdatedversion", "versionisnolongersupported"]),
        (.signIn, ["sessionexpired", "pleaselogin", "pleasesignin", "loggedout", "signedout", "signinagain",
                   "loginagain", "authenticationfailed", "notauthorized", "unauthorized"]),
        (.rateApp, ["enjoyingsoundmap", "rateus", "rateourapp", "leaveareview", "writeareview", "doyouenjoy", "doyoulike"]),
        (.notEnough, ["notenoughcoins", "notenoughdiamonds", "notenoughgems", "insufficientfunds", "insufficientcoins",
                      "youdonthaveenough", "notenoughbalance"]),
        (.issue, ["therewasanissue", "therewasaproblem", "therewasanerror", "somethingwentwrong", "anerroroccurred",
                  "unexpectederror", "pleasetryagain", "tryagainlater", "unabletocomplete", "couldnotcomplete",
                  "couldntcomplete", "limitreached", "alreadyclaimed", "requestcouldnotbe", "operationcouldnotbe"]),
    ]
    /// Short title words that mean an error popup when they stand on their own line ("Error", "Oops!").
    static let titleWords = ["error", "oops", "whoops", "uhoh", "failed", "invalid", "expired", "networkerror", "connectionerror"]
    /// Popups the quest loop already knows and handles its own way (it skips, re-reads or sells after them).
    static let handledElsewhere = ["notrackfound", "questupdated", "changedontheserver", "questunavailable", "nolongeravailable",
                                   "freereroll", "rerollsforall", "unlimitedreroll", "areyousure", "luckyquest"]
    /// Buttons that only close a popup, best first. None of them spends, sells, trades or changes a setting.
    static let safeButtons = ["understood", "ok", "okay", "gotit", "close", "dismiss", "continue", "done", "notnow",
                              "later", "maybelater", "nothanks", "remindmelater", "skip", "tryagain", "retry", "cancel"]
    /// Never pressed by the popup handler, whatever the popup says.
    static let neverPress = ["buy", "purchase", "pay", "spend", "openfor", "sell", "delete", "remove", "decline",
                             "accept", "confirm", "subscribe", "upgrade", "watch", "spin", "reroll", "unlock", "letsgo",
                             "merge", "allow", "update", "signout", "logout", "login", "signin", "report", "block",
                             "rate", "review", "submit", "trade", "send", "claim", "collect"]

    static func isSafe(_ h: TextHit) -> Bool {
        let q = squash(h.text)
        return safeButtons.contains(q) && !neverPress.contains(where: { q.hasPrefix($0) })
    }

    /// Vision skips a lone short word like "OK" when it's small on screen. Read just the strip under the
    /// popup's message, cut out so the button's text is big enough, and map what it finds back to the screen.
    static func buttonsBelow(_ line: TextHit, in img: CGImage) -> [TextHit] {
        let top = line.box.minY, bottom = max(0.08, top - 0.3)
        guard top - bottom > 0.03 else { return [] }
        let W = CGFloat(img.width), H = CGFloat(img.height)
        let rect = CGRect(x: 0.06 * W, y: (1 - top) * H, width: 0.88 * W, height: (top - bottom) * H).integral
        guard let crop = img.cropping(to: rect) else { return [] }
        // Drawn at twice the size: Vision reads a lone "OK" far more reliably when it's big.
        let cw = crop.width * 2, ch = crop.height * 2
        guard let ctx = CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: cw, height: ch))
        guard let big = ctx.makeImage() else { return [] }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: big).perform([req])) != nil else { return [] }
        let x0 = rect.minX / W, w = rect.width / W, y0 = 1 - rect.maxY / H, h = rect.height / H
        return (req.results ?? []).compactMap { obs in
            guard let t = obs.topCandidates(1).first?.string else { return nil }
            let b = obs.boundingBox
            return TextHit(text: t, box: CGRect(x: x0 + b.minX * w, y: y0 + b.minY * h, width: b.width * w, height: b.height * h))
        }
    }

    static func read(_ hits: [TextHit], image: CGImage? = nil) -> PopupDecision? {
        let mid = hits.filter { $0.box.midY > 0.1 && $0.box.midY < 0.9 }
        // "Understood" only ever shows on Soundmap's "There was an issue" popup.
        if let b = mid.first(where: { squash($0.text) == "understood" }) {
            let msg = mid.filter { $0.box.midY > b.box.midY && $0.box.midY < b.box.midY + 0.3 }
                .sorted { $0.box.midY > $1.box.midY }.map(\.text).joined(separator: " ")
            return PopupDecision(kind: .issue, button: b, message: msg.isEmpty ? "There was an issue" : msg)
        }
        // Which line says what kind of popup this is?
        var found: (PopupKind, TextHit)?
        outer: for (kind, words) in phrases {
            for h in mid where h.text.count <= 120 {
                let q = squash(h.text)
                if words.contains(where: { q.contains($0) }) { found = (kind, h); break outer }
            }
        }
        if found == nil, let h = mid.first(where: { h in
            let q = squash(h.text)
            return h.text.count <= 24 && titleWords.contains(where: { q == $0 || (q.hasPrefix($0) && q.count <= $0.count + 4) })
        }) { found = (.issue, h) }
        guard let (kind, line) = found else { return nil }
        // Part of a popup the quest loop handles itself ("Error — No track found"): leave it to that.
        if mid.contains(where: { h in
            let q = squash(h.text)
            return abs(h.box.midY - line.box.midY) < 0.08 && handledElsewhere.contains { q.contains($0) }
        }) { return nil }
        // Its button sits below the message, within a popup's height. Prefer the earliest in safeButtons.
        var below = mid.filter { $0.box.midY < line.box.midY - 0.01 && $0.box.midY > line.box.midY - 0.4 && isSafe($0) }
        if below.isEmpty, let img = image {
            below = buttonsBelow(line, in: img).filter { $0.box.midY > 0.065 && isSafe($0) }
        }
        let button = below.min { a, b in
            (safeButtons.firstIndex(of: squash(a.text)) ?? 99) < (safeButtons.firstIndex(of: squash(b.text)) ?? 99)
        }
        // A bare title word ("Error") with no closing button under it is just a word on the screen.
        if button == nil && !phrases.contains(where: { $0.0 == kind && $0.1.contains(where: { squash(line.text).contains($0) }) }) { return nil }
        let text = mid.filter { $0.box.midY <= line.box.midY + 0.06 && $0.box.midY > (button?.box.midY ?? line.box.midY - 0.2) }
            .sorted { $0.box.midY > $1.box.midY }.map(\.text).joined(separator: " ")
        // Update and sign-in popups show their own button ("Update", "Log in"); without one it's just words on a screen.
        let ownButton: [String] = kind == .update ? ["update", "appstore", "goto"] : kind == .signIn ? ["login", "signin", "logback"] : []
        let looksLikeButton = button != nil || mid.contains { h in
            let q = squash(h.text)
            return h.box.midY < line.box.midY - 0.01 && h.box.midY > line.box.midY - 0.35 && q.count <= 14
                && ownButton.contains { q.hasPrefix($0) }
        }
        return PopupDecision(kind: kind, button: button, message: text.isEmpty ? line.text : text, hasButtons: looksLikeButton)
    }
}

/// Pages the bot should never stay on: the "add a new artist" picker and your own offers list (Yours).
func strayPage(_ hits: [TextHit]) -> String? {
    if hits.contains(where: { $0.low.contains("search for artists") || $0.low.contains("favourite artists") || $0.low.contains("favorite artists") }) {
        return "artist picker"
    }
    if hits.contains(where: { $0.low == "fav artists" && $0.box.midY > 0.8 }) || hits.contains(where: { $0.low.contains("fav artist drop rate") }) {
        return "Fav Artists page"
    }
    // An offer someone else's listing ("X is offering <song>"): not ours to change.
    if hits.contains(where: { $0.low.hasSuffix("is offering") && $0.box.midY > 0.75 }) && hits.contains(where: { $0.low.hasSuffix("new offer") }) {
        return "reply-offer page"
    }
    let top = hits.filter { $0.box.midY > 0.8 }
    if (top.contains { $0.low == "pending" } && top.contains { $0.low == "auctions" })
        || hits.contains(where: { $0.low.contains("you have no open offers") })
        || (hits.contains { $0.low == "open offer" } && hits.contains { $0.low == "remove" }) {
        return "your offers page"
    }
    return nil
}

/// A spot just outside a centred popup: finds the popup's text block in the middle of the screen
/// and returns a point a little below it (or above, if there's no room) — never near the bezel.
func outsidePopupPoint(_ hits: [TextHit], anchor: TextHit? = nil, preferAbove: Bool = false) -> CGPoint {
    let middle = hits.filter { $0.box.midY > 0.15 && $0.box.midY < 0.85 && $0.box.midX > 0.2 && $0.box.midX < 0.8 }
    var group = anchor.map { a in middle.filter { abs($0.box.midY - a.box.midY) < 0.2 } } ?? middle
    // The popup's own buttons belong to it even when they sit far below the message ("Let's Go!" under the artist picture).
    if let a = anchor {
        let buttonWords = ["let's go", "lets go", "let's go!", "ok", "okay", "cancel", "understood", "close", "continue", "sell", "re-roll", "reroll"]
        group += middle.filter { h in h.box.midY < a.box.midY && buttonWords.contains(h.low.trimmingCharacters(in: .punctuationCharacters)) }
    }
    guard let lo = group.map(\.box.minY).min(), let hi = group.map(\.box.maxY).max() else { return CGPoint(x: 0.5, y: 0.2) }
    // Popup boxes have ~0.05 of padding around their text and buttons; tap a little beyond that.
    let below = lo - 0.11, above = hi + 0.11
    // Never above 0.83: the map's top bar (gems, coins and their "+" buy button) is at about 0.86.
    if preferAbove && above < 0.83 { return CGPoint(x: 0.5, y: above) }
    if below > 0.14 { return CGPoint(x: 0.5, y: below) }
    return CGPoint(x: 0.5, y: min(above, 0.83))
}

/// Bottom navigation (Map / Trade / Inbox / Profile).
func tabButton(_ name: String, _ hits: [TextHit]) -> TextHit? {
    let tabs = hits.filter { $0.box.midY < 0.08 && ["map", "trade", "inbox", "profile"].contains($0.low) }
    guard tabs.count >= 3, let t = tabs.first(where: { $0.low == name }) else { return nil }
    // Tap the tab's icon (just above its label), well clear of the home bar.
    return TextHit(text: t.text, box: CGRect(x: t.box.minX, y: t.box.midY + 0.03, width: t.box.width, height: 0))
}
