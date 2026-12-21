// Apple's Translation framework: on the Mac, no key, macOS 26 or later.
import Foundation
import Translation
import TingCore

enum LingvaApple {
    /// A `TranslationSession` without a SwiftUI view exists from macOS 26 on.
    static var isAvailable: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// The engine on macOS 26 and later, else one that says why it cannot translate.
    static func engine(languages: [LingvaLanguage]) -> any LingvaEngine {
        if #available(macOS 26, *) { return LingvaAppleClient(languages: languages) }
        return LingvaUnavailableEngine(reason: "Apple: needs macOS 26 or later")
    }

    static let downloadHint = "System Settings › General › Language & Region › Translation Languages"
    /// Language & Region with its Translation Languages sheet open (`?translation`, found by trying; undocumented).
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension?translation")!
}

/// Apple's sessions need the source language: when the model has none, the local guess among the rows decides.
@available(macOS 26, *)
struct LingvaAppleClient: LingvaEngine {
    let languages: [LingvaLanguage]

    func translate(_ text: String, to target: LingvaLanguage, from source: LingvaLanguage?, key: String) async throws -> LingvaResult {
        let from = source ?? LingvaGuess.guess(text, among: languages)
        let response = try await session(from: from, to: target).translate(text)
        return LingvaResult(text: response.targetText, detected: from.code)
    }

    func translate(_ texts: [String], to target: LingvaLanguage, from source: LingvaLanguage?, key: String,
                   context: String?) async throws -> [String] {
        guard let first = texts.first else { return [] }
        let from = source ?? LingvaGuess.guess(first, among: languages)
        let requests = texts.map { TranslationSession.Request(sourceText: $0) }
        return try await session(from: from, to: target).translations(from: requests).map(\.targetText)
    }

    /// A session for an installed pair; a pair still to download or not offered by Apple fails with what to do.
    private func session(from source: LingvaLanguage, to target: LingvaLanguage) async throws -> TranslationSession {
        let pair = "\(source.badge)→\(target.badge)"
        let from = Locale.Language(identifier: source.code)
        let to = Locale.Language(identifier: target.code)
        switch await LanguageAvailability().status(from: from, to: to) {
        case .installed: return TranslationSession(installedSource: from, target: to)
        case .supported: throw LingvaFailure("Apple: download \(pair) in \(LingvaApple.downloadHint)")
        case .unsupported: throw LingvaFailure("Apple: \(pair) is not offered")
        @unknown default: throw LingvaFailure("Apple: \(pair) is not available")
        }
    }
}

/// An engine picked on a Mac that cannot run it: every row says why.
struct LingvaUnavailableEngine: LingvaEngine {
    let reason: String

    func translate(_ text: String, to target: LingvaLanguage, from source: LingvaLanguage?, key: String) async throws -> LingvaResult {
        throw LingvaFailure(reason)
    }

    func translate(_ texts: [String], to target: LingvaLanguage, from source: LingvaLanguage?, key: String,
                   context: String?) async throws -> [String] {
        throw LingvaFailure(reason)
    }
}
