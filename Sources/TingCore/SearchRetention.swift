import Foundation

/// The search a hidden panel keeps for its next open (`Config.keepSearchFor`). Each panel has its own, in
/// memory only; `Search` is what that panel needs to show it again. The caller gives the time, from a clock
/// that also runs while the Mac sleeps.
public struct SearchRetention<Search> {
    /// How long a search is kept. Zero is Off: it drops a kept search at once, so turning the setting on
    /// again does not bring it back.
    public var duration: Duration {
        didSet { if duration <= .zero { discard() } }
    }
    private var kept: (search: Search, closedAt: ContinuousClock.Instant)?

    public init(duration: Duration = .zero) { self.duration = duration }

    /// A search is kept; it may have expired since.
    public var holdsSearch: Bool { kept != nil }

    /// Keeps `search` of a panel closed at `closedAt`, instead of an earlier one. Off keeps nothing.
    public mutating func keep(_ search: Search, closedAt: ContinuousClock.Instant) {
        kept = duration > .zero ? (search, closedAt) : nil
    }

    /// The kept search when less than `duration` has passed since the close. It is given once.
    public mutating func take(at now: ContinuousClock.Instant) -> Search? {
        defer { discard() }
        guard let kept, kept.closedAt.duration(to: now) < duration else { return nil }
        return kept.search
    }

    public mutating func discard() { kept = nil }
}

extension SearchRetention: Sendable where Search: Sendable {}
