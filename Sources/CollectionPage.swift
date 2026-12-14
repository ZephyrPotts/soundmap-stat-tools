// Soundmap Stat Tools — CollectionPage.swift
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

// MARK: - History, runs and valuable songs (Collection page)

struct HistoryCard: View {
    @ObservedObject var e: Engine
    @State private var metric = 0
    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let points: [(day: Date, value: Int)] = (0..<14).reversed().compactMap { back in
            guard let d = cal.date(byAdding: .day, value: -back, to: today) else { return nil }
            return (d, e.days[DayStats.key(d)]?.value(metric) ?? 0)
        }
        let total = points.reduce(0) { $0 + $1.value }
        return Card(title: "History", icon: "chart.bar.fill", tint: .green) {
            HStack {
                Picker("", selection: $metric) {
                    ForEach(DayStats.metrics.indices, id: \.self) { Text(DayStats.metrics[$0]).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 520)
                Spacer()
                Text("\(fmt(total)) in 14 days").font(.callout.monospacedDigit()).subtle()
            }
            if total == 0 {
                Text("Fills in day by day while the bot runs.").font(.caption).subtle()
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart(points, id: \.day) { p in
                    BarMark(x: .value("Day", p.day, unit: .day), y: .value(DayStats.metrics[metric], p.value))
                        .foregroundStyle(Theme.accent.gradient)
                        .cornerRadius(4)
                }
                .chartXAxis { AxisMarks(values: .stride(by: .day, count: 2)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
                .frame(height: 160)
            }
        }
    }
}

struct RecentRunsCard: View {
    let runs: [RunSummary]
    var body: some View {
        Card(title: "Recent runs", icon: "clock.arrow.circlepath", tint: .blue) {
            if runs.isEmpty {
                Text("Each run is summed up here when it stops.").font(.caption).subtle()
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(runs.suffix(8).reversed()) { r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(r.start.formatted(date: .abbreviated, time: .shortened)) · \(r.mode)").font(.callout.weight(.semibold))
                            Text(r.line).font(.caption).subtle().lineLimit(2)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

struct ValuableSongsCard: View {
    @ObservedObject var e: Engine
    var body: some View {
        let special = e.history.filter { e.isKept($0.rarity) }.suffix(12).reversed()
        Card(title: "Shinies and rare songs", icon: "sparkles", tint: .yellow) {
            if e.shinySongs.isEmpty && special.isEmpty {
                Text("Shinies and Epic, Lyrics, Radiant, Moment and Exclusive songs you receive are listed here. The bot never trades, merges, posts or sells them.").font(.caption).subtle()
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(e.shinySongs.map { e.shinyDisplayName($0) }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }, id: \.self) { t in
                        Label { Text(t) } icon: { Image(systemName: "sparkles").foregroundStyle(.yellow) }.font(.callout).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(special.enumerated()), id: \.offset) { _, p in
                        HStack(spacing: 6) {
                            Circle().fill(e.color(rarity: p.rarity)).frame(width: 7, height: 7)
                            Text("\(p.title) — \(p.artist)").font(.callout).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(p.rarity).font(.caption).subtle()
                        }
                    }
                    if !e.shinySongs.isEmpty {
                        HStack {
                            Text("Shinies are remembered by title, between runs.").font(.caption2).subtle()
                            Spacer()
                            Button("Forget shinies") { e.shinySongs = []; e.shinyNames = [:] }.controlSize(.small)
                                .help("Clears the remembered list. Shinies are still recognised by their glow.")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
