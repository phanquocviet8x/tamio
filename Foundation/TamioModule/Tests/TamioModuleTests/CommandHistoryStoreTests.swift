import Foundation
import Testing
@testable import TamioModule

struct CommandHistoryStoreTests {
    @Test func prefixAndFuzzyRankingAndPersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("history.json")
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        let store = CommandHistoryStore(fileURL: file)
        store.record("docker ps -a", for: "server-a", now: base)
        store.record("docker compose up -d", for: "server-a", now: base.addingTimeInterval(60))
        store.record("docker compose up -d", for: "server-a", now: base.addingTimeInterval(120))
        store.record("systemctl restart nginx", for: "server-a", now: base.addingTimeInterval(180))
        store.record("systemctl status nginx", for: "server-b", now: base.addingTimeInterval(200))
        store.record(" secret-cmd", for: "server-a", now: base.addingTimeInterval(220))
        store.record("sshpass -p hunter2 ssh root@1.2.3.4", for: "server-a", now: base.addingTimeInterval(230))
        store.flushSync()

        let reloaded = CommandHistoryStore(fileURL: file)
        let docker = reloaded.suggestions(for: "docker", in: "server-a", now: base.addingTimeInterval(240))
        #expect(docker.map(\.command) == ["docker compose up -d", "docker ps -a"])
        #expect(docker.allSatisfy { $0.isPrefix })

        // Per-server isolation: server-b's command never leaks into server-a.
        let sysA = reloaded.suggestions(for: "systemctl", in: "server-a", now: base.addingTimeInterval(240))
        #expect(sysA.map(\.command) == ["systemctl restart nginx"])

        // Fuzzy subsequence match finds non-prefix command.
        let fuzzy = reloaded.suggestions(for: "dcp", in: "server-a", now: base.addingTimeInterval(240))
        #expect(fuzzy.first?.command == "docker compose up -d")
        #expect(fuzzy.first?.isPrefix == false)

        // Sensitive and leading-space commands are never recorded.
        let storedCommands = reloaded.entries(for: "server-a").map(\.command)
        #expect(!storedCommands.contains { $0.contains("secret") || $0.contains("sshpass") })
    }

    @Test func inputTrackerSuppressesSecretsAndHandlesEditing() {
        let tracker = CommandInputTracker()
        tracker.observeOutput("root@host's password: ")
        let secret = tracker.observeInput("hunter2\r")
        #expect(secret.completed == nil)

        tracker.observeOutput("\r\n[root@host ~]# ")
        let typed = tracker.observeInput("dockr\u{7F}er ps")
        #expect(typed.currentLine == "docker ps")
        let done = tracker.observeInput("\r")
        #expect(done.completed == "docker ps")
        #expect(done.currentLine.isEmpty)

        // Ctrl+C clears current line without recording.
        _ = tracker.observeInput("rm -rf foo")
        let aborted = tracker.observeInput("\u{03}\r")
        #expect(aborted.completed == nil)
    }
}
