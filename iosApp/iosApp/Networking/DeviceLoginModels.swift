import CryptoKit
import Foundation

/// Whether a Silo server offers device sign-in, from its public capability
/// document. `state` is `available` or `not_configured`.
struct DeviceLoginCapability: Codable, Equatable {
    let state: String
    /// Whether a start may carry a `binding`. Older servers leave it out.
    var sessionBinding: Bool? = nil

    var isAvailable: Bool { state == "available" }
}

/// Silo's list of sign-in providers (`GET /auth/providers`). A v2 server
/// reports `password_login`, which is false when no listed provider takes a
/// username and password: local password sign-in is off and only an OAuth
/// provider such as OIDC signs in (LDAP still takes passwords). Apps then
/// hide the password form. Older servers don't report it. To a request that
/// came through its private network, a server may also list a network
/// provider such as Tailscale.
struct SiloAuthProviderDiscovery: Decodable, Equatable {
    var passwordLogin: Bool? = nil
    /// The provider that already knows who owns this device, when one does.
    var networkSignIn: SiloNetworkSignIn? = nil

    private enum CodingKeys: String, CodingKey {
        case passwordLogin, items
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        passwordLogin = try container.decodeIfPresent(Bool.self, forKey: .passwordLogin)
        // An entry Vivid can't read is skipped, so it never costs the
        // password answer above.
        let entries = (try? container.decodeIfPresent([Entry].self, forKey: .items)) ?? []
        networkSignIn = entries.lazy.compactMap { $0.provider.flatMap(SiloNetworkSignIn.init) }.first
    }

    private struct Entry: Decodable {
        let provider: SiloAuthProvider?

        init(from decoder: Decoder) throws {
            provider = try? SiloAuthProvider(from: decoder)
        }
    }
}

/// One entry of Silo's provider list, with the fields a network sign-in uses.
struct SiloAuthProvider: Decodable {
    struct NetworkIdentity: Decodable {
        let displayName: String?
        let username: String?
    }

    let displayName: String
    let mode: String
    let networkIdentity: NetworkIdentity?
    let networkSignInPath: String?
}

/// Body that starts a device sign-in. `binding` ties the request to a secret
/// only this device holds (see ``DeviceLoginBinding``).
struct DeviceLoginStartRequest: Codable {
    let deviceName: String?
    let devicePlatform: String?
    var binding: String? = nil
}

/// `deviceCode` is the secret the device polls with and is never shown.
/// `userCode` is the code the approver sees, such as `4821-7730`.
/// `verificationUri` is the server's page for typing that code in, and
/// `verificationUriComplete` is the same page with the code filled in
/// (`/activate?code=`), for the QR code and the browser.
struct DeviceLoginStartResponse: Codable, Equatable {
    let deviceCode: String
    let userCode: String
    let matchCode: String
    let verificationUri: String
    let verificationUriComplete: String
    let expiresAt: Date
    let expiresIn: Int
    let interval: Int
    let deviceName: String
    let devicePlatform: String
}

/// Approves a waiting device sign-in for the signed-in account.
struct DeviceLoginDecisionRequest: Codable {
    let code: String
}

/// `bindingSecret` is required on every poll of a request started with a
/// binding.
struct DeviceLoginPollRequest: Codable {
    let deviceCode: String
    var bindingSecret: String? = nil
}

/// Withdraws a waiting device sign-in so its code can't be approved.
struct DeviceLoginCancelRequest: Codable {
    let deviceCode: String
}

struct DeviceLoginCancelResponse: Codable {
    let status: String
}

/// The tokens only arrive on the first `approved` reply: the server marks the
/// sign-in used straight away, so the device has to keep them from that
/// reply. A v2 server nests them under `tokens`, which
/// `SiloAPICompatibility` lifts to the top level. `expiresAt` comes with
/// `pending` only, and can be later than the start reply's.
struct DeviceLoginPollResponse: Codable {
    let status: String
    let pollAfter: Int?
    var expiresAt: Date? = nil
    let accessToken: String?
    let refreshToken: String?
    let expiresIn: Int64?
    let user: AuthUser?
    var profileId: String? = nil
    var profileToken: String? = nil
}

enum DeviceLoginStatus: String {
    case pending
    case approved
    case denied
    case expired
    case consumed
    case canceled
    case unknown

    /// Any status this app doesn't know reads as `.unknown`.
    init(raw: String) {
        self = DeviceLoginStatus(rawValue: raw) ?? .unknown
    }
}

/// A device sign-in's session binding: a 32-byte secret this device keeps,
/// and its SHA-256, both as base64url without padding. The server only
/// hands the tokens to a poll that sends the secret, so a copied device code
/// can't collect them.
struct DeviceLoginBinding: Equatable {
    let secret: String
    let binding: String

    init() {
        var generator = SystemRandomNumberGenerator()
        self.init(secretBytes: (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    init(secretBytes: [UInt8]) {
        secret = Self.base64URL(Data(secretBytes))
        binding = Self.base64URL(Data(SHA256.hash(data: Data(secretBytes))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
