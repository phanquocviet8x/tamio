//
//  LogView.swift
//  TamioMobile
//
//  Modern Apple-native diagnostic log viewer:
//  - Switch between Current Session and Previous Session (.prev.log)
//  - Live summary strip (line count, error/warning counts, file size)
//  - Level filter pills (All, Errors, Warnings, SSH / Net) & native search
//  - Color-coded monospace entries with tap-to-copy & Share / Clear toolbar
//

import SwiftUI
import TamioDesign
import TamioModule
import UIKit

private enum LogSessionSource: String, CaseIterable, Identifiable {
    case current
    case previous

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .current: "Current"
        case .previous: "Previous"
        }
    }
}

private enum LogLevelFilter: String, CaseIterable, Identifiable {
    case all
    case error
    case warning
    case network

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .error: "Errors"
        case .warning: "Warnings"
        case .network: "SSH & Net"
        }
    }
}

private struct DiagnosticLogEntry: Identifiable, Equatable {
    enum Level: Equatable {
        case error
        case warning
        case network
        case info

        var tint: Color {
            switch self {
            case .error: .red
            case .warning: .orange
            case .network: .blue
            case .info: .secondary
            }
        }

        var badgeTitle: String? {
            switch self {
            case .error: "ERR"
            case .warning: "WARN"
            case .network: "NET"
            case .info: nil
            }
        }
    }

    let id: Int
    let lineNumber: Int
    let text: String
    let level: Level

    static func classify(_ line: String) -> Level {
        let lower = line.lowercased()
        if lower.contains("[err") || lower.contains("error") || lower.contains("failed")
            || lower.contains("fatal") || lower.contains("crash") || lower.contains("exception")
        {
            return .error
        }
        if lower.contains("warn") || lower.contains("timeout") || lower.contains("retry") {
            return .warning
        }
        if lower.contains("ssh") || lower.contains("sftp") || lower.contains("ghostty")
            || lower.contains("socket") || lower.contains("connect") || lower.contains("sync")
        {
            return .network
        }
        return .info
    }
}

@MainActor
private final class DiagnosticLogModel: ObservableObject {
    @Published var source: LogSessionSource = .current
    @Published var filter: LogLevelFilter = .all
    @Published var searchText = ""
    @Published var newestFirst = true
    @Published var liveFollow = true

    @Published private(set) var entries: [DiagnosticLogEntry] = []
    @Published private(set) var fileSizeBytes: Int64 = 0
    @Published private(set) var errorCount = 0
    @Published private(set) var warningCount = 0
    @Published private(set) var hasPreviousLog = false
    @Published private(set) var lastRefreshedAt: Date?

    private var refreshTask: Task<Void, Never>?

    var activeURL: URL? {
        guard let current = LogRedirect.shared.path else { return nil }
        switch source {
        case .current:
            return current
        case .previous:
            return current.deletingLastPathComponent().appendingPathComponent("sb.moe.tamio.diag.prev.log")
        }
    }

    var filteredEntries: [DiagnosticLogEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = entries.filter { entry in
            switch filter {
            case .all:
                true
            case .error:
                entry.level == .error
            case .warning:
                entry.level == .warning
            case .network:
                entry.level == .network
            }
        }
        let searched = query.isEmpty ? base : base.filter { $0.text.lowercased().contains(query) }
        return newestFirst ? searched.reversed() : searched
    }

    func start() {
        reload()
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.0))
                guard !Task.isCancelled, let self, self.liveFollow else { continue }
                self.reload()
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    func reload() {
        let currentURL = LogRedirect.shared.path
        let prevURL = currentURL?.deletingLastPathComponent().appendingPathComponent("sb.moe.tamio.diag.prev.log")
        let targetURL = activeURL

        Task.detached(priority: .utility) {
            let prevExists = prevURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            var sizeBytes: Int64 = 0
            var parsed: [DiagnosticLogEntry] = []
            var errTotal = 0
            var warnTotal = 0

            if let targetURL, FileManager.default.fileExists(atPath: targetURL.path) {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: targetURL.path),
                   let num = attrs[.size] as? NSNumber
                {
                    sizeBytes = num.int64Value
                }
                if let content = try? String(contentsOf: targetURL, encoding: .utf8) {
                    let rawLines = content.split(separator: "\n", omittingEmptySubsequences: true)
                    let tail = rawLines.suffix(4000)
                    let baseLine = max(1, rawLines.count - tail.count + 1)
                    parsed.reserveCapacity(tail.count)
                    for (offset, sub) in tail.enumerated() {
                        let line = String(sub)
                        let level = DiagnosticLogEntry.classify(line)
                        if level == .error { errTotal += 1 }
                        if level == .warning { warnTotal += 1 }
                        parsed.append(DiagnosticLogEntry(
                            id: baseLine + offset,
                            lineNumber: baseLine + offset,
                            text: line,
                            level: level
                        ))
                    }
                }
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.hasPreviousLog = prevExists
                self.fileSizeBytes = sizeBytes
                self.entries = parsed
                self.errorCount = errTotal
                self.warningCount = warnTotal
                self.lastRefreshedAt = Date()
            }
        }
    }

    func clearCurrentLog() {
        guard source == .current, let url = activeURL else { return }
        try? "".write(to: url, atomically: true, encoding: .utf8)
        reload()
    }

    func rawTextForExport() -> String {
        filteredEntries.map(\.text).joined(separator: "\n")
    }
}

struct LogView: View {
    @StateObject private var model = DiagnosticLogModel()
    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedEntryID: Int?
    @State private var copiedAll = false

    var body: some View {
        let shown = model.filteredEntries

        VStack(spacing: 0) {
            summaryHeader
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)

            filterStrip
                .padding(.bottom, 8)

            Divider()
                .opacity(colorScheme == .dark ? 0.5 : 0.4)

            if shown.isEmpty {
                ContentUnavailableView {
                    Label(
                        model.entries.isEmpty ? String(localized: "No Diagnostic Logs") : String(localized: "No Matching Entries"),
                        systemImage: model.entries.isEmpty ? "doc.text.magnifyingglass" : "line.3.horizontal.decrease.circle"
                    )
                } description: {
                    Text(
                        model.entries.isEmpty
                            ? String(localized: "Runtime events, SSH diagnostics, and sync logs will appear here.")
                            : String(localized: "Try clearing the active filter or search query.")
                    )
                } actions: {
                    if !model.entries.isEmpty {
                        Button(String(localized: "Reset Filters")) {
                            model.filter = .all
                            model.searchText = ""
                        }
                        .appleProminentButton()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(shown) { entry in
                            logRow(entry)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .refreshable {
                    model.reload()
                }
            }
        }
        .appleGroupedBackground()
        .navigationTitle("Diagnostic Logs")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $model.searchText, prompt: Text("Filter logs"))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    HapticsPreference.impact()
                    model.liveFollow.toggle()
                } label: {
                    Image(systemName: model.liveFollow ? "pause.circle.fill" : "play.circle")
                        .foregroundStyle(model.liveFollow ? Color.accentColor : Color.secondary)
                }
                .accessibilityLabel(model.liveFollow ? "Pause auto-refresh" : "Resume auto-refresh")

                Menu {
                    Button {
                        HapticsPreference.impact()
                        model.newestFirst.toggle()
                    } label: {
                        Label(
                            model.newestFirst ? String(localized: "Oldest First") : String(localized: "Newest First"),
                            systemImage: "arrow.up.arrow.down"
                        )
                    }

                    Button {
                        let text = model.rawTextForExport()
                        guard !text.isEmpty else { return }
                        UIBridge.sendPasteboard(str: text)
                        HapticsPreference.impact()
                        copiedAll = true
                    } label: {
                        Label(
                            copiedAll ? String(localized: "Copied") : String(localized: "Copy Visible Logs"),
                            systemImage: "doc.on.doc"
                        )
                    }
                    .disabled(shown.isEmpty)

                    if let url = model.activeURL, FileManager.default.fileExists(atPath: url.path) {
                        ShareLink(item: url) {
                            Label(String(localized: "Share Log File"), systemImage: "square.and.arrow.up")
                        }
                    }

                    if model.source == .current, !model.entries.isEmpty {
                        Divider()
                        Button(role: .destructive) {
                            HapticsPreference.impact()
                            model.clearCurrentLog()
                        } label: {
                            Label(String(localized: "Clear Current Log"), systemImage: "trash")
                        }
                    }
                } label: {
                    Label("Actions", systemImage: "ellipsis.circle")
                }
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .onChange(of: model.source) { _, _ in model.reload() }
        .task(id: copiedEntryID) {
            guard copiedEntryID != nil else { return }
            try? await Task.sleep(for: .seconds(1.3))
            copiedEntryID = nil
        }
        .task(id: copiedAll) {
            guard copiedAll else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copiedAll = false
        }
    }

    private var summaryHeader: some View {
        VStack(spacing: 10) {
            if model.hasPreviousLog {
                Picker("Session", selection: $model.source) {
                    ForEach(LogSessionSource.allCases) { src in
                        Text(src.title).tag(src)
                    }
                }
                .pickerStyle(.segmented)
            }

            HStack(spacing: 10) {
                statChip(
                    title: String(localized: "Lines"),
                    value: "\(model.entries.count)",
                    tint: .primary
                )
                statChip(
                    title: String(localized: "Errors"),
                    value: "\(model.errorCount)",
                    tint: model.errorCount > 0 ? .red : .secondary
                )
                statChip(
                    title: String(localized: "Warnings"),
                    value: "\(model.warningCount)",
                    tint: model.warningCount > 0 ? .orange : .secondary
                )
                statChip(
                    title: String(localized: "Size"),
                    value: ByteCountFormatter.string(fromByteCount: model.fileSizeBytes, countStyle: .file),
                    tint: .secondary
                )
            }
        }
    }

    private func statChip(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
        )
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LogLevelFilter.allCases) { item in
                    let active = model.filter == item
                    Button {
                        HapticsPreference.impact()
                        model.filter = item
                    } label: {
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(active ? Color.accentColor : Color.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                active
                                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13)
                                    : Color(uiColor: .secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    active ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08),
                                    lineWidth: 0.6
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func logRow(_ entry: DiagnosticLogEntry) -> some View {
        let isCopied = copiedEntryID == entry.id
        return Button {
            UIPasteboard.general.string = entry.text
            HapticsPreference.impact()
            copiedEntryID = entry.id
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(entry.level.tint.opacity(entry.level == .info ? 0.35 : 0.85))
                    .frame(width: 3)
                    .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("#\(entry.lineNumber)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.tertiary)

                        if let badge = entry.level.badgeTitle {
                            Text(badge)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(entry.level.tint)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(entry.level.tint.opacity(0.14), in: Capsule())
                        }

                        Spacer(minLength: 4)

                        if isCopied {
                            Label(String(localized: "Copied"), systemImage: "checkmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.green)
                        }
                    }

                    Text(entry.text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isCopied
                            ? Color.green.opacity(0.45)
                            : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                        lineWidth: isCopied ? 1 : 0.5
                    )
            )
        }
        .buttonStyle(.plain)
    }
}
