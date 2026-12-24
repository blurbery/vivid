import Foundation
import Observation

/// Silo's advisory age: an age a service such as Common Sense Media suggests
/// a movie or series for, which Silo sends beside the content rating as
/// `advisory_age` and `advisory_source`.
///
/// It is a recommendation, never the certification, so a page shows it as
/// plain text after the content rating and names who suggested it. A title
/// without one hasn't been looked up yet, which says nothing about who it
/// suits, so its page shows nothing. Emby and Jellyfin have no advisory.
///
/// Whether a page shows it is the Silo profile's `catalog.show_advisory_age`
/// (off unless the profile turned it on), held by `SiloAdvisoryAgeSetting`.
enum SiloAdvisoryAge {
    /// What a title page shows beside the content rating.
    struct Label: Equatable, Sendable {
        /// Who suggested the age, then the age, as in "Common Sense 13+".
        /// The same in every language, as in Silo's own apps: a service's
        /// name and a number.
        let text: String
        /// What VoiceOver reads in its place.
        let accessibilityLabel: String
    }

    /// The services Vivid can name. An advisory from any other source shows
    /// nothing, since a bare age would read as a certification.
    static func sourceName(_ source: String?) -> String? {
        switch source {
        case "commonsense": "Common Sense"
        case "mdblist": "MDBList"
        default: nil
        }
    }

    /// Silo's advisory ages run from 1 to 21, the range its profile limit
    /// takes. Anything else isn't an age to show.
    static let ages = 1...21

    static func label(age: Int?, source: String?, type: String, provider: MediaServerProvider, isShown: Bool) -> Label? {
        guard isShown, provider == .silo,
              VividMediaType.isMovieLibrary(type) || VividMediaType.isSeries(type),
              let age, ages.contains(age), let name = sourceName(source) else { return nil }
        return Label(
            text: "\(name) \(age)+",
            accessibilityLabel: String(
                localized: "\(name) suggests age \(age) and up",
                comment: "VoiceOver label for the advisory age on a movie or series page, e.g. Common Sense suggests age 13 and up"
            )
        )
    }

    static func label(for detail: ItemDetail, provider: MediaServerProvider, isShown: Bool) -> Label? {
        label(age: detail.advisoryAge, source: detail.advisorySource, type: detail.type, provider: provider, isShown: isShown)
    }

    /// The label for a title on the active server and profile. It reads only
    /// what `SiloAdvisoryAgeSetting` already holds, so a page never waits
    /// for, or sends, a settings request to draw it, and a title without an
    /// advisory doesn't read the setting at all.
    @MainActor
    static func label(for detail: ItemDetail) -> Label? {
        guard detail.advisoryAge != nil, detail.advisorySource != nil else { return nil }
        return label(for: detail, provider: MediaServerProvider.active, isShown: SiloAdvisoryAgeSetting.shared.showsAge)
    }

    /// As Silo's own apps read the setting: only `true` is on.
    static func isOn(_ value: SettingJSONValue?) -> Bool {
        value == .bool(true)
    }
}

/// What `SiloAdvisoryAgeSetting` needs from the settings service. The live
/// one is `VividSiloAdvisoryAgeTransport`; tests supply their own.
protocol SiloAdvisoryAgeTransport: Sendable {
    func capabilities(_ identity: HTTPRequestIdentity) async -> SettingsCapabilitiesResult
    func isOn(_ identity: HTTPRequestIdentity) async throws -> Bool
    func setOn(_ value: Bool, mutationId: String, identity: HTTPRequestIdentity) async throws
}

struct VividSiloAdvisoryAgeTransport: SiloAdvisoryAgeTransport {
    func capabilities(_ identity: HTTPRequestIdentity) async -> SettingsCapabilitiesResult {
        await VividAPI.shared.getContractCapabilities(requestIdentity: identity)
    }

    func isOn(_ identity: HTTPRequestIdentity) async throws -> Bool {
        let row = try await VividAPI.shared.getEffectiveValue(
            of: .catalogShowAdvisoryAge, profileId: identity.profileId, requestIdentity: identity
        )
        return SiloAdvisoryAge.isOn(row?.value)
    }

    func setOn(_ value: Bool, mutationId: String, identity: HTTPRequestIdentity) async throws {
        try await VividAPI.shared.putValue(
            of: .catalogShowAdvisoryAge, scope: .profile, value: .bool(value), mutationId: mutationId,
            profileId: identity.profileId, requestIdentity: identity
        )
    }
}

/// The active Silo profile's `catalog.show_advisory_age`: whether movie and
/// series pages show the advisory age.
///
/// The app root reads it with the session's other server answers: at
/// sign-in, on a profile or server change and on each foreground. Settings
/// reads it again when its page opens. A title page only reads what is held
/// here, so opening one sends nothing, and until the server has answered for
/// this server and profile (a slow or failed read, a server without the
/// setting, Emby or Jellyfin) the page shows no age and Settings no switch.
@Observable @MainActor
final class SiloAdvisoryAgeSetting {
    static let shared = SiloAdvisoryAgeSetting(
        transport: VividSiloAdvisoryAgeTransport(),
        activeIdentity: { liveIdentity() },
        activeKey: { liveKey() }
    )

    private struct Answer {
        let key: String
        /// What the switch and the pages show.
        var isOn: Bool
        /// What the server last confirmed, to go back to if a change fails.
        var saved: Bool
    }

    private var answer: Answer?
    /// The last change couldn't be saved, and the switch went back.
    private(set) var saveFailed = false

    @ObservationIgnored private let transport: any SiloAdvisoryAgeTransport
    @ObservationIgnored private let activeIdentity: @MainActor () -> HTTPRequestIdentity?
    /// The active server and profile, for the pages that only compare it.
    @ObservationIgnored private let activeKey: @MainActor () -> String?
    /// Only the latest read may answer, so a slow reply for another profile
    /// can't land after a newer one.
    @ObservationIgnored private var reads = 0
    /// A read that started before a change must not put the old value back.
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    /// The read under way and whose it is, so sign-in, a profile change and
    /// Settings opening together ask the server once.
    @ObservationIgnored private var reading: (key: String?, task: Task<Void, Never>)?

    init(
        transport: any SiloAdvisoryAgeTransport,
        activeIdentity: @escaping @MainActor () -> HTTPRequestIdentity?,
        activeKey: (@MainActor () -> String?)? = nil
    ) {
        self.transport = transport
        self.activeIdentity = activeIdentity
        self.activeKey = activeKey ?? { activeIdentity().map(Self.key) }
    }

    /// Nil until the server has said, for the active server and profile,
    /// that it has the setting.
    var isOn: Bool? {
        guard let answer, answer.key == activeKey() else { return nil }
        return answer.isOn
    }

    var showsAge: Bool { isOn == true }

    /// Whether Settings offers the switch.
    var isOffered: Bool { isOn != nil }

    func refresh() async {
        let key = activeKey()
        if let reading, reading.key == key { return await reading.task.value }
        let task = Task { await self.read() }
        reading = (key, task)
        await task.value
        if reading?.task == task { reading = nil }
    }

    private func read() async {
        reads += 1
        let read = reads
        // A change still being saved is read back once it has landed.
        await lastWrite?.value
        guard read == reads else { return }
        let startedEdits = edits
        guard let identity = activeIdentity(), MediaServerProvider.forServerID(identity.serverId) == .silo else {
            if answer != nil { answer = nil }
            if saveFailed { saveFailed = false }
            return
        }
        let key = Self.key(identity)
        let isCurrent = { [self] in
            read == reads && startedEdits == edits && activeKey() == key
        }

        let capabilities = await transport.capabilities(identity)
        guard isCurrent() else { return }
        switch capabilities {
        case .available(let contract):
            guard contract.supports(.catalogShowAdvisoryAge) else { return forget(key) }
        case .serverUpgradeRequired:
            return forget(key)
        case .failed:
            // Unknown, not unsupported: keep what an earlier read found.
            return
        }

        do {
            let isOn = try await transport.isOn(identity)
            guard isCurrent() else { return }
            if answer?.key != key || answer?.isOn != isOn || answer?.saved != isOn {
                answer = Answer(key: key, isOn: isOn, saved: isOn)
            }
            if saveFailed { saveFailed = false }
        } catch {
            guard isCurrent() else { return }
            switch SettingsAPIError.from(error) {
            case .unknownSetting, .serverUpgradeRequired: forget(key)
            default: break
            }
        }
    }

    /// Shows the change at once and saves it to the Silo profile. If the
    /// save fails the switch goes back to what the server holds. Changes are
    /// sent one at a time, and one overtaken by a later change isn't sent.
    func setOn(_ value: Bool) async {
        guard let identity = activeIdentity(), var current = answer, current.key == Self.key(identity),
              current.isOn != value else { return }
        edits += 1
        let edit = edits
        current.isOn = value
        answer = current
        if saveFailed { saveFailed = false }

        let previous = lastWrite
        let write = Task { [weak self] in
            await previous?.value
            await self?.save(value, edit: edit, identity: identity)
        }
        lastWrite = write
        await write.value
    }

    private func save(_ value: Bool, edit: Int, identity: HTTPRequestIdentity) async {
        guard edit == edits else { return }
        let key = Self.key(identity)
        do {
            try await transport.setOn(value, mutationId: newSettingMutationId(), identity: identity)
            guard answer?.key == key else { return }
            answer?.saved = value
        } catch {
            guard edit == edits, let current = answer, current.key == key, activeKey() == key else { return }
            answer = Answer(key: key, isOn: current.saved, saved: current.saved)
            saveFailed = true
        }
    }

    private func forget(_ key: String) {
        if answer?.key == key { answer = nil }
        if saveFailed { saveFailed = false }
    }

    /// The server and profile an answer belongs to. Not the address in use:
    /// a server moving to another of its addresses keeps its answer.
    private static func key(_ identity: HTTPRequestIdentity) -> String {
        "\(identity.serverId)|\(identity.profileId)"
    }

    private static func liveKey() -> String? {
        guard let serverId = ServerRegistry.shared.activeServerId,
              let profileId = AuthService.shared.profileId, !profileId.isEmpty else { return nil }
        return "\(serverId)|\(profileId)"
    }

    private static func liveIdentity() -> HTTPRequestIdentity? {
        let registry = ServerRegistry.shared
        guard let entry = registry.activeServer, registry.activeServerId == entry.id,
              let profileId = AuthService.shared.profileId, !profileId.isEmpty else { return nil }
        // The request goes to the address in use, which `TokenStore` checks
        // the captured address against.
        return HTTPRequestIdentity(
            serverId: entry.id, serverURL: registry.route(for: entry), profileId: profileId,
            clientFamily: AppleDeviceIdentity.current.clientFamily
        )
    }
}
