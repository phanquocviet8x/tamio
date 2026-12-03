//
//  DiagnosticLogTests.swift
//  TamioModuleTests
//

import Foundation
import TamioModule
import XCTest

final class DiagnosticLogTests: XCTestCase {
    func testParsesStructuredRecordWithTimestampLevelSubsystemAndTarget() {
        let line = "[2026-12-03 10:11:32.456] [diag:error:sftp] [target:prod-web-01] Permission denied opening /etc/nginx/nginx.conf"
        let entry = DiagnosticLogParser.parse(rawLine: line, sequence: 18)

        XCTAssertEqual(entry.sequence, 18)
        XCTAssertEqual(entry.timeString, "10:11:32")
        XCTAssertEqual(entry.fullTimestampString, "2026-12-03 10:11:32.456")
        XCTAssertEqual(entry.sequenceAndTimeText, "#18 10:11:32")
        XCTAssertEqual(entry.level, .error)
        XCTAssertEqual(entry.subsystem, .sftp)
        XCTAssertEqual(entry.sourceTag, "SFTP")
        XCTAssertEqual(entry.stream, .app)
        XCTAssertEqual(entry.contextLabel, "prod-web-01")
        XCTAssertEqual(entry.headline, "Permission denied opening /etc/nginx/nginx.conf")
        XCTAssertEqual(entry.rawLine, line)
    }

    func testParsesTeeCapturedDebugPrintAndUnwrapsQuotes() {
        let line = #"[2026-12-03 10:11:28.120] [stdout] "TamioStore: machineGroup is unreadable (corrupt); kept backup""#
        let entry = DiagnosticLogParser.parse(rawLine: line, sequence: 14)

        XCTAssertEqual(entry.timeString, "10:11:28")
        XCTAssertEqual(entry.stream, .stdout)
        XCTAssertEqual(entry.level, .error)
        XCTAssertEqual(entry.subsystem, .store)
        XCTAssertEqual(entry.sourceTag, "STORE")
        XCTAssertEqual(entry.headline, "machineGroup is unreadable (corrupt); kept backup")
    }

    func testParsesNSLogLineAndExtractsHostPortContext() {
        let line = "2026-12-03 10:11:27.812345+0800 Tamio[4821:19204] ssh handshake timeout to 203.0.113.10:22"
        let entry = DiagnosticLogParser.parse(rawLine: line, sequence: 9)

        XCTAssertEqual(entry.timeString, "10:11:27")
        XCTAssertEqual(entry.stream, .stderr)
        XCTAssertEqual(entry.level, .warning)
        XCTAssertEqual(entry.subsystem, .ssh)
        XCTAssertEqual(entry.contextLabel, "203.0.113.10:22")
        XCTAssertEqual(entry.headline, "ssh handshake timeout to 203.0.113.10:22")
    }

    func testParsesSFTPErrorPrefixAndExtractsMachineName() {
        let line = "[2026-12-03 10:12:01.005] [stdout] SFTP tokyo-edge Error: No such file"
        let entry = DiagnosticLogParser.parse(rawLine: line, sequence: 22)

        XCTAssertEqual(entry.level, .error)
        XCTAssertEqual(entry.subsystem, .sftp)
        XCTAssertEqual(entry.contextLabel, "tokyo-edge")
        XCTAssertEqual(entry.headline, "No such file")
    }

    func testFilterMatchesLevelSubsystemStreamAndLineQuery() {
        let e1 = DiagnosticLogParser.parse(
            rawLine: "[2026-12-03 10:11:32.000] [stderr] CloudSync: failed to sync record",
            sequence: 18
        )
        let e2 = DiagnosticLogParser.parse(
            rawLine: "[2026-12-03 10:11:33.000] [stdout] \"TamioStore init completed\"",
            sequence: 19
        )

        var filter = DiagnosticLogFilter()
        filter.toggle(.error)
        XCTAssertTrue(filter.matches(e1, query: ""))
        XCTAssertFalse(filter.matches(e2, query: ""))

        filter.toggle(.sync)
        XCTAssertTrue(filter.matches(e1, query: "record"))
        XCTAssertTrue(filter.matches(e1, query: "#18"))
        XCTAssertFalse(filter.matches(e1, query: "#19"))

        filter.stderrOnly = true
        XCTAssertTrue(filter.matches(e1, query: ""))
        filter.reset()
        XCTAssertFalse(filter.isActive)
        XCTAssertTrue(filter.matches(e2, query: "store"))
    }

    func testCaptureRotationAndInPlaceClearKeepWritingAlive() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TamioDiagTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let existingCurrent = tempDir.appendingPathComponent(DiagnosticLogCapture.currentFilename)
        try "[2026-12-02 23:59:59.000] [stderr] Previous crash trace\n".write(to: existingCurrent, atomically: true, encoding: .utf8)

        let capture = DiagnosticLogCapture(directoryURL: tempDir)
        capture.start(redirectStandardStreams: false)
        capture.record("SSH connected to 203.0.113.10:22", level: .info, subsystem: .ssh, target: "203.0.113.10:22")
        capture.flush()

        XCTAssertTrue(capture.hasPreviousLog)

        let prevSnapshot = await capture.loadSnapshot(from: .previous)
        XCTAssertEqual(prevSnapshot.entries.count, 1)
        XCTAssertEqual(prevSnapshot.entries.first?.headline, "Previous crash trace")

        let currentSnapshot = await capture.loadSnapshot(from: .current)
        XCTAssertGreaterThanOrEqual(currentSnapshot.entries.count, 2)
        XCTAssertTrue(currentSnapshot.entries.contains { $0.headline.contains("SSH connected") })

        capture.clearCurrentLog()
        let cleared = await capture.loadSnapshot(from: .current)
        XCTAssertTrue(cleared.entries.isEmpty)

        // Verify writes continue cleanly into the same truncated file handle after Clear.
        capture.record("After clear event", level: .warning, subsystem: .sync)
        capture.flush()
        let afterClear = await capture.loadSnapshot(from: .current)
        XCTAssertEqual(afterClear.entries.count, 1)
        XCTAssertEqual(afterClear.entries.first?.level, .warning)
        XCTAssertEqual(afterClear.entries.first?.subsystem, .sync)
        XCTAssertEqual(afterClear.entries.first?.headline, "After clear event")
    }
}
