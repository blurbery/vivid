import Foundation

/// A query read as a title and the year it came out, as `dune 2021` and
/// `2021 dune` are.
///
/// It's only ever a second reading of the query. The number can also be part
/// of a title, as in Blade Runner 2049, so Search matches the query as typed
/// first and never leaves the number out of what it asks the server for.
struct SearchYear: Equatable {
    let year: Int
    /// The query without the year.
    let title: String

    /// The query's readings: the year last, then the year first. There are
    /// two only when both ends are years, as in `2001 1968`, and none when
    /// the query is just a number, as `1917` is.
    static func readings(of query: String) -> [SearchYear] {
        let scalars = query.unicodeScalars
        guard let first = scalars.firstIndex(where: isWord), let last = scalars.lastIndex(where: isWord) else { return [] }
        let lastStart = scalars[...last].lastIndex { !isWord($0) }.map(scalars.index(after:)) ?? first
        let firstEnd = scalars[first...].firstIndex { !isWord($0) } ?? scalars.endIndex
        guard lastStart > first else { return [] }

        var readings: [SearchYear] = []
        if let year = year(scalars[lastStart...last]) {
            readings.append(SearchYear(year: year, title: String(scalars[..<lastStart])))
        }
        if let year = year(scalars[first..<firstEnd]) {
            readings.append(SearchYear(year: year, title: String(scalars[firstEnd...])))
        }
        return readings
    }

    private static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.alphanumerics.contains(scalar)
    }

    /// Four digits that could be a release year.
    private static func year(_ word: Substring.UnicodeScalarView) -> Int? {
        guard word.count == 4, word.allSatisfy({ ("0"..."9").contains($0) }),
              let year = Int(String(word)), (1870...2199).contains(year) else { return nil }
        return year
    }
}
