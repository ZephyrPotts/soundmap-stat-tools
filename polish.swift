// UI polish — kept in its own file so it can be removed cleanly.
//
// main.swift calls `.uiPolish(e:page:)` once, on the main window. It also has a fallback version of that call that
// does nothing, so deleting this file (and nothing else) leaves the app exactly as it was without these touches.
// build.sh compiles this file only when it exists.
//
// What it adds:
//   1. Window subtitle with the live status ("Running · 12 quests", "Paused").
//   2. Dock badge with this run's quest count while a run is going.
//   3. Highlight toasts: a small pop-up for trades, shinies, Epics, Double XP and level-ups.
//   4. ⌘/ shows every keyboard shortcut.
//   5. A quick cross-fade when switching pages.

import SwiftUI
import AppKit

extension View {
    func uiPolish(e: Engine, page: String) -> some View { modifier(UIPolish(e: e, page: page)) }
}

struct UIPolish: ViewModifier {
    @ObservedObject var e: Engine
    let page: String
    @State private var toast: PolishToast?
    @State private var lastSeenLine = ""
    @State private var showShortcuts = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            // 5. Page changes cross-fade.
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: page)
            // 1. Window subtitle.
            .navigationSubtitle(subtitle)
            // 3. Highlight toasts, bottom-right.
            .overlay(alignment: .bottomTrailing) {
                if let t = toast {
                    PolishToastView(toast: t)
                        .padding(20)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                        .onTapGesture { withAnimation { toast = nil } }
                }
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: toast?.id)
            .onChange(of: e.log.first ?? "") { _, line in
                guard line != lastSeenLine else { return }
                lastSeenLine = line
                if let t = PolishToast.from(line) { show(t) }
            }
            // 2. Dock badge.
            .onChange(of: e.questsDone) { _, _ in updateDock() }
            .onChange(of: e.running) { _, _ in updateDock() }
            // 4. ⌘/ shortcut sheet (an invisible button carries the shortcut).
            .background {
                Button("") { showShortcuts = true }
                    .keyboardShortcut("/", modifiers: .command)
                    .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
            }
            .sheet(isPresented: $showShortcuts) { PolishShortcutSheet(e: e) { showShortcuts = false } }
    }

    private var subtitle: String {
        guard e.running else { return "" }
        if e.paused { return "Paused" }
        return e.mode == .quests ? "Running · \(e.questsDone) quest\(e.questsDone == 1 ? "" : "s")" : "Running · Drops"
    }

    private func updateDock() {
        NSApp.dockTile.badgeLabel = (e.running && e.questsDone > 0) ? "\(e.questsDone)" : nil
    }

    private func show(_ t: PolishToast) {
        withAnimation { toast = t }
        let id = t.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
            if toast?.id == id { withAnimation { toast = nil } }
        }
    }
}

/// A highlight worth a pop-up, picked out of the activity log.
struct PolishToast: Equatable {
    let id = UUID()
    let icon: String
    let color: Color
    let title: String
    let detail: String

    static func from(_ line: String) -> PolishToast? {
        // Log lines start with "HH:mm:ss  ".
        let text = line.count > 10 ? String(line.dropFirst(10)) : line
        let l = text.lowercased()
        if text.hasPrefix("🤝") || l.hasPrefix("✓ trade completed") {
            return PolishToast(icon: "arrow.left.arrow.right.circle.fill", color: .green, title: "Trade", detail: trim(text))
        }
        if l.contains("shiny") && (l.contains("spotted") || l.contains("protect") || l.contains("got") || l.contains("pulled")) {
            return PolishToast(icon: "sparkles", color: .yellow, title: "Shiny", detail: trim(text))
        }
        if l.hasPrefix("collecting") && ["[epic", "[moment", "[lyrics", "[edition", "[radiant", "[exclusive"].contains(where: { l.contains($0) }) {
            return PolishToast(icon: "star.fill", color: .purple, title: "Rare pull", detail: trim(text))
        }
        if text.hasPrefix("✴️") {
            return PolishToast(icon: "bolt.fill", color: .orange, title: "Double XP", detail: trim(text))
        }
        if l.contains("level up") || l.contains("levelled up") || l.contains("leveled up") {
            return PolishToast(icon: "arrow.up.circle.fill", color: .mint, title: "Level up", detail: trim(text))
        }
        return nil
    }

    private static func trim(_ s: String) -> String {
        var t = s
        for p in ["🤝 ", "✴️ ", "✓ "] where t.hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        return t.count > 90 ? String(t.prefix(88)) + "…" : t
    }
}

struct PolishToastView: View {
    let toast: PolishToast
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.icon).font(.title3.weight(.semibold)).foregroundStyle(toast.color)
                .frame(width: 34, height: 34)
                .background(Circle().fill(toast.color.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(toast.title).font(.callout.weight(.bold))
                Text(toast.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 360, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(toast.color.opacity(0.35)))
        .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
        .accessibilityElement(children: .combine)
    }
}

/// ⌘/ — every keyboard shortcut in one place.
struct PolishShortcutSheet: View {
    @ObservedObject var e: Engine
    var close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Keyboard shortcuts", systemImage: "keyboard").font(.title2.weight(.bold))
                Spacer()
                Button("Done") { close() }.keyboardShortcut(.cancelAction)
            }
            VStack(alignment: .leading, spacing: 8) {
                row("⌘/", "Show this list")
                row("Return", "Start or stop (Dashboard)")
                ForEach(HotkeyAction.allCases, id: \.self) { a in
                    if let s = e.shortcuts[a] { row(s.label, a.title) }
                }
            }
            Text("Change or add shortcuts in Settings → Shortcuts. The bot's shortcuts work from any app.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 420)
    }
    private func row(_ key: String, _ what: String) -> some View {
        HStack {
            Text(key).font(.callout.monospaced().weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.1)))
                .frame(width: 110, alignment: .leading)
            Text(what).font(.callout)
            Spacer()
        }
    }
}
