// Soundmap Stat Tools — Notifications.swift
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

// MARK: - Mac notifications

enum NotifyKind: String, CaseIterable, Identifiable {
    case stuck, closed, rare, milestone, stopped, trades
    var id: String { rawValue }
    var label: String {
        switch self {
        case .stuck: return "Bot is stuck on a screen"
        case .closed: return "Soundmap closed / iPhone Mirroring paused"
        case .rare: return "Never-sell rarity pulled (Epic, Radiant…)"
        case .milestone: return "Every N quests completed"
        case .stopped: return "Bot stopped by itself"
        case .trades: return "Trade completed"
        }
    }
    var icon: String {
        switch self {
        case .stuck: return "exclamationmark.triangle.fill"
        case .closed: return "iphone.slash"
        case .rare: return "star.fill"
        case .milestone: return "checkmark.seal.fill"
        case .stopped: return "stop.circle.fill"
        case .trades: return "arrow.left.arrow.right"
        }
    }
    var color: Color {
        switch self {
        case .stuck: return .orange
        case .closed: return .red
        case .rare: return .pink
        case .milestone: return .green
        case .stopped: return .gray
        case .trades: return .blue
        }
    }
    var defaultOn: Bool { self != .trades }
}

enum Notify {
    static func requestPermission(_ done: ((Bool) -> Void)? = nil) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            DispatchQueue.main.async { done?(ok) }
        }
    }
    static func send(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
