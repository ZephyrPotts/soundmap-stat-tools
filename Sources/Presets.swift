// Soundmap Stat Tools — Presets.swift
// One-click run setups: a few built in, plus your own saved from the current settings.
import SwiftUI

struct RunPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var icon: String
    var detail: String
    var values: [String: String]       // setting key → value (only these settings change)
    var builtIn = false

    /// The settings a preset can hold, read from and written to the Engine.
    @MainActor static let keys: [(String, (Engine) -> String, (Engine, String) -> Void)] = [
        ("mode", { $0.mode.rawValue }, { e, v in if let m = Mode(rawValue: v) { e.mode = m } }),
        ("stopAfterQuests", { "\($0.stopAfterQuests)" }, { e, v in if let n = Int(v) { e.stopAfterQuests = n } }),
        ("speed", { $0.speed.rawValue }, { e, v in if let s = Speed(rawValue: v) { e.speed = s } }),
        ("clickSpeed", { $0.clickSpeed.rawValue }, { e, v in if let s = ClickSpeed(rawValue: v) { e.clickSpeed = s } }),
        ("autoAddSongs", { "\($0.autoAddSongs)" }, { e, v in e.autoAddSongs = v == "true" }),
        ("questRetryMin", { "\($0.questRetryMin)" }, { e, v in if let n = Int(v) { e.questRetryMin = n } }),
        ("inboxOn", { "\($0.inboxOn)" }, { e, v in e.inboxOn = v == "true" }),
        ("inboxEvery", { "\($0.inboxEvery)" }, { e, v in if let n = Int(v) { e.inboxEvery = n } }),
        ("listOn", { "\($0.listOn)" }, { e, v in e.listOn = v == "true" }),
        ("listEvery", { "\($0.listEvery)" }, { e, v in if let n = Int(v) { e.listEvery = n } }),
        ("offersPerVisit", { "\($0.offersPerVisit)" }, { e, v in if let n = Int(v) { e.offersPerVisit = n } }),
        ("traderPlus", { "\($0.traderPlus)" }, { e, v in e.traderPlus = v == "true" }),
        ("traderFinishFirst", { "\($0.traderFinishFirst)" }, { e, v in e.traderFinishFirst = v == "true" }),
        ("tradeMaxPeople", { "\($0.tradeMaxPeople)" }, { e, v in if let n = Int(v) { e.tradeMaxPeople = n } }),
        ("maxCost", { "\($0.maxCost)" }, { e, v in if let n = Int(v) { e.maxCost = n } }),
        ("budget", { "\($0.budget)" }, { e, v in if let n = Int(v) { e.budget = n } }),
        ("dropStop", { $0.dropStop.rawValue }, { e, v in if let d = DropStop(rawValue: v) { e.dropStop = d } }),
        ("maxDrops", { "\($0.maxDrops)" }, { e, v in if let n = Int(v) { e.maxDrops = n } }),
        ("dropMinutes", { "\($0.dropMinutes)" }, { e, v in if let n = Int(v) { e.dropMinutes = n } }),
        ("keepCoins", { "\($0.keepCoins)" }, { e, v in if let n = Int(v) { e.keepCoins = n } }),
    ]

    static let builtIns: [RunPreset] = [
        RunPreset(name: "Quick run", icon: "bolt.fill", detail: "Quests, stops after 30 quests, fast pace",
                  values: ["mode": "Quests", "stopAfterQuests": "30", "speed": Speed.fast.rawValue], builtIn: true),
        RunPreset(name: "Overnight", icon: "moon.stars.fill", detail: "Quests until you stop it, steadier pace, inbox every 15 min",
                  values: ["mode": "Quests", "stopAfterQuests": "0", "speed": Speed.balanced.rawValue, "clickSpeed": ClickSpeed.normal.rawValue,
                           "inboxOn": "true", "inboxEvery": "15", "questRetryMin": "5"], builtIn: true),
        RunPreset(name: "Trader+ re-rolls", icon: "dice.fill", detail: "Needs Super Trader Boost: re-rolls to “Trade with ≤ 10”, finishes merges first",
                  values: ["mode": "Quests", "traderPlus": "true", "traderFinishFirst": "true", "tradeMaxPeople": "10"], builtIn: true),
        RunPreset(name: "Drops on a budget", icon: "dollarsign.circle.fill", detail: "Drops: at most 100 coins a drop, 5,000 in all, stops when the cooldown ends",
                  values: ["mode": "Drops", "maxCost": "100", "budget": "5000", "dropStop": DropStop.cooldown.rawValue], builtIn: true),
    ]
}

@MainActor final class PresetStore: ObservableObject {
    static let shared = PresetStore()
    @Published private(set) var mine: [RunPreset] = {
        guard let d = Store.d.data(forKey: "userPresets") else { return [] }
        return (try? JSONDecoder().decode([RunPreset].self, from: d)) ?? []
    }()
    private func save() { Store.set(try? JSONEncoder().encode(mine), "userPresets") }

    func apply(_ p: RunPreset, to e: Engine) {
        guard !e.running else { return }
        for (k, _, set) in RunPreset.keys { if let v = p.values[k] { set(e, v) } }
        e.note("Preset “\(p.name)” applied")
    }
    func saveCurrent(_ name: String, from e: Engine) {
        var values: [String: String] = [:]
        for (k, get, _) in RunPreset.keys { values[k] = get(e) }
        mine.append(RunPreset(name: name, icon: "star.fill", detail: "Your settings, saved \(Date().formatted(date: .abbreviated, time: .omitted))", values: values))
        save()
    }
    func delete(_ p: RunPreset) { mine.removeAll { $0.id == p.id }; save() }
}

/// The Presets button on the Dashboard: built-in setups, yours, and saving the current settings.
struct PresetsMenu: View {
    @ObservedObject var e: Engine
    @ObservedObject var store = PresetStore.shared
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        Menu {
            Section("Built in") {
                ForEach(RunPreset.builtIns) { p in
                    Button { store.apply(p, to: e) } label: { Label("\(p.name) — \(p.detail)", systemImage: p.icon) }
                }
            }
            if !store.mine.isEmpty {
                Section("Yours") {
                    ForEach(store.mine) { p in
                        Button { store.apply(p, to: e) } label: { Label(p.name, systemImage: p.icon) }
                    }
                }
                Menu("Delete a preset") {
                    ForEach(store.mine) { p in Button(p.name, role: .destructive) { store.delete(p) } }
                }
            }
            Divider()
            Button("Save current settings as a preset…") { name = ""; naming = true }
        } label: {
            Label("Presets", systemImage: "slider.horizontal.3")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(e.running)
        .help(e.running ? "Stop the bot to change presets" : "Set up a run in one click")
        .alert("Save preset", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { let n = name.trimmingCharacters(in: .whitespaces); if !n.isEmpty { store.saveCurrent(n, from: e) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves the current run settings (mode, pace, inbox, offers, Trader+, drop limits) under a name.")
        }
    }
}
