import Foundation

/// One engine's answer: the text and the source language it detected (its own code: "EN", "zh-CN").
public struct LingvaResult: Equatable, Sendable {
    public var text: String
    public var detected: String?

    public init(text: String, detected: String?) {
        self.text = text
        self.detected = detected
    }
}

/// An engine's refusal, said for the row: "DeepL: quota used up (456)".
public struct LingvaFailure: Error, Equatable, Sendable, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// Requests and answers of DeepL's `/v2/translate`.
public enum LingvaDeepL {
    /// Keys of the free plan end in `:fx` and have their own host.
    public static func host(forKey key: String) -> String {
        key.hasSuffix(":fx") ? "api-free.deepl.com" : "api.deepl.com"
    }

    /// The `target_lang` DeepL wants: plain "EN" and "PT" are deprecated there.
    public static func target(_ language: LingvaLanguage) -> String {
        switch language.code {
        case "en": "EN-US"
        case "pt": "PT-BR"
        case "zh-Hans": "ZH-HANS"
        case "zh-Hant": "ZH-HANT"
        default: language.base.uppercased()
        }
    }

    /// `source_lang` takes the language alone.
    public static func source(_ language: LingvaLanguage) -> String { language.base.uppercased() }

    public static func request(text: String, target: LingvaLanguage, source: LingvaLanguage?, key: String) -> URLRequest {
        request(texts: [text], target: target, source: source, key: key)
    }

    /// Several texts in one request (DeepL takes up to 50); the answer keeps their order. `context` steers
    /// the meaning without being translated or billed.
    public static func request(texts: [String], target: LingvaLanguage, source: LingvaLanguage?, key: String,
                               context: String? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://\(host(forKey: key))/v2/translate")!)
        request.httpMethod = "POST"
        request.setValue("DeepL-Auth-Key \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var fields = texts.map { ("text", $0) } + [("target_lang", Self.target(target))]
        if let source { fields.append(("source_lang", Self.source(source))) }
        if let context { fields.append(("context", context)) }
        request.httpBody = LingvaFormBody.encode(fields)
        request.timeoutInterval = 15
        return request
    }

    public static func decode(_ data: Data) throws -> LingvaResult {
        guard let first = try decodeAll(data).first else { throw LingvaFailure("DeepL: unexpected answer") }
        return first
    }

    public static func decodeAll(_ data: Data) throws -> [LingvaResult] {
        struct Body: Decodable {
            struct Item: Decodable {
                var text: String
                var detected_source_language: String?
            }
            var translations: [Item]
        }
        guard let items = (try? JSONDecoder().decode(Body.self, from: data))?.translations, !items.isEmpty else {
            throw LingvaFailure("DeepL: unexpected answer")
        }
        return items.map { LingvaResult(text: $0.text, detected: $0.detected_source_language) }
    }

    /// A short message for a status outside 200–299.
    /// `server`: the Server header. An answer that is not DeepL's (a proxy's HTML page) says so.
    public static func failure(status: Int, body: Data, server: String? = nil) -> LingvaFailure {
        if let proxy = LingvaFormBody.proxyFailure(status: status, body: body, server: server, servers: ["deepl"], engine: "DeepL") {
            return proxy
        }
        switch status {
        case 403: return LingvaFailure("DeepL: the key was refused (403)")
        case 429: return LingvaFailure("DeepL: too many requests (429)")
        case 456: return LingvaFailure("DeepL: quota used up (456)")
        default:
            struct Message: Decodable { var message: String }
            let message = (try? JSONDecoder().decode(Message.self, from: body))?.message
            return LingvaFailure("DeepL: \(message ?? "HTTP \(status)")")
        }
    }
}

/// `application/x-www-form-urlencoded` bodies and the proxy check both engines share.
enum LingvaFormBody {
    static func encode(_ fields: [(String, String)]) -> Data {
        Data(fields.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&").utf8)
    }

    private static func escape(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// An HTML page, or a Server header naming none of `servers`: a proxy answered, not the engine.
    static func proxyFailure(status: Int, body: Data, server: String?, servers: [String], engine: String) -> LingvaFailure? {
        let html = body.prefix(64).contains(UInt8(ascii: "<"))
        let foreign = server.map { name in !name.isEmpty && !servers.contains { name.lowercased().contains($0) } } ?? false
        guard html || foreign else { return nil }
        return LingvaFailure("Blocked by a proxy (\(status)), not \(engine): turn off \"Use the macOS proxy settings\" in Settings › Lingva")
    }
}
