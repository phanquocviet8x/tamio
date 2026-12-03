//
//  LogRedirect.swift
//  TamioMobile
//
//  Delegates to the shared `DiagnosticLogCapture` engine in `TamioModule` so
//  iOS and macOS share the exact same rotation, timestamped tee-pipe capture,
//  and in-place log truncation behavior.
//

import Foundation
import TamioModule

final class LogRedirect: @unchecked Sendable {
    static let shared = LogRedirect()

    var path: URL? { DiagnosticLogCapture.shared.currentURL }

    private init() {
        DiagnosticLogCapture.shared.start()
    }
}
