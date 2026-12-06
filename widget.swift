// Soundmap Stat Tools desktop widget: quests completed (and friends), read from the app's shared stats file.
import WidgetKit
import SwiftUI

/// Set by build.sh from your Apple developer team ("<TEAM_ID>.soundmaptools").
let appGroup = Bundle.main.object(forInfoDictionaryKey: "SMTAppGroup") as? String ?? ""

struct Stats: Codable {
    var lifeQuests = 0
    var sessionQuests = 0
    var lifeMerged = 0
    var lifeTrades = 0
    var lifeOffers = 0
    var running = false
    var status = "Not running"
    var updated = Date.distantPast

    static func load() -> Stats {
        guard let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup),
              let data = try? Data(contentsOf: dir.appendingPathComponent("stats.json")),
              let s = try? JSONDecoder().decode(Stats.self, from: data) else { return Stats() }
        return s
    }
}

struct Entry: TimelineEntry {
    let date: Date
    let stats: Stats
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(date: .now, stats: Stats(lifeQuests: 42, sessionQuests: 3, lifeMerged: 510, lifeTrades: 18, lifeOffers: 12, running: true, status: "Merging for JENNIE…"))
    }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : Entry(date: .now, stats: .load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let entry = Entry(date: .now, stats: .load())
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(5 * 60))))
    }
}

struct QuestWidgetView: View {
    @Environment(\.widgetFamily) var family
    @Environment(\.colorSchemeContrast) var contrast
    let entry: Entry
    var s: Stats { entry.stats }

    var body: some View {
        switch family {
        case .systemSmall: small
        default: medium
        }
    }

    var header: some View {
        HStack(spacing: 5) {
            Image(systemName: "map.fill").foregroundStyle(.green)
            Text("SoundMap").font(.caption.bold())
            Spacer()
            Circle().fill(s.running ? Color.green : Color.secondary).frame(width: 7, height: 7)
        }
    }

    var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            Spacer(minLength: 0)
            Text("\(s.lifeQuests)")
                .font(.system(size: 44, weight: .heavy, design: .rounded)).monospacedDigit()
                .minimumScaleFactor(0.5).lineLimit(1)
            Text("quests completed").font(.caption).foregroundStyle(contrast == .increased ? .primary : .secondary)
            Text(s.running ? "+\(s.sessionQuests) this run" : "Stopped")
                .font(.caption2.bold()).foregroundStyle(s.running ? .green : .secondary)
        }
    }

    var medium: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(s.lifeQuests)").font(.system(size: 40, weight: .heavy, design: .rounded)).monospacedDigit()
                Text("quests").font(.headline).foregroundStyle(contrast == .increased ? .primary : .secondary)
                Spacer()
                if s.running { Text("+\(s.sessionQuests) this run").font(.caption.bold()).foregroundStyle(.green) }
            }
            HStack(spacing: 14) {
                stat("Merged", s.lifeMerged, "square.stack.3d.up.fill", .purple)
                stat("Trades", s.lifeTrades, "arrow.left.arrow.right", .blue)
                stat("Offers", s.lifeOffers, "tag.fill", .orange)
            }
            Text(s.running ? s.status : "Not running")
                .font(.caption2).foregroundStyle(contrast == .increased ? .primary : .secondary).lineLimit(1)
        }
    }

    func stat(_ label: String, _ value: Int, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(label, systemImage: icon).font(.caption2).foregroundStyle(color)
            Text("\(value)").font(.callout.bold()).monospacedDigit()
        }
    }
}

@main
struct QuestWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "QuestWidget", provider: Provider()) { entry in
            QuestWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Soundmap Quests")
        .description("Quests completed by Soundmap Stat Tools.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
