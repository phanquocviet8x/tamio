//
//  Metric.swift
//  TamioDesign
//

import SwiftUI

public enum RXFormat {
    /// `23 %` style percentages: integers.
    public static func percent(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return String(Int(value.rounded()))
    }

    /// One decimal for rates and sizes.
    public static func oneDecimal(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return String(format: "%.1f", value)
    }

    /// Splits a byte count into a number and a unit (`1.4`, `MB`).
    public static func bytes(_ bytes: Double) -> (value: String, unit: String) {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var value = max(0, bytes.isFinite ? bytes : 0)
        var index = 0
        while value >= 1000, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        if index == 0 || value >= 100 {
            return (String(Int(value.rounded())), units[index])
        }
        return (String(format: "%.1f", value), units[index])
    }

    public static func bytesString(_ value: Double) -> String {
        let pair = bytes(value)
        return "\(pair.value) \(pair.unit)"
    }

    public static func rate(_ bytesPerSecond: Double) -> (value: String, unit: String) {
        let pair = bytes(bytesPerSecond)
        return (pair.value, pair.unit + "/s")
    }

    public static func rateString(_ bytesPerSecond: Double) -> String {
        let pair = rate(bytesPerSecond)
        return "\(pair.value) \(pair.unit)"
    }

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter
    }()

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter
    }()

    /// "41 days, 3 h" style uptime.
    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        return durationFormatter.string(from: seconds) ?? "—"
    }

    /// "2 min ago", "Yesterday" style relative dates; "Never" before 1971.
    public static func relative(_ date: Date) -> String {
        if date.timeIntervalSince1970 < 86400 * 365 { return String(localized: "Never") }
        if abs(date.timeIntervalSinceNow) < 60 { return String(localized: "Now") }
        return relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}
