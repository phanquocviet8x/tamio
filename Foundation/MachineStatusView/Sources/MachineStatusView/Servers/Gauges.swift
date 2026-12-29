//
//  Gauges.swift
//  MachineStatusView
//
//  Short byte-count formatter shared by macOS and iOS fleet/monitor views.
//

import Foundation

/// "50 K", "2.6 M", "356 G": ServerCat's short byte counts.
public enum ShortBytes {
    public static func pair(_ bytes: Double) -> (value: String, unit: String) {
        let units = ["B", "K", "M", "G", "T", "P"]
        var value = max(0, bytes.isFinite ? bytes : 0)
        var index = 0
        while value >= 1000, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        let text = index == 0 || value >= 10 ? String(Int(value.rounded())) : String(format: "%.1f", value)
        return (text, units[index])
    }

    public static func string(_ bytes: Double) -> String {
        let pair = pair(bytes)
        return "\(pair.value) \(pair.unit)"
    }
}
