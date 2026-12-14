// Soundmap Stat Tools — App.swift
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

struct SoundMapToolsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    // The App must not observe the Engine: every change would rebuild the scenes, and MenuBarExtra writes its
    // isInserted binding back while rebuilding, which published again — an endless loop that froze the window.
    @AppStorage("menuBarIcon") var menuBarIcon = true
    var body: some Scene {
        Window("Soundmap Stat Tools", id: "main") { ContentView() }
            .defaultSize(width: 1040, height: 760)
            .windowResizability(.contentMinSize)
        MenuBarExtra(isInserted: $menuBarIcon) {
            MenuBarMenu(e: Engine.shared)
        } label: {
            MenuBarLabel(e: Engine.shared)
        }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var e: Engine
    var body: some View {
        Image(systemName: e.paused ? "pause.circle.fill" : e.running ? "play.circle.fill" : "music.note.list")
    }
}

/// The menu bar menu: status, start / pause / stop, and a way back to the window.
struct MenuBarMenu: View {
    @ObservedObject var e: Engine
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Text(e.paused ? "Paused" : e.running ? e.phaseText : "Stopped — \(e.mode.rawValue) mode")
        if e.running { Text("\(e.questsDone) quests this run") }
        Divider()
        Button(e.running ? "Stop" : "Start \(e.mode.rawValue)") { e.toggle() }
        if e.running { Button(e.paused ? "Resume" : "Pause") { e.togglePause() } }
        if let u = e.updateAvailable {
            Divider()
            Button("Download version \(u.version)…") { NSWorkspace.shared.open(u.url) }
        }
        Divider()
        Button("Open Soundmap Stat Tools") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
