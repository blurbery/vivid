import Foundation

/// Silo's subtitle translation (`/api/v2/subtitles/ai`). Every call goes
/// through `optionalSiloV2Request`, so it's nil, with nothing sent, when the
/// account isn't Silo or its server doesn't speak v2. The status check never
/// renews the session; a translation starts only after it said translation
/// is on, so the other calls' 401 renews it once like an ordinary request.
extension VividAPI {
    /// Whether subtitle translation is on for this server, account and
    /// profile. A server without the feature answers 404.
    func siloSubtitleTranslationStatus() async throws -> SiloSubtitleTranslation.Status? {
        try await siloSubtitleAI(
            method: "GET", path: "/api/v2/subtitles/ai/status",
            quietStatuses: [401, 403, 404], refreshesSession: false
        )
    }

    /// Asks Silo to translate a subtitle track. Sent once: Silo joins a
    /// repeat onto the job already running, or answers with the finished
    /// job when it has made this translation before.
    func siloStartSubtitleTranslation(
        _ request: SiloSubtitleTranslation.StartRequest
    ) async throws -> SiloSubtitleTranslation.StartResponse? {
        let body: Data
        do {
            body = try SiloRequestsCoding.encoder.encode(request)
        } catch {
            throw HTTPError.encodingFailed(underlying: error)
        }
        return try await siloSubtitleAI(
            method: "POST", path: "/api/v2/subtitles/ai/translate", body: body, quietStatuses: [429, 503]
        )
    }

    /// A translation job's state, for its progress and how it ended.
    func siloSubtitleTranslationJob(id: Int64) async throws -> SiloSubtitleTranslation.JobResponse? {
        try await siloSubtitleAI(method: "GET", path: "/api/v2/subtitles/ai/jobs/\(id)")
    }

    private func siloSubtitleAI<T: Decodable>(
        method: String,
        path: String,
        body: Data? = nil,
        quietStatuses: Set<Int> = [],
        refreshesSession: Bool = true
    ) async throws -> T? {
        guard let response = try await http.optionalSiloV2Request(
            method: method, path: path, body: body,
            quietStatuses: quietStatuses, refreshesSession: refreshesSession
        ) else { return nil }
        do {
            return try SiloRequestsCoding.decoder.decode(T.self, from: response.data)
        } catch {
            throw HTTPError.decodingFailed(type: String(describing: T.self), underlying: error)
        }
    }
}
