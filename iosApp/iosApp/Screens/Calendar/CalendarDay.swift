import SwiftUI

/// The day Calendar is showing, in the time zone it worked days out in. The
/// page loads again when either changes.
struct CalendarDay: Equatable {
    private let start: Date
    private let timeZone: String

    init(now: Date = Date(), calendar: Calendar = .current) {
        start = calendar.startOfDay(for: now)
        timeZone = calendar.timeZone.identifier
    }

    var key: String { "\(Int(start.timeIntervalSince1970)):\(timeZone)" }
}

extension View {
    /// Keeps `day` on the device's own day: at midnight, after a time-zone
    /// change, and when Vivid comes back after either.
    func tracksCalendarDay(_ day: Binding<CalendarDay>) -> some View {
        modifier(CalendarDayTracker(day: day))
    }
}

private struct CalendarDayTracker: ViewModifier {
    @Binding var day: CalendarDay
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
                update()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)) { _ in
                update()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { update() }
            }
            .onAppear(perform: update)
    }

    private func update() {
        let now = CalendarDay()
        if day != now { day = now }
    }
}
