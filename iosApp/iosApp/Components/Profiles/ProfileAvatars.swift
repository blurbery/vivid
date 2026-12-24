import SwiftUI

/// A round profile picture: the profile's image once it has loaded, and an
/// emoji, initial or person symbol before that or when there is none.
struct ProfileAvatarView: View {
    let avatar: String?
    var imageUrl: String?
    let name: String
    let size: CGFloat
    var backgroundColor: Color
    var textColor: Color
    var cacheScope: String?
    /// Whether an expired link, or a server that can't be reached, still
    /// shows the last copy of this picture. Off for a signed-out profile.
    var keepsLastPicture: Bool

    /// The last picture that appeared, as `pictureID` names it.
    @State private var shownPicture: String?

    init(
        avatar: String?,
        imageUrl: String? = nil,
        name: String,
        size: CGFloat,
        backgroundColor: Color = .vividSurfaceVariant,
        textColor: Color = .vividOnSurface,
        cacheScope: String? = nil,
        keepsLastPicture: Bool = true
    ) {
        self.avatar = avatar
        self.imageUrl = imageUrl
        self.name = name
        self.size = size
        self.backgroundColor = backgroundColor
        self.textColor = textColor
        self.cacheScope = cacheScope
        self.keepsLastPicture = keepsLastPicture
    }

    private var trimmedAvatar: String {
        avatar?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var resolvedImageURL: String? {
        // A relative link reads the address from the registry, so the avatar
        // updates when the address in use changes.
        if let url = ProfileAvatarResolver.serverResolvedImageURL(
            imageUrl, serverBase: ProfileAvatarResolver.serverBase(from: ServerRegistry.shared.activeServerRoute)
        ) { return url }
        let value = trimmedAvatar
        guard !value.isEmpty, ProfileAvatarResolver.isImage(value) else { return nil }
        return ProfileAvatarResolver.imageURL(
            for: value, serverBase: ProfileAvatarResolver.serverBase(from: ServerRegistry.shared.activeServerRoute)
        )
    }

    /// An emoji or short text chosen as the avatar.
    private var textAvatar: String? {
        let value = trimmedAvatar
        let lowered = value.lowercased()
        guard !value.isEmpty,
              !lowered.hasPrefix("upload:"),
              !lowered.hasPrefix("preset:"),
              !ProfileAvatarResolver.isImage(value) else { return nil }
        return value
    }

    /// A picture shown from its last copy goes, and the emoji or initial
    /// comes back, when the profile signs out and may no longer use it.
    private func pictureID(_ url: String) -> String {
        keepsLastPicture ? url : url + "|signed-out"
    }

    var body: some View {
        let url = resolvedImageURL
        ZStack {
            Circle()
                .fill(backgroundColor)
                .frame(width: size, height: size)
            if url == nil || shownPicture != url.map(pictureID) {
                fallback
            }
            if let url {
                AsyncImageView(
                    url: url,
                    contentMode: .fill,
                    placeholderStyle: .clear,
                    onImageLoaded: { shownPicture = pictureID(url) },
                    cacheScope: cacheScope,
                    keepsLastCopy: keepsLastPicture
                )
                .frame(width: size, height: size)
                .clipShape(Circle())
                .id((cacheScope ?? VividCacheScope.artwork) + pictureID(url))
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var fallback: some View {
        if let textAvatar {
            Text(verbatim: textAvatar)
                .font(.system(size: size * 0.45))
        } else if let initial = name.trimmingCharacters(in: .whitespacesAndNewlines).first {
            Text(verbatim: String(initial).uppercased())
                .font(.system(size: size * 0.34, weight: .semibold))
                .foregroundStyle(textColor)
        } else {
            Image(systemName: "person.fill")
                .font(.system(size: size * 0.36))
                .foregroundStyle(Color.vividSecondaryText)
        }
    }
}

/// Turns a profile's avatar value into a loadable image URL.
enum ProfileAvatarResolver {
    private static let absolutePrefixes = ["http://", "https://", "data:image/", "file://"]
    private static let schemePrefixes = ["http://", "https://", "data:image/", "content://", "file://"]
    private static let imageMarkers = ["/", ".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg", ".avif"]
    private static let slash = CharacterSet(charactersIn: "/")

    /// The server's own avatar URL, made absolute. The image pipeline can't
    /// decode SVG, so Silo's DiceBear presets are asked for as PNG and any
    /// other SVG (Silo's older bundled presets) is left out.
    static func serverResolvedImageURL(_ value: String?, serverBase: @autoclosure () -> String? = currentServerBase) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let png = DiceBearAvatar.pngURL(fromServerURL: trimmed) { return png }
        let lowered = trimmed.lowercased()
        // Everything before the first question mark, which may be nothing.
        let path = lowered.firstIndex(of: "?").map { String(lowered[..<$0]) } ?? lowered
        if path.hasSuffix(".svg") || path.hasSuffix("/svg") { return nil }
        if absolutePrefixes.contains(where: { lowered.hasPrefix($0) }) { return trimmed }
        guard trimmed.hasPrefix("/"), let base = serverBase() else { return nil }
        return base + trimmed
    }

    static func isImage(_ value: String) -> Bool {
        let lowered = value.lowercased()
        if lowered.hasPrefix("preset:") { return DiceBearAvatar.pngURL(forPreset: value) != nil }
        if schemePrefixes.contains(where: { lowered.hasPrefix($0) }) || lowered.hasPrefix("/") { return true }
        return imageMarkers.contains { lowered.contains($0) }
    }

    static func imageURL(for value: String, serverBase: @autoclosure () -> String? = currentServerBase) -> String? {
        let lowered = value.lowercased()
        if lowered.hasPrefix("preset:") { return DiceBearAvatar.pngURL(forPreset: value) }
        if schemePrefixes.contains(where: { lowered.hasPrefix($0) }) { return value }
        guard value.contains("/") else { return value }
        guard let base = serverBase() else { return nil }
        if value.hasPrefix("/") { return base + value }
        return base + "/" + value.trimmingCharacters(in: slash)
    }

    /// The address requests to the active server use, without surrounding
    /// whitespace or slashes, from the registry's snapshot, so it can be read
    /// on any thread (the Apple TV profile glow asks from off the main
    /// thread). A view passes `serverBase(from:)` of the observed address
    /// instead, so it updates when the address changes. Either is only read
    /// for a link that needs it.
    static var currentServerBase: String? {
        serverBase(from: ServerRegistry.activeServerRouteSnapshot)
    }

    /// `route` without surrounding whitespace or slashes, or nil when empty.
    static func serverBase(from route: String) -> String? {
        let base = route
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: slash)
        return base.isEmpty ? nil : base
    }
}

/// Silo's preset avatars, which come from the DiceBear HTTP API. Silo links
/// them as SVG, which the image pipeline can't decode, so Vivid asks DiceBear
/// for the same picture as PNG.
enum DiceBearAvatar {
    private static let host = "api.dicebear.com"
    /// Pixels per side: enough for the largest tile at 2x.
    private static let size = "256"
    private static let styleCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
    private static let seedCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-"
    )

    /// A DiceBear SVG URL from the server, such as
    /// `https://api.dicebear.com/9.x/fun-emoji/svg?seed=Felix`, as PNG with
    /// its other options kept. Nil for anything else. Options are sorted by
    /// name, as in ``pngURL(forPreset:)``, so a preset gives the same URL
    /// and cache entry by either route when Silo sends its usual options.
    static func pngURL(fromServerURL value: String) -> String? {
        guard var components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == host else { return nil }
        var path = components.path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count >= 3, path.last?.lowercased() == "svg" else { return nil }
        path[path.count - 1] = "png"
        components.path = path.joined(separator: "/")
        var items = components.queryItems ?? []
        if let index = items.firstIndex(where: { $0.name == "size" }) {
            items[index].value = size
        } else {
            items.append(URLQueryItem(name: "size", value: size))
        }
        components.queryItems = sorted(items)
        return components.string
    }

    /// The PNG for a `preset:dicebear:<style>:<seed>` value, with the options
    /// Silo uses for its own URL. Nil for any other value.
    static func pngURL(forPreset value: String) -> String? {
        let parts = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].lowercased() == "preset", parts[1] == "dicebear" else { return nil }
        let style = String(parts[2])
        let seed = String(parts[3])
        guard !style.isEmpty, style.unicodeScalars.allSatisfy(styleCharacters.contains),
              !seed.isEmpty, seed.count <= 64, seed.unicodeScalars.allSatisfy(seedCharacters.contains)
        else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/9.x/\(style)/png"
        components.queryItems = sorted([
            URLQueryItem(name: "backgroundType", value: "gradientLinear"),
            URLQueryItem(name: "radius", value: "24"),
            URLQueryItem(name: "seed", value: seed),
            URLQueryItem(name: "size", value: size),
        ])
        return components.string
    }

    /// Options in one order, so equal options make equal URLs.
    private static func sorted(_ items: [URLQueryItem]) -> [URLQueryItem] {
        items.sorted { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
    }
}

/// A gentle rocking while tiles are being arranged.
struct ProfileArrangeWobble: ViewModifier {
    let active: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(active: Bool) {
        self.active = active
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content.phaseAnimator([-1.8, 1.8]) { view, angle in
                view.rotationEffect(.degrees(angle))
            } animation: { _ in
                .easeInOut(duration: 0.14)
            }
        } else {
            content
        }
    }
}
