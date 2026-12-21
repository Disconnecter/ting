import Foundation

/// A misspelled word in the original text and its replacement.
public struct LingvaMisspelling: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String

    public init(range: NSRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }
}

/// The text after the spell checker, in pieces so the panel can mark what changed.
public struct LingvaCorrection: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        public var text: String
        public var changed: Bool

        public init(_ text: String, changed: Bool) {
            self.text = text
            self.changed = changed
        }
    }

    public var segments: [Segment]

    public init(segments: [Segment]) { self.segments = segments }

    public var text: String { segments.map(\.text).joined() }
    public var isChanged: Bool { segments.contains(where: \.changed) }

    /// Applies the misspellings (ranges in UTF-16 of `original`, in any order, non-overlapping).
    public static func apply(_ misspellings: [LingvaMisspelling], to original: String) -> LingvaCorrection {
        let source = original as NSString
        var segments: [Segment] = []
        var cursor = 0
        for item in misspellings.sorted(by: { $0.range.location < $1.range.location }) {
            guard item.range.location >= cursor, NSMaxRange(item.range) <= source.length else { continue }
            if item.range.location > cursor {
                segments.append(Segment(source.substring(with: NSRange(location: cursor, length: item.range.location - cursor)), changed: false))
            }
            segments.append(Segment(item.replacement, changed: true))
            cursor = NSMaxRange(item.range)
        }
        if cursor < source.length { segments.append(Segment(source.substring(from: cursor), changed: false)) }
        return LingvaCorrection(segments: segments)
    }
}
