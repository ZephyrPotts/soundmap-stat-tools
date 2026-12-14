// Soundmap Stat Tools — Clicking.swift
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

// MARK: - Clicking

/// When the bot last sent mouse or keyboard input of its own (to tell it apart from yours).
nonisolated(unsafe) var lastSyntheticAt = Date.distantPast

/// Seconds since you last moved the mouse, clicked, scrolled or typed — ignoring the bot's own input.
func userIdleSeconds() -> Double {
    let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown, .flagsChanged]
    let since = types.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 999
    let ours = Date().timeIntervalSince(lastSyntheticAt)
    return since + 0.03 >= ours ? 999 : since     // the newest event was the bot's own
}

func click(at p: CGPoint) {
    lastSyntheticAt = Date()
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(60_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(70_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}

/// How fast the mouse clicks. The pointer jumps straight to the spot (no gliding); these are the only pauses:
/// after the jump (so the game sees where the pointer is) and between button down and up (so it counts as a tap).
enum ClickSpeed: String, CaseIterable, Identifiable {
    case instant = "Instant", quick = "Quick", normal = "Normal"
    var id: String { rawValue }
    var moveWait: Int { switch self { case .instant: return 0; case .quick: return 8; case .normal: return 60 } }    // ms
    var hold: Int { switch self { case .instant: return 12; case .quick: return 25; case .normal: return 70 } }       // ms
    /// Pause between taps when adding several songs in a row.
    var burstGap: Int { switch self { case .instant: return 70; case .quick: return 120; case .normal: return 250 } } // ms
}

/// A click that doesn't freeze the app while it waits: the pointer jumps to the spot, then button down and up.
func quickClick(at p: CGPoint, _ c: ClickSpeed) async {
    lastSyntheticAt = Date()
    defer { lastSyntheticAt = Date() }
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    if c.moveWait > 0 { try? await Task.sleep(for: .milliseconds(c.moveWait)) }
    let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)
    let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)
    down?.setIntegerValueField(.mouseEventClickState, value: 1)
    up?.setIntegerValueField(.mouseEventClickState, value: 1)
    down?.post(tap: .cghidEventTap)
    try? await Task.sleep(for: .milliseconds(c.hold))
    up?.post(tap: .cghidEventTap)
}

/// Taps delivered to iPhone Mirroring while it stays behind your other windows (scrolls and swipes aren't accepted
/// this way, so those still use the real mouse) — your pointer
/// never moves. For the instant of each action the game is made the active app without raising its window, its
/// window is told it has focus, and each event is signed by the window server so the game accepts it. Then your app
/// gets activation back. Uses private macOS functions (looked up at runtime: if a macOS update removes them,
/// `available` is false and the bot uses normal clicks).
enum BackgroundInput {
    private typealias GetPSN = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32
    private typealias PostRec = @convention(c) (UnsafeRawPointer, UnsafePointer<UInt8>) -> Int32
    private typealias RecPtr = @convention(c) (CGEvent) -> UnsafeMutableRawPointer?
    private typealias SetAuth = @convention(c) (CGEvent, AnyObject) -> Void
    private typealias SetWinLoc = @convention(c) (CGEvent, CGPoint) -> Void
    private typealias SetField = @convention(c) (CGEvent, UInt32, Int64) -> Void
    private typealias PostPid = @convention(c) (pid_t, CGEvent) -> Void
    private typealias GetFront = @convention(c) (UnsafeMutableRawPointer) -> Int32
    private typealias SetFront = @convention(c) (UnsafeRawPointer, UInt32, UInt32) -> Int32
    private typealias MsgFn = @convention(c) (AnyClass, Selector, UnsafeMutableRawPointer, Int32, UInt32) -> Unmanaged<AnyObject>?

    private struct Fns {
        let getPSN: GetPSN, postRec: PostRec, recPtr: RecPtr, setAuth: SetAuth, setWinLoc: SetWinLoc, setField: SetField
        let postPid: PostPid, getFront: GetFront, setFront: SetFront, msg: MsgFn, cls: AnyClass, sel: Selector
    }
    private static let fns: Fns? = {
        guard let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let as_ = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let a = dlsym(as_, "GetProcessForPID"), let b = dlsym(sl, "SLPSPostEventRecordTo"),
              let c = dlsym(sl, "SLEventRecordPointer"), let d = dlsym(sl, "SLEventSetAuthenticationMessage"),
              let e = dlsym(sl, "SLEventSetWindowLocation"), let f = dlsym(sl, "SLEventSetIntegerValueField"),
              let g = dlsym(sl, "SLEventPostToPid"), let h = dlsym(sl, "_SLPSGetFrontProcess"),
              let i = dlsym(sl, "SLPSSetFrontProcessWithOptions"), let m = dlsym(dlopen(nil, RTLD_LAZY), "objc_msgSend"),
              let cls = NSClassFromString("SLSEventAuthenticationMessage") else { return nil }
        let sel = NSSelectorFromString("messageWithEventRecord:pid:version:")
        guard class_getClassMethod(cls, sel) != nil else { return nil }
        return Fns(getPSN: unsafeBitCast(a, to: GetPSN.self), postRec: unsafeBitCast(b, to: PostRec.self),
                   recPtr: unsafeBitCast(c, to: RecPtr.self), setAuth: unsafeBitCast(d, to: SetAuth.self),
                   setWinLoc: unsafeBitCast(e, to: SetWinLoc.self), setField: unsafeBitCast(f, to: SetField.self),
                   postPid: unsafeBitCast(g, to: PostPid.self), getFront: unsafeBitCast(h, to: GetFront.self),
                   setFront: unsafeBitCast(i, to: SetFront.self), msg: unsafeBitCast(m, to: MsgFn.self), cls: cls, sel: sel)
    }()
    static var available: Bool { fns != nil }
    nonisolated(unsafe) private static var number: Int64 = 0
    nonisolated(unsafe) private static var serial: Int64 = 0
    nonisolated(unsafe) static var signedCount = 0

    /// One delivery target: the game's process and window, and the window's top-left corner on screen.
    struct Target { var pid: pid_t; var window: UInt32; var origin: CGPoint }

    private static func psn(_ pid: pid_t) -> ProcessSerialNumber {
        var p = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: 0)
        _ = fns?.getPSN(pid, &p); return p
    }

    /// Tells the window it has key focus (without raising it).
    private static func focus(_ t: Target, _ psn: ProcessSerialNumber) {
        guard let f = fns else { return }
        var p = psn, wid = t.window
        for kind: UInt8 in [1, 2] {
            var b = [UInt8](repeating: 0, count: 0xf8); b[0x04] = 0xf8; b[0x08] = kind; b[0x3a] = 0x10
            for i in 0x20..<0x30 { b[i] = 0xff }
            withUnsafeBytes(of: &wid) { for i in 0..<4 { b[0x3c + i] = $0[i] } }
            _ = withUnsafePointer(to: &p) { f.postRec($0, b) }
        }
    }

    /// Builds, signs and sends one event to the game.
    private static func send(_ e: CGEvent, _ t: Target, at: CGPoint, click: Int64 = 0, newNumber: Bool = true) {
        guard let f = fns else { return }
        if newNumber { number += 1 }
        func set(_ k: UInt32, _ v: Int64) { e.setIntegerValueField(CGEventField(rawValue: k)!, value: v) }
        set(0, number); set(1, click); set(7, 3)
        set(51, Int64(t.window)); set(91, Int64(t.window)); set(92, Int64(t.window))
        if e.type == .leftMouseDown { set(2, 255); set(108, 1) }
        e.timestamp = UInt64(serial); set(58, serial); f.setField(e, 169, serial)
        f.setWinLoc(e, CGPoint(x: at.x - t.origin.x, y: at.y - t.origin.y))
        if let rec = f.recPtr(e), let m = f.msg(f.cls, f.sel, rec, t.pid, 0)?.takeUnretainedValue() { f.setAuth(e, m); signedCount += 1 }
        lastSyntheticAt = Date()
        f.postPid(t.pid, e)
    }

    /// Runs `body` with the game briefly active (window not raised), then gives activation back.
    private static func withGameActive(_ t: Target, _ body: (ProcessSerialNumber) async -> Void) async {
        guard let f = fns else { return }
        serial += 1
        var prev = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: 0)
        _ = f.getFront(&prev)
        var game = psn(t.pid)
        let wasFront = prev.highLongOfPSN == game.highLongOfPSN && prev.lowLongOfPSN == game.lowLongOfPSN
        // Always (even when the game is already in front): this is what points input at the game's window.
        _ = withUnsafePointer(to: &game) { f.setFront($0, t.window, 0x400) }   // 0x400: no windows raised
        try? await Task.sleep(for: .milliseconds(20))
        await body(game)
        if !wasFront {
            try? await Task.sleep(for: .milliseconds(40))
            _ = withUnsafePointer(to: &prev) { f.setFront($0, 0, 0x400) }
        }
    }

    nonisolated(unsafe) private static let source = CGEventSource(stateID: .hidSystemState)
    private static func mouse(_ type: CGEventType, _ p: CGPoint) -> CGEvent {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)!
    }

    /// An off-screen press first: the window takes it as its "click to focus", so the next input counts.
    /// The 100 ms pause after it is needed (shorter and the game ignores the input).
    private static func prime(_ t: Target, _ psn: ProcessSerialNumber, at p: CGPoint) async {
        send(mouse(.mouseMoved, p), t, at: p)
        try? await Task.sleep(for: .milliseconds(5))
        let off = CGPoint(x: -1, y: -1)
        focus(t, psn); send(mouse(.leftMouseDown, off), t, at: off, click: 1); send(mouse(.leftMouseUp, off), t, at: off, click: 1)
        try? await Task.sleep(for: .milliseconds(100))
    }

    static func click(_ t: Target, at p: CGPoint, hold: Int) async {
        await withGameActive(t) { psn in
            await prime(t, psn, at: p)
            focus(t, psn); send(mouse(.leftMouseDown, p), t, at: p, click: 1)
            try? await Task.sleep(for: .milliseconds(max(hold, 20)))
            send(mouse(.leftMouseUp, p), t, at: p, click: 1)
        }
    }

}

/// Click sent straight to the game process: no cursor movement, game doesn't need to be in front.
/// Not every app accepts these, so the engine falls back to normal clicks if they're ignored.
func clickInBackground(at p: CGPoint, pid: pid_t, hold: Int = 50) async {
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.postToPid(pid)
    try? await Task.sleep(for: .milliseconds(max(hold, 12)))
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.postToPid(pid)
}

/// Type text into the frontmost app (used for iPhone Mirroring's Search).
func typeText(_ text: String) {
    for ch in text {
        lastSyntheticAt = Date()
        var u = Array(String(ch).utf16)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u)
            e?.post(tap: .cghidEventTap)
        }
        usleep(30_000)
    }
}

func pressKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
    lastSyntheticAt = Date()
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }
}

/// Drag with the mouse (screen coordinates).
/// With `pid`, the drag goes straight to that app (background mode: your pointer doesn't move).
func drag(from a: CGPoint, to b: CGPoint, pid: pid_t? = nil) {
    let src = CGEventSource(stateID: .hidSystemState)
    let send = { (e: CGEvent?) in lastSyntheticAt = Date(); if let pid { e?.postToPid(pid) } else { e?.post(tap: .cghidEventTap) } }
    send(CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left))
    for i in 1...12 {
        let t = CGFloat(i) / 12
        let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        send(CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left))
        usleep(12_000)
    }
    send(CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left))
}

/// The phone's home screen (Soundmap got closed).
func isHomeScreen(_ hits: [TextHit]) -> Bool {
    let apps = ["facetime", "photos", "camera", "settings", "app store", "calendar", "maps", "wallet", "notes", "reminders", "clock", "weather", "messages", "phone", "safari", "mail", "music"]
    return hits.filter { apps.contains($0.low) }.count >= 4
}
