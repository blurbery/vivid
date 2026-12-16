import Foundation
import OSLog

// MARK: - Diagnostics

extension HTTPClient {
    #if os(iOS) || os(tvOS)
    /// The lines for one request, which only ever see its method, templated
    /// path and start time.
    struct RequestTrace {
        let method: String
        let path: String
        let startedAt: ContinuousClock.Instant

        private func attrs(includesDuration: Bool = true) -> [String: DiagLogAttributeValue] {
            var attrs: [String: DiagLogAttributeValue] = ["method": .string(method), "path": .string(path)]
            if includesDuration { attrs["duration_ms"] = .int(HTTPClient.elapsedMilliseconds(since: startedAt)) }
            return attrs
        }

        /// Essential: to the user this is only "it didn't load", and it's the
        /// sign of the switch races the gate exists for.
        func identityChanged(_ message: String, includesDuration: Bool) {
            var attrs = attrs(includesDuration: includesDuration)
            attrs["outcome"] = .string(HTTPDiagnosticsOutcome.identityChanged)
            attrs["error_code"] = .string(HTTPDiagnosticsOutcome.identityChanged)
            DiagTrace.log(.essential, level: .warning, category: .network, tag: "HTTP", message: message, attrs: attrs)
        }

        /// A cancellation is ordinary and frequent, so verbose; a real
        /// transport failure is the evidence a connection report needs.
        func transportFailure(_ error: Error) {
            let isCancellation = (error as? URLError)?.code == .cancelled
            var attrs = attrs()
            attrs["outcome"] = .string(isCancellation ? HTTPDiagnosticsOutcome.cancelled : HTTPDiagnosticsOutcome.transportError)
            attrs["error_code"] = .string(HTTPDiagnosticsErrorCode.classify(transport: error))
            DiagTrace.log(
                isCancellation ? .verbose : .essential,
                level: isCancellation ? .debug : .error,
                category: .network,
                tag: "HTTP",
                message: isCancellation ? "request cancelled" : "transport failure",
                attrs: attrs
            )
        }

        /// A GET's first failure, which is being sent once more. A warning,
        /// not an error: if the second attempt fails too, that one is.
        func transportFailureBeforeRetry(_ error: Error) {
            var attrs = attrs()
            attrs["outcome"] = .string(HTTPDiagnosticsOutcome.transportError)
            attrs["error_code"] = .string(HTTPDiagnosticsErrorCode.classify(transport: error))
            attrs["attempt"] = .int(1)
            DiagTrace.log(.essential, level: .warning, category: .network, tag: "HTTP",
                          message: "transport failure, retrying", attrs: attrs)
        }

        func nonHTTPResponse() {
            var attrs = attrs()
            attrs["outcome"] = .string(HTTPDiagnosticsOutcome.invalidResponse)
            attrs["error_code"] = .string(HTTPDiagnosticsOutcome.invalidResponse)
            DiagTrace.log(.essential, level: .error, category: .network, tag: "HTTP", message: "non-http response", attrs: attrs)
        }

        /// Verbose: browsing issues hundreds of good requests a minute,
        /// which would push everything else out of the report's ring. Only a
        /// 2xx gets an outcome; whether another status is a fault is for
        /// `ensureSuccess` to say.
        func responseReceived(status: Int) {
            var attrs = attrs()
            attrs["status"] = .int(status)
            if (200..<300).contains(status) { attrs["outcome"] = .string(HTTPDiagnosticsOutcome.success) }
            DiagTrace.log(.verbose, level: .debug, category: .network, tag: "HTTP", message: "response received", attrs: attrs)
        }
    }

    /// Elapsed milliseconds on the monotonic clock, clamped so a report
    /// never shows a negative or overflowing duration.
    static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let (seconds, attoseconds) = (ContinuousClock.now - start).components
        let milliseconds = seconds.multipliedReportingOverflow(by: 1_000)
        guard !milliseconds.overflow else { return Int(Int32.max) }
        let total = milliseconds.partialValue.addingReportingOverflow(attoseconds / 1_000_000_000_000_000)
        guard !total.overflow else { return Int(Int32.max) }
        return Int(max(0, total.partialValue))
    }
    #endif

    /// The redacted outcome of a 401 retry.
    func logRefreshRetry(method: String, path: String, retried: Bool) {
        #if os(iOS) || os(tvOS)
        var attrs: [String: DiagLogAttributeValue] = [
            "method": .string(method),
            "path": .string(HTTPDiagnosticsPath.attribute(forRawPath: path)),
            "status": .int(401),
            "outcome": .string(retried ? HTTPDiagnosticsOutcome.retried : HTTPDiagnosticsOutcome.notRetried),
        ]
        if retried { attrs["attempt"] = .int(2) }
        DiagTrace.log(
            .essential,
            level: retried ? .info : .warning,
            category: .network,
            tag: "Auth",
            message: retried ? "401 retry" : "401 not retried",
            attrs: attrs
        )
        #endif
    }

    /// Whether a reply that failed to decode may have its first bytes logged.
    /// Sign-in replies hold tokens and a device sign-in's secret code, which
    /// never reach a log, so those keep only the shape of the failure.
    static func logsResponseBody(for path: String) -> Bool {
        !path.contains("/auth/")
    }

    /// Logs a decoding failure: the endpoint, the `DecodingError` case with
    /// the path where it failed, and the start of the body at private level,
    /// for a developer's own Console.
    static func logDecodingFailure(type: String, path: String, error: Error, data: Data) {
        let bodyPreview = logsResponseBody(for: path)
            ? String(data: data.prefix(1024), encoding: .utf8) ?? "<non-utf8 body>"
            : "<withheld>"
        var detail = "decode(\(type)) failed at \(path): "
        if let decodingError = error as? DecodingError {
            // The same path as the diagnostics line, so the two always agree.
            let failurePath = codingPathString(failureCodingPath(decodingError))
            switch decodingError {
            case .keyNotFound(let key, let context):
                detail += "keyNotFound key=\(key.stringValue) path=\(failurePath) — \(context.debugDescription)"
            case .typeMismatch(_, let context):
                detail += "typeMismatch path=\(failurePath) — \(context.debugDescription)"
            case .valueNotFound(_, let context):
                detail += "valueNotFound path=\(failurePath) — \(context.debugDescription)"
            case .dataCorrupted(let context):
                detail += "dataCorrupted path=\(failurePath) — \(context.debugDescription)"
            @unknown default:
                detail += String(describing: decodingError)
            }
        } else {
            detail += String(describing: error)
        }
        logger.error("\(detail, privacy: .public) body=\(bodyPreview, privacy: .private)")
        #if os(iOS) || os(tvOS)
        recordDecodingFailureDiagnostic(type: type, path: path, error: error)
        #endif
    }

    #if os(iOS) || os(tvOS)
    /// A decode failure for reports, by shape only: the type, the route, the
    /// `DecodingError` case and where in the payload. A model mismatch is
    /// rare and breaks a screen, so it's essential. The response body isn't
    /// a parameter, so it can never be logged from here.
    private static func recordDecodingFailureDiagnostic(type: String, path: String, error: Error) {
        let codingPath = (error as? DecodingError).map(failureCodingPath(_:)) ?? []
        DiagTrace.log(
            .essential,
            level: .error,
            category: .network,
            tag: "Decode",
            message: """
                decode failed \
                type=\(HTTPDecodingDiagnostics.typeName(type)) \
                coding path \(HTTPDecodingDiagnostics.codingPath(codingPath))
                """,
            attrs: [
                "path": .string(HTTPDiagnosticsPath.attribute(forRawPath: path)),
                "outcome": .string(HTTPDiagnosticsOutcome.decodeFailed),
                "error_code": .string(HTTPDiagnosticsErrorCode.classify(decoding: error)),
            ]
        )
    }
    #endif

    /// Where a `DecodingError` actually failed. For `keyNotFound` the missing
    /// key comes separately from the context, whose path only names the
    /// container, so it's added back: without it a missing field reads as
    /// its parent, losing the one name that says what to fix.
    static func failureCodingPath(_ error: DecodingError) -> [CodingKey] {
        switch error {
        case .keyNotFound(let key, let context):
            context.codingPath + [key]
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            context.codingPath
        @unknown default:
            []
        }
    }

    private static func codingPathString(_ path: [CodingKey]) -> String {
        path.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
    }
}
