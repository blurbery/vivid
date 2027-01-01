import Foundation

/// The add screen's three fields, as typed.
struct LivePlaylistForm: Hashable, Sendable {
    /// An address, or a whole link with the login in it.
    var address = ""
    var username = ""
    var password = ""
}

/// Reads what people type or paste: a bare host, an address with a port or a
/// path, or the link their service gave them. A link is only read for its
/// address, username and password. It's never opened, as the list behind it
/// holds films and series too.
enum XtreamLogin {
    /// The logins to try, in order. An address typed without http or https
    /// gives two, https first.
    static func logins(from form: LivePlaylistForm) throws -> [LivePlaylistLogin] {
        guard let link = Link(form.address) else { throw LivePlaylistError.notALogin }
        let typed = (form.username.trimmed, form.password.trimmed)
        let username = typed.0.isEmpty ? link.username ?? "" : typed.0
        let password = typed.1.isEmpty ? link.password ?? "" : typed.1
        guard !username.isEmpty, !password.isEmpty else { throw LivePlaylistError.notALogin }
        let schemes = link.scheme.map { [$0] } ?? ["https", "http"]
        let logins = schemes.compactMap { scheme in
            link.server(scheme).map { LivePlaylistLogin(server: $0, username: username, password: password) }
        }
        guard !logins.isEmpty else { throw LivePlaylistError.notALogin }
        return logins
    }

    /// The three fields a pasted link fills in, or nil when it's only an
    /// address.
    static func fields(in text: String) -> LivePlaylistForm? {
        guard let link = Link(text), let username = link.username, let password = link.password, !username.isEmpty, !password.isEmpty,
              let server = link.server(link.scheme ?? "http", keepsPort: link.scheme == nil) else { return nil }
        let address = link.scheme == nil ? String(server.absoluteString.dropFirst("http://".count)) : server.absoluteString
        return LivePlaylistForm(address: address, username: username, password: password)
    }

    /// The same for a link that names a login and has only part of one. The
    /// part that's missing is blank, so it can't be made up from what was
    /// typed for another service. Nil for a whole login, or none.
    static func partialFields(in text: String) -> LivePlaylistForm? {
        guard let link = Link(text), link.username != nil || link.password != nil, fields(in: text) == nil,
              let server = link.server(link.scheme ?? "http", keepsPort: link.scheme == nil) else { return nil }
        let address = link.scheme == nil ? String(server.absoluteString.dropFirst("http://".count)) : server.absoluteString
        return LivePlaylistForm(address: address, username: link.username ?? "", password: link.password ?? "")
    }

    /// A link to an M3U list with no username and password in it, which
    /// can't be used to sign in.
    static func isListWithoutLogin(_ text: String) -> Bool {
        guard let link = Link(text), link.isList else { return false }
        return (link.username ?? "").isEmpty || (link.password ?? "").isEmpty
    }

    /// An address taken apart by hand. The links services give out often
    /// hold passwords nobody encoded, which `URLComponents` won't read.
    private struct Link {
        var scheme: String?
        var username: String?
        var password: String?
        /// Whether it ends in the name of an M3U list.
        let isList: Bool
        private let authority: String
        private let path: [String]

        init?(_ text: String) {
            var rest = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>").union(.whitespacesAndNewlines))
            if let mark = rest.range(of: "://") {
                let scheme = rest[..<mark.lowerBound].lowercased()
                guard scheme == "http" || scheme == "https" else { return nil }
                self.scheme = scheme
                rest = String(rest[mark.upperBound...])
            }
            var query = ""
            if let mark = rest.firstIndex(of: "?") {
                query = String(rest[rest.index(after: mark)...])
                rest = String(rest[..<mark])
            }
            let slash = rest.firstIndex(of: "/") ?? rest.endIndex
            var authority = String(rest[..<slash])
            var path = rest[slash...].split(separator: "/").map(String.init)
            let file = path.last?.lowercased() ?? ""
            isList = file == "get.php" || file.hasSuffix(".m3u") || file.hasSuffix(".m3u8")
            if let at = authority.lastIndex(of: "@") {
                let parts = authority[..<at].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                username = parts.first?.decoded
                password = parts.count > 1 ? parts[1].decoded : nil
                authority = String(authority[authority.index(after: at)...])
            }
            // A link to one stream has the login in its path, which must
            // never be kept as part of the address.
            if let kind = path.firstIndex(where: { ["live", "movie", "series"].contains($0.lowercased()) }), path.count > kind + 2 {
                username = path[kind + 1].decoded
                password = path[kind + 2].decoded
                path = Array(path[..<kind])
            } else if path.last?.lowercased().hasSuffix(".php") == true {
                path.removeLast()
            }
            for (name, value) in Self.fields(of: query) {
                if name == "username" { username = value.decoded }
                if name == "password" { password = value.decoded }
            }
            guard !authority.isEmpty, !authority.contains(where: \.isWhitespace) else { return nil }
            self.authority = authority
            self.path = path
        }

        /// A piece with no "=" is the rest of a value that had "&" in it.
        private static func fields(of query: String) -> [(String, String)] {
            var fields: [(String, String)] = []
            for piece in query.split(separator: "&", omittingEmptySubsequences: false) {
                if let equals = piece.firstIndex(of: "=") {
                    fields.append((piece[..<equals].lowercased(), String(piece[piece.index(after: equals)...])))
                } else if !fields.isEmpty {
                    fields[fields.count - 1].1 += "&" + piece
                }
            }
            return fields
        }

        /// `keepsPort` when the scheme is only a stand-in: 80 is said for a
        /// reason, and https is tried first.
        func server(_ scheme: String, keepsPort: Bool = false) -> URL? {
            guard var address = URLComponents(string: scheme + "://" + authority), let host = address.host, !host.isEmpty,
                  address.path.isEmpty, address.fragment == nil else { return nil }
            if let port = address.port {
                guard (1...65535).contains(port) else { return nil }
                if !keepsPort, port == (scheme == "https" ? 443 : 80) { address.port = nil }
            }
            address.host = host.lowercased()
            if !path.isEmpty { address.path = "/" + path.map(\.decoded).joined(separator: "/") }
            return address.url
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    /// As it is when it isn't really encoded, such as a password with a "%".
    var decoded: String { removingPercentEncoding ?? self }
}

/// Printed or logged by mistake, a login says nothing.
extension LivePlaylistLogin: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "LivePlaylistLogin" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

extension LivePlaylistForm: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "LivePlaylistForm" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}
