#if os(iOS)
import SwiftUI

/// Setting up a channel, new or already in Live: the line-up, which shows
/// what each choice does to the order, then its name and options. The main
/// button sends the line-up's cards to the guide.
///
/// It's a form in Vivid's glass sheet, pushed from the picker or shown on its
/// own for Edit Channel.
struct LiveSetupPage: View {
    let draft: LiveDraft
    let isWide: Bool
    let flight: LiveLineUpFlight
    let onLanded: (LiveChannel) -> Void
    /// True when the page is the sheet's first, which needs its own close
    /// button. Pushed, it has the system's back button.
    var showsClose = false

    @Environment(\.dismiss) private var dismiss
    @State private var options: LiveOptions
    @State private var name: String
    /// The cards are on their way to the guide.
    @State private var isLanding = false
    @State private var landings = 0
    /// Why the last press couldn't save it.
    @State private var refusal: LiveSetupSave.Refusal?

    init(draft: LiveDraft, isWide: Bool, flight: LiveLineUpFlight, onLanded: @escaping (LiveChannel) -> Void,
         showsClose: Bool = false) {
        self.draft = draft
        self.isWide = isWide
        self.flight = flight
        self.onLanded = onLanded
        self.showsClose = showsClose
        _options = State(initialValue: draft.editing?.options ?? LiveOptions())
        _name = State(initialValue: draft.editing?.name ?? draft.candidate.name)
    }

    private var isSeries: Bool { draft.candidate.source.kind == .series }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var shownName: String { trimmedName.isEmpty ? draft.candidate.name : trimmedName }

    var body: some View {
        Form {
            Section {
                lineUp
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section {
                LabeledContent("Name") {
                    TextField(draft.candidate.name, text: $name)
                        .multilineTextAlignment(.trailing)
                        .submitLabel(.done)
                        .accessibilityLabel("Channel name")
                }
            }
            Section {
                if isSeries {
                    Picker("Order", selection: $options.playsInOrder) {
                        Text("Shuffle").tag(false)
                        Text("In Order").tag(true)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Toggle("Unwatched Only", isOn: $options.unwatchedOnly)
                if draft.hasFilms {
                    Toggle("Tonight’s Film", isOn: $options.tonightsFilm)
                }
            }
            Section {
                // The detail page's glass Play button, as Calendar's title
                // sheet has.
                PhonePrimaryPillButton(
                    icon: draft.editing == nil ? "plus" : "checkmark",
                    title: draft.editing == nil ? String(localized: "Add to Live") : String(localized: "Done"),
                    action: land,
                    fullWidth: true
                )
                .environment(\.phoneDetailUsesTVStyle, false)
                .disabled(isLanding)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                if let refusal { Text(verbatim: refusal.words(for: draft)) }
            }
        }
        .navigationTitle(draft.editing == nil ? "New Channel" : "Edit Channel")
        .navigationBarTitleDisplayMode(.inline)
        .vividScrollContentBackgroundHidden()
        .background(Color.clear)
        .containerBackground(.clear, for: .navigation)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            if showsClose { VividSheetCloseItem { dismiss() } }
        }
        .interactiveDismissDisabled(isLanding)
        .sensoryFeedback(.success, trigger: landings)
    }

    /// The channel's name, how much it holds and its titles in the order
    /// they'll play.
    private var lineUp: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: shownName)
                .vividFont(size: isWide ? 22 : 24, weight: .bold)
                .foregroundStyle(Color.vividTextPrimary)
                .lineLimit(2)
            Text(verbatim: size)
                .vividFont(size: isWide ? 14 : 15, weight: .medium)
                .monospacedDigit()
                .foregroundStyle(Color.vividSecondaryText)
                .padding(.top, 1)
                .padding(.bottom, isWide ? 20 : 18)
            LiveLineUpView(draft: draft, options: options, style: isWide ? .touchWide : .touch, flight: flight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Room for the ring round what's on now.
        .padding(.horizontal, 4)
        .accessibilityElement(children: .contain)
    }

    private func land() {
        guard !isLanding else { return }
        var chosen = options
        // A name left as the source's own follows it if that's renamed.
        chosen.name = trimmedName.isEmpty || trimmedName == draft.candidate.name ? nil : trimmedName
        switch LiveSetupSave.save(draft, options: chosen, in: .shared) {
        case .success(let channel):
            refusal = nil
            isLanding = true
            landings += 1
            Task {
                // The cards lift off, then the sheet closes under them.
                await flight.drop { onLanded(channel) }
                isLanding = false
                // What's playing may have no place in the new timetable.
                if draft.editing != nil { LivePlayback.shared.timetableChanged(channel: channel.id) }
            }
        case .failure(let reason):
            refusal = reason
            UIAccessibility.post(notification: .announcement, argument: reason.words(for: draft))
        }
    }

    // MARK: How much there is

    private var size: String { Self.size(of: draft, unwatchedOnly: options.unwatchedOnly) }

    /// "8 titles · 21 hours", counting only what Unwatched Only leaves, which
    /// can be nothing.
    static func size(of draft: LiveDraft, unwatchedOnly: Bool) -> String {
        let amount: String
        let seconds: Double?
        if draft.candidate.source.kind == .series {
            let unwatched = draft.episodes.filter { !$0.isWatched }
            if unwatchedOnly, unwatched.count < draft.episodes.count {
                amount = String(localized: "\(unwatched.count) episodes")
                seconds = Self.total(unwatched.map(\.seconds))
            } else {
                amount = String(localized: "\(draft.count) episodes")
                seconds = draft.totalSeconds
            }
        } else {
            let unwatched = draft.titles.filter { !$0.isWatched }
            if unwatchedOnly, unwatched.count < draft.titles.count {
                amount = String(localized: "\(unwatched.count) titles")
                // A series' length isn't known here, so a mix shows no total.
                seconds = Self.total(unwatched.map(\.seconds))
            } else {
                amount = String(localized: "\(draft.count) titles")
                seconds = draft.totalSeconds
            }
        }
        guard let seconds, seconds >= 1800 else { return amount }
        let hours = (seconds / 3600).rounded()
        let length: String
        if hours > 72 {
            length = Duration.seconds((hours / 24).rounded() * 86400).formatted(.units(allowed: [.days], width: .wide))
        } else {
            length = Duration.seconds(hours * 3600).formatted(.units(allowed: [.hours], width: .wide))
        }
        return String(localized: "\(amount) · \(length)")
    }

    private static func total(_ lengths: [Double?]) -> Double? {
        var sum = 0.0
        for length in lengths {
            guard let length else { return nil }
            sum += length
        }
        return sum
    }
}

/// Edit Channel, opened from a channel's menu: the set-up on a sheet of its
/// own, once the channel's titles have loaded.
struct LiveEditSheet: View {
    let channel: LiveChannel
    let isWide: Bool
    let flight: LiveLineUpFlight
    let onLanded: (LiveChannel) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: LiveDraft?
    @State private var failed = false
    @State private var attempts = 0

    var body: some View {
        NavigationStack {
            if let draft {
                LiveSetupPage(draft: draft, isWide: isWide, flight: flight, onLanded: onLanded, showsClose: true)
            } else {
                waiting
                    .navigationTitle("Edit Channel")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { VividSheetCloseItem { dismiss() } }
            }
        }
        .liveGlassSheet(startsTall: true)
        .task(id: attempts) {
            failed = false
            do {
                draft = try await LiveStore.shared.draft(editing: channel)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    @ViewBuilder
    private var waiting: some View {
        if failed {
            ContentUnavailableView {
                Label("This channel couldn’t be loaded.", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Try Again") { attempts += 1 }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A title that's on later, in the sheet Calendar opens for a title, with
/// Watch Now to play it from its beginning.
struct LiveProgrammeSheet: View {
    let programme: LiveProgramme

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        ZStack {
                            Color.vividSurfaceVariant
                            if let url = programme.title.posterURL {
                                AsyncImageView(url: url, thumbhash: programme.title.posterThumbhash,
                                               targetSize: CGSize(width: 120, height: 180), contentMode: .fill)
                            }
                        }
                        .frame(width: 120, height: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: programme.title.title).vividFont(size: 20, weight: .bold).foregroundStyle(.white)
                            Text(verbatim: about).foregroundStyle(Color.vividSecondaryText)
                            Text(verbatim: when)
                                .vividFont(size: 14, weight: .semibold)
                                .monospacedDigit()
                                .foregroundStyle(.white)
                        }
                    }
                    PhonePrimaryPillButton(
                        icon: "play.fill",
                        title: String(localized: "Watch Now"),
                        action: {
                            dismiss()
                            LivePlayback.shared.play(programme)
                        },
                        fullWidth: true
                    )
                    .environment(\.phoneDetailUsesTVStyle, false)
                    if let overview = LiveSpoilers.overview(of: programme), !overview.isEmpty {
                        Text(verbatim: overview).vividFont(size: 15).foregroundStyle(Color.vividOnSurface)
                    }
                }
                .padding(20)
            }
            .navigationTitle(Text(verbatim: LiveStore.shared.channel(programme.channelID)?.name ?? ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { VividSheetCloseItem { dismiss() } }
        }
        .liveGlassSheet()
    }

    /// An episode's number and name, or a film's year and genres.
    private var about: String {
        if let episode = programme.episode {
            let number = String(localized: "S\(String(episode.season)):E\(String(episode.number))",
                                comment: "Season and episode number, for example S1:E3")
            return String(localized: "\(number) · \(LiveSpoilers.title(of: programme))")
        }
        let genres = programme.title.genres.prefix(2).formatted(.list(type: .and, width: .narrow))
        return [programme.title.year.map { String($0) }, genres.isEmpty ? nil : genres].compactMap { $0 }.joined(separator: " · ")
    }

    /// Its times, with the day when that isn't today.
    private var when: String {
        let start = programme.start.formatted(date: .omitted, time: .shortened)
        let end = programme.end.formatted(date: .omitted, time: .shortened)
        let range = String(localized: "\(start) to \(end)", comment: "A time range in Live, for example 8:43 pm to 11:29 pm")
        if Calendar.current.isDate(programme.start, inSameDayAs: .now) { return range }
        return programme.start.formatted(.dateTime.weekday(.wide)) + ", " + range
    }
}
#endif
