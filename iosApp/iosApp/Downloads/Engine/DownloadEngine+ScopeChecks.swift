import Foundation

extension DownloadEngine {
    /// The checks that keep one profile's downloads apart from another's
    /// while the scope changes.
    enum ScopeCheck {
        /// The scope whose saved state is in memory. Nil without a scope and
        /// while the scope's file is still being read.
        static func loadedScope(current: DownloadScope?, loading: DownloadScope?) -> DownloadScope? {
            guard let current, loading != current else { return nil }
            return current
        }

        /// The downloads Remove All Downloads may delete: every record, only
        /// when the loaded scope and the server and profile active at this
        /// moment are both the one the person confirmed for.
        static func removeAllIds(
            confirmedFor scope: DownloadScope, loaded: DownloadScope?, active: DownloadScope?, recordIds: [String]
        ) -> [String] {
            loaded == scope && active == scope ? recordIds : []
        }

        /// Whether a deletion a player held back may run now: only when the
        /// loaded scope is still the active server and profile.
        static func allowsDeferredDeletion(loaded: DownloadScope?, active: DownloadScope?) -> Bool {
            loaded != nil && loaded == active
        }
    }

    /// The storage scans of the scope's folder. Only the newest scan of the
    /// current scope may publish its total.
    struct StorageScans {
        struct Scan: Equatable, Sendable {
            let scope: DownloadScope
            let number: UInt64
        }

        private var newest: UInt64 = 0

        /// A new scan of the scope, which replaces every earlier one.
        mutating func begin(_ scope: DownloadScope) -> Scan {
            newest &+= 1
            return Scan(scope: scope, number: newest)
        }

        /// The scope was left or replaced: no scan in flight may publish.
        mutating func invalidate() {
            newest &+= 1
        }

        func accepts(_ scan: Scan, currentScope: DownloadScope?) -> Bool {
            scan.number == newest && scan.scope == currentScope
        }
    }
}
