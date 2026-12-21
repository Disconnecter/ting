import Foundation

/// Requests and answers of Google Cloud Translation's basic `v2` API, with an API key.
public enum LingvaGoogle {
    static let url = URL(string: "https://translation.googleapis.com/language/translate/v2")!

    /// Google's code: "zh-CN" and "zh-TW" for the two Chinese scripts, the language alone otherwise.
    public static func code(_ language: LingvaLanguage) -> String {
        switch language.code {
        case "zh-Hans": "zh-CN"
        case "zh-Hant": "zh-TW"
        default: language.base
        }
    }

    /// Several texts in one request (up to 128), answers in their order. The key goes in a header, not the URL.
    public static func request(texts: [String], target: LingvaLanguage, source: LingvaLanguage?, key: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var fields = texts.map { ("q", $0) } + [("target", code(target)), ("format", "text")]
        if let source { fields.append(("source", code(source))) }
        request.httpBody = LingvaFormBody.encode(fields)
        request.timeoutInterval = 15
        return request
    }

    public static func decodeAll(_ data: Data) throws -> [LingvaResult] {
        struct Body: Decodable {
            struct Inner: Decodable { var translations: [Item] }
            struct Item: Decodable {
                var translatedText: String
                var detectedSourceLanguage: String?
            }
            var data: Inner
        }
        guard let items = (try? JSONDecoder().decode(Body.self, from: data))?.data.translations, !items.isEmpty else {
            throw LingvaFailure("Google: unexpected answer")
        }
        return items.map { LingvaResult(text: $0.translatedText, detected: $0.detectedSourceLanguage) }
    }

    public static func failure(status: Int, body: Data, server: String? = nil) -> LingvaFailure {
        // Google's front ends answer as "ESF" or "Google Frontend".
        if let proxy = LingvaFormBody.proxyFailure(status: status, body: body, server: server, servers: ["google", "esf"],
                                             engine: "Google") {
            return proxy
        }
        struct Body: Decodable {
            struct Inner: Decodable { var message: String }
            var error: Inner
        }
        let message = (try? JSONDecoder().decode(Body.self, from: body))?.error.message
        switch status {
        case 400 where message?.localizedCaseInsensitiveContains("API key") == true,
             403 where message?.localizedCaseInsensitiveContains("API key") == true:
            return LingvaFailure("Google: the key was refused (\(status))")
        case 429: return LingvaFailure("Google: too many requests (429)")
        default: return LingvaFailure("Google: \(message ?? "HTTP \(status)")")
        }
    }
}
