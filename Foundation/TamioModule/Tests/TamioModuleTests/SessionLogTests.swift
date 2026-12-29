//
//  SessionLogTests.swift
//  TamioModuleTests
//

import Foundation
@testable import TamioModule
import XCTest

final class SessionLogTests: XCTestCase {
    func testFilenameTemplateSanitizationAndExtension() {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 29
        components.hour = 15
        components.minute = 4
        components.second = 9
        let date = Calendar(identifier: .gregorian).date(from: components)!

        let name = SessionLogSettings.makeFilename(
            name: "prod/web:01*",
            host: "10.0.0.8",
            date: date,
            template: "{name}_{host}_{date}_{time}"
        )
        XCTAssertEqual(name, "prod-web-01-_10.0.0.8_2026-12-29_15-04-09.log")
    }

    func testUniqueFileURLAvoidsCollisions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tamio-log-uniq-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = SessionLogSettings.uniqueFileURL(in: dir, filename: "srv.log")
        XCTAssertEqual(first.lastPathComponent, "srv.log")
        FileManager.default.createFile(atPath: first.path, contents: Data())

        let second = SessionLogSettings.uniqueFileURL(in: dir, filename: "srv.log")
        XCTAssertEqual(second.lastPathComponent, "srv-2.log")
        FileManager.default.createFile(atPath: second.path, contents: Data())

        let third = SessionLogSettings.uniqueFileURL(in: dir, filename: "srv.log")
        XCTAssertEqual(third.lastPathComponent, "srv-3.log")
    }

    func testStreamingANSIStripperHandlesSplitSequencesAndUTF8() {
        var stripper = StreamingANSIStripper()
        let chinese = "你好，世界".data(using: .utf8)!
        let splitIndex = chinese.count / 2
        let part1 = Data("\u{1B}[32".utf8)
        let part2 = Data("mOK\u{1B}[0m ".utf8) + chinese.prefix(splitIndex)
        let part3 = chinese.suffix(from: splitIndex) + Data("\u{1B}]0;title".utf8)
        let part4 = Data("\u{07}\r\nnext\u{1B}(B!\n".utf8)

        var output = Data()
        output.append(stripper.process(part1))
        output.append(stripper.process(part2))
        output.append(stripper.process(part3))
        output.append(stripper.process(part4))
        output.append(stripper.flush())

        XCTAssertEqual(String(decoding: output, as: UTF8.self), "OK 你好，世界\nnext!\n")
    }

    func testLoggerPersistsContentAndStripsANSI() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tamio-log-io-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = TerminalSessionLogger()
        let url = try logger.start(name: "Edge-1", host: "192.0.2.10", directory: dir, template: "{name}.log", stripANSI: true)
        XCTAssertTrue(logger.isLogging)
        logger.append("\u{1B}[1;34m$ ls\u{1B}[0m\r\nfile-a  中文目录\r\n")
        let stopped = logger.stop()
        XCTAssertEqual(stopped, url)
        XCTAssertFalse(logger.isLogging)

        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("Tamio Session Log Started"))
        XCTAssertTrue(text.contains("Session: Edge-1 (192.0.2.10)"))
        XCTAssertTrue(text.contains("$ ls\nfile-a  中文目录\n"))
        XCTAssertFalse(text.contains("\u{1B}"))
        XCTAssertTrue(text.contains("Tamio Session Log Ended"))
    }
}
