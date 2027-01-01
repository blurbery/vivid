import Foundation

/// A playlist's lists without what the viewer has hidden.
///
/// Each is worked out the first time it's asked for and kept until the
/// playlist or a choice changes, when the store makes another of these. A
/// list and its lookup always come from the same one. Someone who has hidden
/// nothing has none, and gets the playlist's lists as they are.
@MainActor
final class LiveSidebarFilter {
    private let contents: LivePlaylistContents
    private let groups: Set<String>
    private let streams: Set<Int>
    private let streamsByGroup: [String: Set<Int>]
    private var whole: LivePlaylistShown?
    private var byGroup: [String: LivePlaylistShown] = [:]

    /// Nil when nothing that's in the list is hidden.
    init?(_ contents: LivePlaylistContents, _ choices: LiveSidebarChoices) {
        let groups = Set(contents.groups.lazy.map(\.id).filter(choices.isHidden(category:)))
        var streams = Set<Int>(), streamsByGroup: [String: Set<Int>] = [:]
        for stream in choices.hiddenChannels {
            guard let channel = contents.channel(stream) else { continue }
            streams.insert(stream)
            if let group = channel.groupID { streamsByGroup[group, default: []].insert(stream) }
        }
        guard !groups.isEmpty || !streams.isEmpty else { return nil }
        self.contents = contents
        self.groups = groups
        self.streams = streams
        self.streamsByGroup = streamsByGroup
    }

    func isSame(as other: LiveSidebarFilter?) -> Bool {
        guard let other else { return false }
        return contents.id == other.contents.id && groups == other.groups && streams == other.streams
    }

    func hides(_ groupID: String) -> Bool { groups.contains(groupID) }

    /// The category with only the channels that are left counted.
    func counted(_ group: LivePlaylistGroup) -> LivePlaylistGroup {
        guard let hidden = streamsByGroup[group.id] else { return group }
        var group = group
        group.count = max(0, group.count - hidden.count { contents.channel($0)?.isHeading == false })
        return group
    }

    /// The playlist's own list, or a category's. A hidden category still has
    /// its channels, for the page that has it open. Nil when nothing in it is
    /// hidden, so the playlist's list is the one to use.
    func shown(in groupID: String?) -> LivePlaylistShown? {
        guard let groupID else {
            if let whole { return whole }
            let shown = contents.shown(withoutGroups: groups, streams: streams)
            whole = shown
            return shown
        }
        guard let hidden = streamsByGroup[groupID] else { return nil }
        if let shown = byGroup[groupID] { return shown }
        let shown = contents.shown(in: groupID, withoutStreams: hidden)
        byGroup[groupID] = shown
        return shown
    }
}
