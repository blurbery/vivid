import Foundation
import os

/// How the address form reaches the server. Auto tries HTTPS, then HTTP
/// for a local address.
enum ServerProtocolChoice: CaseIterable, Hashable {
    case auto, https, http

    var title: String {
        switch self {
        case .auto: String(localized: "Auto", comment: "Server protocol choice that tries HTTPS, then HTTP")
        case .https: "HTTPS"
        case .http: "HTTP"
        }
    }

    var forcedScheme: String? {
        switch self {
        case .auto: nil
        case .https: "https"
        case .http: "http"
        }
    }
}

/// The server address form on iPhone, iPad and Apple TV: turns what was
/// typed into the addresses to try, then finds the one to use (see
/// ``ServerAddressSearch``).
@MainActor @Observable
final class ServerAddressForm {
    enum AddressProblem: Error {
        case missingHost, invalidHost, invalidPort

        var message: String {
            switch self {
            case .missingHost: String(localized: "Please enter a server host.")
            case .invalidHost: String(localized: "Please enter a valid server host.")
            case .invalidPort: String(localized: "Port must be a number between 1 and 65535.")
            }
        }
    }

    /// An address that answered as another type of server than the one
    /// chosen, offered to carry on with as that type.
    struct DetectedServer: Equatable {
        let provider: MediaServerProvider
        let address: String
    }

    var provider: MediaServerProvider = .silo
    var address = ""
    var protocolChoice: ServerProtocolChoice = .auto
    var port = ""
    var showsAdvanced = false
    private(set) var isBusy = false
    var message: String?
    /// Set in place of a message when the address is another type of server.
    var detectedServer: DetectedServer?
    /// The running Connect or Find, so Cancel, Back and leaving the page
    /// can stop it.
    @ObservationIgnored private var attempt: Task<Void, Never>?
    #if os(iOS)
    /// The server Find located, shown as the next page.
    var foundServer: ServerProbe?
    #endif

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app", category: "ServerSetup")

    typealias Locate = @MainActor @Sendable (String, MediaServerProvider) async throws -> ServerProbe
    typealias Use = @MainActor @Sendable (ServerProbe) async throws -> SetupStatus

    /// Finds a server without saving anything, and saves the one to use.
    @ObservationIgnored private let locate: Locate
    @ObservationIgnored private let use: Use
    /// Whether the address is one of a saved server's.
    @ObservationIgnored private let isSaved: @MainActor (String, MediaServerProvider) -> Bool
    @ObservationIgnored private let pause: ServerAddressSearch.Pause

    /// The arguments are for tests.
    init(locate: @escaping Locate = { try await AuthService.shared.locateServer(at: $0, provider: $1) },
         use: @escaping Use = { try await AuthService.shared.useServer($0) },
         isSaved: @escaping @MainActor (String, MediaServerProvider) -> Bool = {
             ServerRegistry.shared.savedServer(atAddress: $0, provider: $1) != nil
         },
         pause: @escaping ServerAddressSearch.Pause = { try? await Task.sleep(for: $0) }) {
        self.locate = locate
        self.use = use
        self.isSaved = isSaved
        self.pause = pause
    }

    /// First run: finds the server, saves and activates it, then moves on to
    /// sign-in.
    func connect(router: AppRouter) {
        guard !isBusy, let candidates = checkedCandidates() else { return }
        startConnect(router: router, candidates: candidates, provider: provider)
    }

    /// Connect again, as the type of server the address turned out to be,
    /// at the address that answered. The form keeps the type that was
    /// picked, so a later Connect checks the picked type again.
    func connectToDetectedServer(router: AppRouter) {
        guard !isBusy, let detected = detectedServer else { return }
        startConnect(router: router, candidates: [detected.address], provider: detected.provider)
    }

    private func startConnect(router: AppRouter, candidates: [String], provider: MediaServerProvider) {
        isBusy = true
        message = nil
        detectedServer = nil
        attempt = Task {
            let status = await savedAnswer(from: candidates, provider: provider)
            // Making the server active rebuilds the screens, which closes this
            // page and cancels the attempt. Once the server is saved and active
            // sign-in has to follow anyway, or the app is left on the server
            // choice until it's opened again.
            // An attempt cancelled before that leaves the page as Cancel left it.
            guard status != nil || !Task.isCancelled else { return }
            if let status {
                #if os(iOS) || os(tvOS)
                TVSavedAccountStore.shared.noteChosenServer()
                #endif
                router.resetToLogin()
                if status.needsSetup { router.navigate(to: .serverNeedsSetup) }
            }
            // `cancel()` has already cleared these, and a newer attempt may
            // have set them since.
            guard !Task.isCancelled else { return }
            isBusy = false
            attempt = nil
        }
    }

    #if os(iOS)
    /// Add Server: finds the server without saving anything.
    func find() {
        guard !isBusy, let candidates = checkedCandidates() else { return }
        startFind(candidates: candidates, provider: provider)
    }

    /// Find again, as the type of server the address turned out to be.
    func findDetectedServer() {
        guard !isBusy, let detected = detectedServer else { return }
        startFind(candidates: [detected.address], provider: detected.provider)
    }

    private func startFind(candidates: [String], provider: MediaServerProvider) {
        isBusy = true
        message = nil
        detectedServer = nil
        attempt = Task {
            let server = await firstAnswer(from: candidates, provider: provider)
            guard !Task.isCancelled else { return }
            if let server {
                if server.needsSetup {
                    message = String(localized: "This server still needs administrator setup.")
                } else {
                    foundServer = server
                }
            }
            isBusy = false
            attempt = nil
        }
    }
    #endif

    /// Stops a Connect or Find in progress, and the form keeps what was typed.
    /// Nothing it was doing shows an error afterwards. A Connect whose server
    /// had already answered and been made active still goes on to sign-in,
    /// as that server is now the one Vivid uses.
    func cancel() {
        guard let attempt else { return }
        attempt.cancel()
        self.attempt = nil
        isBusy = false
    }

    /// Drops the offer to carry on as another type of server, as Cancel or
    /// editing the address, port or protocol does.
    func dismissDetectedServer() {
        detectedServer = nil
    }

    private func checkedCandidates() -> [String]? {
        let result = Self.candidates(
            typed: address, portField: port, choice: protocolChoice, provider: provider,
            spelling: { ServerRegistry.shared.normalizedUserAddress($0) }
        )
        switch result {
        case .success(let candidates):
            return candidates
        case .failure(let problem):
            message = problem.message
            return nil
        }
    }

    /// Finds the server, then saves it and makes it the active one. Only the
    /// address the search settled on is saved, and nothing is once the search
    /// is cancelled. A server that answered but couldn't be saved shows that
    /// error rather than counting as unreachable.
    func savedAnswer(from candidates: [String], provider: MediaServerProvider) async -> SetupStatus? {
        guard let server = await firstAnswer(from: candidates, provider: provider) else { return nil }
        do {
            return try await use(server)
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
            return nil
        }
    }

    /// Finds the server without saving anything. When no address answers as
    /// the chosen type, the first in order that answered as another type, or
    /// was found to be one, is offered to carry on as that type, unless the
    /// address, port or protocol was edited meanwhile. Once cancelled it
    /// tries no more addresses and sets no message.
    func firstAnswer(from candidates: [String], provider: MediaServerProvider) async -> ServerProbe? {
        let choice = protocolChoice, typed = address, typedPort = port
        // The offer is for what was typed when the search started.
        func offer(_ detected: DetectedServer) {
            guard address == typed, port == typedPort, protocolChoice == choice else { return }
            detectedServer = detected
        }
        // Checking a saved server's address can save the identity its main
        // address reports, so those are asked only once the ones before fail.
        let overlaps = !candidates.contains { isSaved($0, provider) }
        let search = await ServerAddressSearch.first(of: candidates, overlaps: overlaps, pause: pause) { [locate] in try await locate($0, provider) }
        guard !Task.isCancelled else { return nil }
        if let server = search.answer { return server }
        var answered: [String] = []
        var mismatch: DetectedServer?
        for (candidate, error) in search.failures {
            if let error = error as? ServerTypeMismatch {
                if mismatch == nil { mismatch = DetectedServer(provider: error.detected, address: candidate) }
            } else if Self.hostAnswered(error) {
                answered.append(candidate)
            }
        }
        if let mismatch {
            offer(mismatch)
            return nil
        }
        // Only addresses whose host answered are asked what they are, so an
        // address with nothing behind it fails as quickly as before.
        for candidate in answered {
            guard !Task.isCancelled else { return nil }
            let found = await ServerAddressProbe.identify(candidate, order: ServerProduct.otherTypes(than: provider))
            guard !Task.isCancelled else { return nil }
            if let found, found != provider {
                offer(DetectedServer(provider: found, address: candidate))
                return nil
            }
        }
        let tried = candidates.joined(separator: ", ")
        let reason = search.failures.last?.error.localizedDescription ?? ""
        Self.log.error("No server answered at \(tried, privacy: .private): \(reason, privacy: .private)")
        if Self.autoSkippedPlainHTTP(candidates: candidates, choice: choice, typed: typed) {
            message = String(localized: "Could not reach a \(provider.name) server at that address. If it uses plain HTTP, choose HTTP or type the address with http://.")
        } else {
            message = String(localized: "Could not reach a \(provider.name) server at that address.")
        }
        return nil
    }

    /// Whether a failed check still heard from the host: an HTTP status or a
    /// reply it couldn't use, rather than no connection at all.
    nonisolated static func hostAnswered(_ error: Error) -> Bool {
        switch LoginPreparationFailure.classify(error, enteredPIN: false) {
        case .unreachable, .offline: false
        default: !(error is CancellationError)
        }
    }

    /// True when Auto tried only HTTPS because the host is public and no
    /// scheme was typed, so a plain-HTTP server needs HTTP chosen instead.
    nonisolated static func autoSkippedPlainHTTP(candidates: [String], choice: ServerProtocolChoice, typed: String) -> Bool {
        choice == .auto
            && !typed.trimmingCharacters(in: .whitespacesAndNewlines).contains("://")
            && !candidates.isEmpty
            && candidates.allSatisfy { $0.lowercased().hasPrefix("https://") }
    }

    /// The addresses to try for what was typed, in order, without
    /// duplicates. `spelling` gives each address the form the server list
    /// uses.
    static func candidates(
        typed: String, portField: String, choice: ServerProtocolChoice, provider: MediaServerProvider,
        spelling: (String) -> String
    ) -> Result<[String], AddressProblem> {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.missingHost) }
        let text = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !text.isEmpty else { return .failure(.missingHost) }

        let typedScheme = text.contains("://")
        guard let parts = URLComponents(string: typedScheme ? text : "https://" + text),
              let host = parts.percentEncodedHost, !host.isEmpty else { return .failure(.invalidHost) }

        let port: Int?
        if let typedPort = parts.port {
            port = typedPort
        } else {
            let field = portField.trimmingCharacters(in: .whitespacesAndNewlines)
            if field.isEmpty {
                port = nil
            } else if field.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }), let value = Int(field) {
                port = value
            } else {
                return .failure(.invalidPort)
            }
        }
        if let port, !(1...65535).contains(port) { return .failure(.invalidPort) }

        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }

        func address(scheme: String, port: Int?) -> String? {
            var components = URLComponents()
            components.scheme = scheme
            components.percentEncodedHost = host
            if let port, !(scheme == "https" && port == 443), !(scheme == "http" && port == 80) {
                components.port = port
            }
            components.percentEncodedPath = path
            return components.string
        }

        // Auto only falls back to plain HTTP on its own for a local address.
        // A public host gets plain HTTP only when it was asked for, so a
        // failed HTTPS connection never quietly sends the password in the
        // clear over the internet.
        let scheme = typedScheme ? parts.scheme?.lowercased() : nil
        let plainFallback = LocalNetworkHost.contains(host) || scheme == "http"
        let schemes = choice.forcedScheme.map { [$0] } ?? scheme.map { [$0] } ?? (plainFallback ? ["https", "http"] : ["https"])
        var addresses: [String] = []
        for scheme in schemes {
            guard let built = address(scheme: scheme, port: port) else { return .failure(.invalidHost) }
            addresses.append(built)
        }
        if choice == .auto, port == nil, provider == .silo || scheme == nil, plainFallback {
            guard let fallback = address(scheme: "http", port: provider == .silo ? 8090 : 8096) else { return .failure(.invalidHost) }
            addresses.append(fallback)
        }

        var seen = Set<String>()
        return .success(addresses.map(spelling).filter { seen.insert($0).inserted })
    }
}
