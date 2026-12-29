//
//  TerminalSessionLog.swift
//  TamioModule
//
//  SecureCRT-style per-session terminal logging: configurable folder,
//  filename template ({name}, {host}, {date}, {time}), streaming UTF-8-safe
//  ANSI stripping, and asynchronous serial file writing that never blocks
//  terminal I/O.
//

import Foundation

public enum SessionLogSettings {
    public static let autoStartKey = "sb.moe.tamio.sessionLog.autoStart"
    public static let directoryKey = "sb.moe.tamio.sessionLog.directory"
    public static let filenameTemplateKey = "sb.moe.tamio.sessionLog.template"
    public static let stripANSIKey = "sb.moe.tamio.sessionLog.stripANSI"
    public static let defaultFilenameTemplate = "{name}_{date}_{time}.log"
    public static let settingsDidChangeNotification = Notification.Name("sb.moe.tamio.sessionLog.settingsDidChange")

    public static var autoStart: Bool {
        get { UserDefaults.standard.bool(forKey: autoStartKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: autoStartKey)
            NotificationCenter.default.post(name: settingsDidChangeNotification, object: nil)
        }
    }

    public static var stripANSI: Bool {
        get { UserDefaults.standard.object(forKey: stripANSIKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: stripANSIKey)
            NotificationCenter.default.post(name: settingsDidChangeNotification, object: nil)
        }
    }

    public static var customDirectoryPath: String? {
        get {
            let raw = UserDefaults.standard.string(forKey: directoryKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (raw?.isEmpty == false) ? raw : nil
        }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty {
                UserDefaults.standard.set(trimmed, forKey: directoryKey)
            } else {
                UserDefaults.standard.removeObject(forKey: directoryKey)
            }
            NotificationCenter.default.post(name: settingsDidChangeNotification, object: nil)
        }
    }

    public static var filenameTemplate: String {
        get {
            let raw = UserDefaults.standard.string(forKey: filenameTemplateKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (raw?.isEmpty == false) ? raw! : defaultFilenameTemplate
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: filenameTemplateKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: filenameTemplateKey)
            }
            NotificationCenter.default.post(name: settingsDidChangeNotification, object: nil)
        }
    }

    public static func defaultDirectoryURL() -> URL {
        let fm = FileManager.default
        #if os(macOS)
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
            return docs.appendingPathComponent("Tamio Logs", isDirectory: true)
        #else
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? fm.temporaryDirectory
            return docs.appendingPathComponent("SessionLogs", isDirectory: true)
        #endif
    }

    public static func resolvedDirectoryURL() -> URL {
        guard let custom = customDirectoryPath else { return defaultDirectoryURL() }
        let expanded = (custom as NSString).expandingTildeInPath
        guard !expanded.isEmpty else { return defaultDirectoryURL() }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    public static func sanitizeComponent(_ raw: String, fallback: String = "session") -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
            .union(.controlCharacters)
            .union(.newlines)
        var cleaned = raw.unicodeScalars.map { forbidden.contains($0) ? Character("-") : Character($0) }.map(String.init).joined()
        cleaned = cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        while cleaned.contains("  ") {
            cleaned = cleaned.replacingOccurrences(of: "  ", with: " ")
        }
        while cleaned.contains("--") {
            cleaned = cleaned.replacingOccurrences(of: "--", with: "-")
        }
        if cleaned.isEmpty { return fallback }
        if cleaned.count > 80 {
            cleaned = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.isEmpty ? fallback : cleaned
    }

    public static func makeFilename(
        name: String,
        host: String,
        date: Date = .init(),
        template: String = SessionLogSettings.filenameTemplate
    ) -> String {
        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.dateFormat = "yyyy-MM-dd"
        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.dateFormat = "HH-mm-ss"

        let safeName = sanitizeComponent(name, fallback: "session")
        let safeHost = sanitizeComponent(host, fallback: safeName)
        let activeTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? defaultFilenameTemplate
            : template

        var rendered = activeTemplate
            .replacingOccurrences(of: "{name}", with: safeName)
            .replacingOccurrences(of: "{host}", with: safeHost)
            .replacingOccurrences(of: "{date}", with: dateFmt.string(from: date))
            .replacingOccurrences(of: "{time}", with: timeFmt.string(from: date))

        rendered = sanitizeComponent(rendered, fallback: "\(safeName)_\(dateFmt.string(from: date))_\(timeFmt.string(from: date)).log")
        let lower = rendered.lowercased()
        if !lower.hasSuffix(".log"), !lower.hasSuffix(".txt") {
            rendered += ".log"
        }
        return rendered
    }

    public static func uniqueFileURL(
        in directory: URL,
        filename: String,
        fileManager: FileManager = .default
    ) -> URL {
        let candidate = directory.appendingPathComponent(filename, isDirectory: false)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }

        let ns = filename as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        for index in 2 ... 9999 {
            let nextName = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            let nextURL = directory.appendingPathComponent(nextName, isDirectory: false)
            if !fileManager.fileExists(atPath: nextURL.path) {
                return nextURL
            }
        }
        let stamp = Int(Date().timeIntervalSince1970)
        return directory.appendingPathComponent("\(stem)-\(stamp).\(ext.isEmpty ? "log" : ext)", isDirectory: false)
    }

    public static func savedLogFiles(in directory: URL = resolvedDirectoryURL()) -> [URL] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls
            .filter { ["log", "txt"].contains($0.pathExtension.lowercased()) }
            .sorted { lhs, rhs in
                let ld = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rd = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return ld > rd
            }
    }
}

/// Byte-level streaming ANSI/control stripper that keeps UTF-8 multi-byte
/// characters and escape sequences split across SSH chunks intact.
public struct StreamingANSIStripper: Sendable {
    private enum State {
        case ground
        case escape
        case csi
        case stringSequence // OSC, DCS, APC, PM
        case stringEscape
        case consumeOne // ESC ( X, ESC # X, etc.
    }

    private var state: State = .ground
    private var pendingCR = false
    private var sequenceLength = 0

    public init() {}

    public mutating func process(_ input: Data) -> Data {
        guard !input.isEmpty else { return Data() }
        var out = Data()
        out.reserveCapacity(input.count)

        for byte in input {
            switch state {
            case .ground:
                if byte == 0x1B { // ESC
                    if pendingCR {
                        out.append(0x0D)
                        pendingCR = false
                    }
                    state = .escape
                    sequenceLength = 0
                } else if byte == 0x0D { // CR
                    if pendingCR {
                        out.append(0x0D)
                    }
                    pendingCR = true
                } else if byte == 0x0A { // LF
                    pendingCR = false
                    out.append(0x0A)
                } else if byte == 0x09 || byte >= 0x20 { // TAB, printable ASCII, UTF-8 lead/continuation
                    if pendingCR {
                        out.append(0x0D)
                        pendingCR = false
                    }
                    if byte != 0x7F { // drop DEL
                        out.append(byte)
                    }
                } else {
                    // Drop noisy C0 controls (BEL, BS, NUL, etc.) in plain-text logs.
                    continue
                }

            case .escape:
                switch byte {
                case 0x5B: // '[' -> CSI
                    state = .csi
                    sequenceLength = 0
                case 0x5D, 0x50, 0x5F, 0x5E: // ']', 'P', '_', '^' -> OSC/DCS/APC/PM
                    state = .stringSequence
                    sequenceLength = 0
                case 0x28, 0x29, 0x2A, 0x2B, 0x23, 0x25: // '(', ')', '*', '+', '#', '%'
                    state = .consumeOne
                default:
                    state = .ground
                }

            case .csi:
                sequenceLength += 1
                if (0x40 ... 0x7E).contains(byte) || sequenceLength > 256 {
                    state = .ground
                }

            case .stringSequence:
                sequenceLength += 1
                if byte == 0x07 || sequenceLength > 4096 { // BEL terminator
                    state = .ground
                } else if byte == 0x1B {
                    state = .stringEscape
                }

            case .stringEscape:
                if byte == 0x5C { // '\' -> ST
                    state = .ground
                } else if byte == 0x07 {
                    state = .ground
                } else {
                    state = .stringSequence
                }

            case .consumeOne:
                state = .ground
            }
        }
        return out
    }

    public mutating func flush() -> Data {
        pendingCR = false
        state = .ground
        sequenceLength = 0
        return Data()
    }
}

public enum TerminalSessionLogError: LocalizedError, Sendable {
    case unsupportedLocalSession
    case failedToOpenFile(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedLocalSession:
            String(localized: "Session logging is only available for SSH sessions.")
        case let .failedToOpenFile(path):
            String(localized: "Could not open log file at \(path).")
        }
    }
}

/// Thread-safe per-session terminal logger backed by a dedicated serial queue.
public final class TerminalSessionLogger: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "sb.moe.tamio.sessionLog", qos: .utility)

    private var _isLogging = false
    private var _currentURL: URL?
    private var fileHandle: FileHandle?
    private var stripper = StreamingANSIStripper()
    private var stripANSI = true
    private var bytesWritten: Int64 = 0

    public var onUnexpectedStop: ((URL?, Error) -> Void)?

    public var isLogging: Bool {
        lock.withLock { _isLogging }
    }

    public var currentURL: URL? {
        lock.withLock { _currentURL }
    }

    public init() {}

    deinit {
        _ = stop()
    }

    @discardableResult
    public func start(
        name: String,
        host: String,
        directory: URL = SessionLogSettings.resolvedDirectoryURL(),
        template: String = SessionLogSettings.filenameTemplate,
        stripANSI: Bool = SessionLogSettings.stripANSI,
        date: Date = .init()
    ) throws -> URL {
        // Ensure any prior handle is cleanly closed before opening a new file.
        _ = stop(date: date)

        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let filename = SessionLogSettings.makeFilename(name: name, host: host, date: date, template: template)
        let url = SessionLogSettings.uniqueFileURL(in: directory, filename: filename, fileManager: fm)
        guard fm.createFile(atPath: url.path, contents: nil) else {
            throw TerminalSessionLogError.failedToOpenFile(url.path)
        }
        let handle = try FileHandle(forWritingTo: url)

        let headerDate = Self.bannerTimestamp(for: date)
        let hostText = host.isEmpty ? "" : " (\(host))"
        let header = "===== Tamio Session Log Started: \(headerDate) =====\nSession: \(name)\(hostText)\n==========================================================\n\n"
        let headerData = Data(header.utf8)
        try handle.write(contentsOf: headerData)

        queue.sync {
            self.fileHandle = handle
            self.stripper = StreamingANSIStripper()
            self.stripANSI = stripANSI
            self.bytesWritten = Int64(headerData.count)
        }
        lock.withLock {
            _isLogging = true
            _currentURL = url
        }
        return url
    }

    public func append(_ string: String) {
        guard !string.isEmpty else { return }
        guard lock.withLock({ _isLogging }) else { return }
        let raw = Data(string.utf8)
        queue.async { [weak self] in
            self?.writeOnQueue(raw)
        }
    }

    @discardableResult
    public func stop(date: Date = .init()) -> URL? {
        let stoppedURL: URL? = lock.withLock {
            guard _isLogging else { return nil }
            let url = _currentURL
            _isLogging = false
            _currentURL = nil
            return url
        }

        queue.sync {
            guard let handle = self.fileHandle else { return }
            let remaining = self.stripper.flush()
            if !remaining.isEmpty {
                try? handle.write(contentsOf: remaining)
            }
            let footer = "\n\n===== Tamio Session Log Ended: \(Self.bannerTimestamp(for: date)) =====\n"
            try? handle.write(contentsOf: Data(footer.utf8))
            try? handle.synchronize()
            try? handle.close()
            self.fileHandle = nil
            self.bytesWritten = 0
        }
        return stoppedURL
    }

    private func writeOnQueue(_ raw: Data) {
        guard let handle = fileHandle else { return }
        let payload = stripANSI ? stripper.process(raw) : raw
        guard !payload.isEmpty else { return }
        do {
            try handle.write(contentsOf: payload)
            bytesWritten += Int64(payload.count)
        } catch {
            try? handle.close()
            fileHandle = nil
            let failedURL = lock.withLock { () -> URL? in
                let url = _currentURL
                _isLogging = false
                _currentURL = nil
                return url
            }
            onUnexpectedStop?(failedURL, error)
        }
    }

    private static func bannerTimestamp(for date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return fmt.string(from: date)
    }
}
