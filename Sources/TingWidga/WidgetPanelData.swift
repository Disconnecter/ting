import Foundation

/// The latest record of one block for Ting's panels (Selecta and Launcha previews).
///
/// The resident writes it on stdout as `{"panelData":{...}}`, next to the state map and badge
/// requests. Only blocks of enabled widgets marked `selecta` or `launcha` cross the pipe, only
/// when their data changes, at most once a second per block. Ting keeps the records in memory
/// and never writes them to disk or to the log.
public struct WidgetPanelData: Codable, Equatable, Sendable {
    /// A record above this size is not sent; the panel says it is too large.
    /// After base64 the line stays within the 64 KiB that Ting reads.
    public static let byteLimit = 32_768

    public let id: String
    /// The record. Nil when `tooLarge`, or when an unchanged record only refreshes `at`.
    public let data: Data?
    public let tooLarge: Bool
    /// When the source last produced this record.
    public let at: Date

    public init(id: String, data: Data?, tooLarge: Bool = false, at: Date) {
        self.id = id
        self.data = data
        self.tooLarge = tooLarge
        self.at = at
    }

    /// A data-less refresh: the source produced the same record again.
    public var isRefresh: Bool { data == nil && !tooLarge }

    private enum CodingKeys: String, CodingKey { case id, data, tooLarge, at }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        data = try c.decodeIfPresent(Data.self, forKey: .data)
        tooLarge = try c.decodeIfPresent(Bool.self, forKey: .tooLarge) ?? false
        at = try c.decode(Date.self, forKey: .at)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(data, forKey: .data)
        if tooLarge { try c.encode(true, forKey: .tooLarge) }
        try c.encode(at, forKey: .at)
    }

    private struct Line: Codable { let panelData: WidgetPanelData }

    /// One newline-terminated stdout line.
    public func line() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Base64 has slashes; escaped they would double a record's size.
        encoder.outputFormatting = .withoutEscapingSlashes
        var body = try encoder.encode(Line(panelData: self))
        body.append(10)
        return body
    }

    /// Parses a line without its newline; nil for any other message.
    public static func decode(line: Data) -> WidgetPanelData? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Line.self, from: line).panelData
    }
}

/// What Ting keeps for one block: the last good record, bound for display.
public struct WidgetPanelEntry: Equatable, Sendable {
    public var data: Data?
    public var snapshot: WidgetSnapshot?
    public var tooLarge: Bool
    public var at: Date
    /// The record came from a resident that has exited. Dimmed until new data arrives.
    public var previousRun: Bool

    public init(data: Data?, snapshot: WidgetSnapshot?, tooLarge: Bool = false, at: Date, previousRun: Bool = false) {
        self.data = data
        self.snapshot = snapshot
        self.tooLarge = tooLarge
        self.at = at
        self.previousRun = previousRun
    }

    /// The next entry after a line. A record that does not bind keeps the last good one; the
    /// state map reports the failure. A refresh without a known record is ignored.
    public static func merge(_ old: WidgetPanelEntry?, _ item: WidgetPanelData, snapshot: WidgetSnapshot?) -> WidgetPanelEntry? {
        if item.tooLarge { return WidgetPanelEntry(data: nil, snapshot: nil, tooLarge: true, at: item.at) }
        guard item.data != nil else {
            guard var old else { return nil }
            old.at = item.at
            old.previousRun = false
            return old
        }
        guard let snapshot else { return old }
        return WidgetPanelEntry(data: item.data, snapshot: snapshot, at: item.at)
    }

    /// Binds the cached records again after the definitions changed. Off the main thread.
    public static func rebind(_ cache: [String: WidgetPanelEntry],
                              definitions: [String: WidgetDefinition]) -> [String: WidgetPanelEntry] {
        var result = cache
        for (id, entry) in cache {
            guard let data = entry.data, let widget = definitions[id],
                  let snapshot = try? WidgetSnapshot(widget: widget, data: data) else { continue }
            result[id]?.snapshot = snapshot
        }
        return result
    }
}
