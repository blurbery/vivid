#if os(iOS)
import AppIntents
import Foundation

/// "Play Severance in Vivid": plays a film or series from the active
/// profile's library, for Siri, Spotlight and the Shortcuts app.
///
/// A film resumes or starts. A series plays the episode its page's Play
/// would. Vivid opens and gets a `vivid://play` link, as Resume Watching
/// does, so the title waits behind sign-in, Who's watching and the locks, and
/// plays only for the profile it was asked of.
///
/// Siri itself doesn't bring "Play …" to an ordinary intent like this one: it
/// looks for Apple's video schema, which `PlayVideoContentIntent` has from iOS
/// 27.3. This is for the Shortcuts app and Spotlight, from iOS 18. Its name,
/// the entity's IDs and the phrase are kept in people's shortcuts: don't
/// change them.
struct PlayTitleIntent: AppIntent {
    static let title: LocalizedStringResource = "Play a Title"
    static let description = IntentDescription("Plays a movie or series from your library in Vivid.")
    // `supportedModes` replaces this from iOS 26, which iOS 18 doesn't have.
    static let openAppWhenRun = true

    @Parameter(title: "Title", requestValueDialog: "What would you like to watch?")
    var target: LibraryTitleEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$target)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await Self.play(target.id)
        return .result()
    }

    /// Hands the app the link that plays a title, for this and for Siri's own
    /// video request (`PlayVideoContentIntent`).
    @MainActor
    static func play(_ id: String) async throws {
        // The profile is checked again here, where nothing can come between
        // that and the link, which the app then keeps for the same profile.
        guard let url = await PlayTitleLibrary.shared.link(forEntity: id),
              PlayTitleLibrary.Reference(id: id)?.domain == PlayTitleLibrary.currentOwner()
        else { throw PlayTitleError.notInLibrary }
        IntentDeepLink.deliver(url)
    }
}

enum PlayTitleError: Error, CustomLocalizedStringResourceConvertible {
    case notInLibrary

    var localizedStringResource: LocalizedStringResource { "This title isn't in your library." }
}

/// A film or series of the active profile's library. The ID holds a hash of
/// the server and profile beside the kind and the server's own item ID, so
/// one saved in a shortcut finds nothing for anyone else.
struct LibraryTitleEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Title"
    static let defaultQuery = LibraryTitleQuery()

    let id: String
    @Property(title: "Title") var name: String
    /// "Movie · 2024", which tells two titles of one name apart.
    let detail: String?

    init(_ title: PlayTitleLibrary.Title) {
        id = title.id
        detail = title.detail
        name = title.name
    }

    var displayRepresentation: DisplayRepresentation {
        guard let detail else { return DisplayRepresentation(title: "\(name)") }
        return DisplayRepresentation(title: "\(name)", subtitle: "\(detail)")
    }
}

struct LibraryTitleQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [LibraryTitleEntity] {
        await PlayTitleLibrary.shared.titles(withIDs: identifiers).map(LibraryTitleEntity.init)
    }

    /// Nothing found makes Siri say so, and more than one makes it ask.
    func entities(matching string: String) async throws -> [LibraryTitleEntity] {
        await PlayTitleLibrary.shared.titles(matching: string).map(LibraryTitleEntity.init)
    }

    /// The names Siri knows in "Play … in Vivid", and the first ones the
    /// Shortcuts app lists.
    func suggestedEntities() async throws -> [LibraryTitleEntity] {
        await PlayTitleLibrary.shared.suggestions().map(LibraryTitleEntity.init)
    }
}
#endif
