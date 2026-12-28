import SwiftUI

extension EnvironmentValues {
    /// Whether the Live tab is on, set once by the shell. Add to Live is
    /// offered only while it is, and cards read it here so nothing about
    /// Live is created, watched or kept in memory for someone who never
    /// turns it on.
    @Entry var liveIsOn = false
}

// MARK: What a card can become

extension LiveCandidate {
    /// A collection or playlist as its card shows it. `libraryID` is the
    /// library it was read from, and `HomeCollection.personalLibraryID` for
    /// one of the profile's own on Silo.
    init(collection: LibraryCollection, libraryID: Int) {
        let poster = collection.posterUrl.flatMap { $0.isEmpty ? nil : Artwork(url: $0, thumbhash: collection.posterThumbhash) }
        self.init(source: .collection(id: collection.id, kind: collection.kind, libraryID: libraryID),
                  name: collection.name, posters: poster.map { [$0] } ?? [], count: collection.itemCount)
    }

    /// A whole series.
    init(seriesID: String, title: String, posterURL: String?, posterThumbhash: String? = nil) {
        let poster = posterURL.flatMap { $0.isEmpty ? nil : Artwork(url: $0, thumbhash: posterThumbhash) }
        self.init(source: .series(id: seriesID), name: title, posters: poster.map { [$0] } ?? [])
    }

    /// A studio or network from Home's catalogue.
    init(brandID: String, name: String) {
        self.init(source: .studio(brandID: brandID), name: name)
    }

    /// Someone from a cast or crew list. `nativeID` is the server's own ID
    /// for them, where it has one.
    init(personID: Int, nativeID: String?, name: String, photoURL: String?, photoThumbhash: String? = nil) {
        let photo = photoURL.flatMap { $0.isEmpty ? nil : Artwork(url: $0, thumbhash: photoThumbhash) }
        self.init(source: .person(id: personID, nativeID: nativeID), name: name, photo: photo)
    }

    /// The series a poster stands for, or nil for a film or an episode.
    static func series(_ item: BrowseItem) -> LiveCandidate? {
        guard VividMediaType.isSeries(item.type), !item.contentId.isEmpty else { return nil }
        return LiveCandidate(seriesID: item.contentId, title: item.title, posterURL: item.posterUrl,
                             posterThumbhash: item.posterThumbhash)
    }

    /// Someone on a cast card, or nil when the server gave them no page.
    static func person(_ person: CastCrewPerson) -> LiveCandidate? {
        guard let id = person.personId.flatMap({ Int($0) }) else { return nil }
        return LiveCandidate(personID: id, nativeID: nil, name: person.name, photoURL: person.photoUrl,
                             photoThumbhash: person.photoThumbhash)
    }
}

extension LiveSource {
    /// The series a card stands for, or nil for anything that isn't one.
    static func series(type: String, id: String) -> LiveSource? {
        VividMediaType.isSeries(type) && !id.isEmpty ? .series(id: id) : nil
    }
}

// MARK: The menu row

/// Add to Live in a press-and-hold menu or a More menu. It reads Remove from
/// Live once the thing is a channel. The row looks the store up itself, and
/// only when its menu is drawn, so a card never redraws for Live.
struct AddToLiveMenuButton: View {
    let candidate: LiveCandidate

    var body: some View {
        let isChannel = LiveStore.shared.contains(candidate.source)
        Button {
            AddToLive.toggle(candidate)
        } label: {
            if isChannel {
                Label("Remove from Live", vividSymbol: VividSymbol.live)
            } else {
                Label("Add to Live", vividSymbol: VividSymbol.live)
            }
        }
    }
}

/// Adds or removes a channel from anywhere in the app, and says what
/// happened in a message over the page.
@MainActor
enum AddToLive {
    static func toggle(_ candidate: LiveCandidate) {
        let store = LiveStore.shared
        if let channel = channel(for: candidate, in: store) {
            if LivePlayback.shared.channelID == channel.id { LivePlayback.shared.stop() }
            store.remove(channel.id)
            LiveToast.show(String(localized: "\(channel.name) removed from Live",
                                  comment: "Message after removing a channel from the Live tab. The placeholder is the channel's name"))
        } else if store.isFull {
            #if os(tvOS)
            LiveToast.show(String(localized: "Live is full. Remove a channel first",
                                  comment: "Message when Add to Live is used with ten channels already"))
            #else
            LiveToast.show(String(localized: "Live is full",
                                  comment: "Message when Add to Live is used with ten channels already"))
            #endif
        } else {
            Task {
                if let channel = await store.quickAdd(candidate) {
                    LiveToast.show(String(localized: "\(channel.name) added to Live",
                                          comment: "Message after adding a channel to the Live tab. The placeholder is the channel's name"))
                } else {
                    LiveToast.show(String(localized: "\(candidate.name) couldn’t be added to Live",
                                          comment: "Message when adding a channel to the Live tab failed. The placeholder is its name"))
                }
            }
        }
    }

    /// The channel a card's source already is. A person's channel may carry
    /// the server's own ID for them, which a cast card doesn't have, so
    /// people are matched by number.
    private static func channel(for candidate: LiveCandidate, in store: LiveStore) -> LiveChannel? {
        if let channel = store.channel(candidate.id) { return channel }
        guard case .person(let wanted, _) = candidate.source else { return nil }
        return store.channels.first { channel in
            if case .person(let id, _) = channel.source { return id == wanted }
            return false
        }
    }
}

// MARK: Cards

extension View {
    /// Gives a card that has no menu of its own one with Open and Add to
    /// Live, while the Live tab is on and there's something to add.
    /// Otherwise the card is left exactly as it was. `candidate` is only
    /// worked out while Live is on.
    func addToLiveMenu(_ candidate: @escaping () -> LiveCandidate?, open: @escaping () -> Void) -> some View {
        modifier(AddToLiveCardMenu(candidate: candidate, open: open))
    }
}

private struct AddToLiveCardMenu: ViewModifier {
    let candidate: () -> LiveCandidate?
    let open: () -> Void
    @Environment(\.liveIsOn) private var liveIsOn

    @ViewBuilder
    func body(content: Content) -> some View {
        if liveIsOn, let candidate = candidate() {
            content.contextMenu {
                AddToLiveOpenButton(action: open)
                AddToLiveMenuButton(candidate: candidate)
            }
        } else {
            content
        }
    }
}

/// Open, first in the menu of a card that gained one for Add to Live.
struct AddToLiveOpenButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Open", systemImage: "chevron.forward")
        }
    }
}

/// Add to Live as the last row of a menu a card already has. Nothing while
/// the Live tab is off or there's nothing to add.
struct AddToLiveMenuRow: View {
    let candidate: () -> LiveCandidate?
    @Environment(\.liveIsOn) private var liveIsOn

    var body: some View {
        if liveIsOn, let candidate = candidate() {
            AddToLiveMenuButton(candidate: candidate)
        }
    }
}
