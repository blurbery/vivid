#if os(tvOS)
import UIKit

/// Measures synopsis text, so a page can stop a long one at a full stop
/// rather than mid-sentence.
enum TVOverviewFit {
    static func height(of text: String, font: UIFont, width: CGFloat) -> CGFloat {
        ceil((text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil
        ).height)
    }

    /// The whole text when it fits, otherwise as many complete sentences as
    /// do. A first sentence too long to fit alone is the last resort, and the
    /// caller's line limit cuts it.
    static func wholeSentences(of text: String, font: UIFont, width: CGFloat, lines: Int) -> String {
        let limit = font.lineHeight * CGFloat(lines) + 1
        func fits(_ candidate: String) -> Bool {
            height(of: candidate, font: font, width: width) <= limit
        }
        if fits(text) { return text }
        var sentenceEnds: [String.Index] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .substringNotRequired]) { _, range, _, _ in
            sentenceEnds.append(range.upperBound)
        }
        for end in sentenceEnds.dropLast().reversed() {
            let candidate = text[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if fits(candidate) { return candidate }
        }
        return sentenceEnds.first.map { text[..<$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? text
    }
}
#endif
