// Soundmap Stat Tools — TradeHistory.swift
// Every trade decision the bot makes (accepted, confirmed, declined, left alone), with the reason and a small
// picture of the offer, so a bad call can always be traced back.
import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct TradeRecord: Codable, Identifiable {
    enum Action: String, Codable, CaseIterable {
        case accepted = "Accepted", confirmed = "Confirmed", declined = "Declined", left = "Left alone", unfinished = "Couldn't finish"
        var color: Color {
            switch self {
            case .accepted, .confirmed: return .green
            case .declined: return .red
            case .left: return .orange
            case .unfinished: return .gray
            }
        }
        var icon: String {
            switch self {
            case .accepted, .confirmed: return "checkmark.circle.fill"
            case .declined: return "xmark.circle.fill"
            case .left: return "pause.circle.fill"
            case .unfinished: return "questionmark.circle.fill"
            }
        }
    }
    var id = UUID()
    var at = Date()
    var from: String
    var theirs: [String]
    var mine: [String]
    var tip: Int
    var action: Action
    var reason: String?
    var picture: String?
}

/// trades.jsonl (newest last) and small JPEG pictures in trades/ — the newest 300 kept, pictures capped at ~5 MB.
enum TradeHistory {
    static let keep = 300
    static var url: URL { Categories.dataFolder.appendingPathComponent("trades.jsonl") }
    static var folder: URL { Categories.dataFolder.appendingPathComponent("trades", isDirectory: true) }

    static func load() -> [TradeRecord] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { try? dec.decode(TradeRecord.self, from: Data($0.utf8)) }
    }

    /// Adds a record (and a small picture of the screen, if there is one). Runs off the main thread.
    static func add(_ r: TradeRecord, image: CGImage?) {
        DispatchQueue.global(qos: .utility).async {
            var r = r
            let fm = FileManager.default
            if let img = image {
                try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = r.id.uuidString + ".jpg"
                if saveSmallJPEG(img, to: folder.appendingPathComponent(name)) { r.picture = name }
            }
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            guard let line = try? enc.encode(r) else { return }
            var all = (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
            all.append(String(decoding: line, as: UTF8.self))
            if all.count > keep {
                // Drop the oldest records and their pictures.
                let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
                for old in all.prefix(all.count - keep) {
                    if let o = try? dec.decode(TradeRecord.self, from: Data(old.utf8)), let p = o.picture {
                        try? fm.removeItem(at: folder.appendingPathComponent(p))
                    }
                }
                all = Array(all.suffix(keep))
            }
            try? (all.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            DispatchQueue.main.async { TradeHistoryStore.shared.reload() }
        }
    }

    /// A 320-pixel-wide JPEG (about 20 KB): enough to see the offer, small on disk.
    static func saveSmallJPEG(_ img: CGImage, to url: URL) -> Bool {
        let w = 320, h = Int(Double(img.height) * 320 / Double(max(1, img.width)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage(),
              let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(d, small, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        return CGImageDestinationFinalize(d)
    }
}

@MainActor final class TradeHistoryStore: ObservableObject {
    static let shared = TradeHistoryStore()
    @Published private(set) var records: [TradeRecord] = TradeHistory.load()
    func reload() { records = TradeHistory.load() }
}

extension Engine {
    /// Logs one trade decision to the history (called next to the bot's own log line).
    func logTrade(_ t: TradeView, _ action: TradeRecord.Action, _ reason: String? = nil) {
        let r = TradeRecord(from: t.from ?? "Someone", theirs: t.theirs, mine: t.mine, tip: t.theirTip, action: action, reason: reason)
        TradeHistory.add(r, image: lastFrame?.0)
    }
}

/// The Trades page: every decision, newest first, with a filter and the picture of each offer.
struct TradeHistoryPage: View {
    @ObservedObject var store = TradeHistoryStore.shared
    @State private var filter: TradeRecord.Action?
    @State private var shown: TradeRecord.ID?

    var body: some View {
        let rows = store.records.reversed().filter { filter == nil || $0.action == filter || (filter == .accepted && $0.action == .confirmed) }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Trade history").font(Theme.display(26)).foregroundStyle(Theme.ink)
                    Spacer()
                    Picker("", selection: $filter) {
                        Text("All").tag(TradeRecord.Action?.none)
                        Text("Accepted").tag(TradeRecord.Action?.some(.accepted))
                        Text("Declined").tag(TradeRecord.Action?.some(.declined))
                        Text("Left alone").tag(TradeRecord.Action?.some(.left))
                    }
                    .pickerStyle(.segmented).frame(width: 340).labelsHidden()
                }
                summary
                if rows.isEmpty {
                    Card {
                        Text(store.records.isEmpty ? "Trades the bot handles in your inbox will be listed here, with the reason for each decision."
                                                   : "No trades match this filter.")
                            .font(.callout).subtle()
                    }
                }
                ForEach(rows) { r in row(r) }
            }
            .padding(20)
        }
    }

    private var summary: some View {
        let all = store.records
        let acc = all.filter { $0.action == .accepted || $0.action == .confirmed }.count
        let dec = all.filter { $0.action == .declined }.count
        let left = all.filter { $0.action == .left }.count
        return HStack(spacing: 12) {
            stat("\(acc)", "accepted", .green)
            stat("\(dec)", "declined", .red)
            stat("\(left)", "left alone", .orange)
            stat("\(all.count)", "in history", Theme.muted)
        }
    }

    private func stat(_ n: String, _ label: String, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(n).font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(c).monospacedDigit()
            Text(LocalizedStringKey(label)).font(.caption).foregroundStyle(Theme.muted)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
    }

    private func row(_ r: TradeRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: r.action.icon).font(.title3).foregroundStyle(r.action.color).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(r.from).font(.callout.weight(.bold))
                    Text(r.action.rawValue).font(.caption.weight(.bold)).foregroundStyle(r.action.color)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(r.action.color.opacity(0.14)))
                    Spacer()
                    Text(r.at.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Theme.muted)
                }
                Text("Their \(r.theirs.isEmpty ? "nothing" : r.theirs.joined(separator: " + "))\(r.tip > 0 ? " + \(r.tip) coins" : "")  →  your \(r.mine.isEmpty ? "nothing" : r.mine.joined(separator: " + "))")
                    .font(.callout).foregroundStyle(Theme.ink)
                if let why = r.reason { Text(why).font(.caption).foregroundStyle(Theme.muted) }
            }
            if let p = r.picture {
                Button { shown = (shown == r.id) ? nil : r.id } label: {
                    Image(systemName: "photo").foregroundStyle(Theme.muted)
                }
                .buttonStyle(.borderless).help("Show the offer as the bot saw it")
                .popover(isPresented: Binding(get: { shown == r.id }, set: { if !$0 { shown = nil } })) {
                    if let img = NSImage(contentsOf: TradeHistory.folder.appendingPathComponent(p)) {
                        Image(nsImage: img).resizable().scaledToFit().frame(width: 300).padding(8)
                    }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
    }
}
