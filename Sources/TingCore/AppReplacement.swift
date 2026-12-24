// Detects that the app on disk is no longer the one this process started from (#137): `brew upgrade`
// or a manual install replaced Ting.app while Ting ran. macOS then refuses Accessibility to apps
// Ting has not used yet, although `AXIsProcessTrusted()` stays true, so only the files can tell.
import Foundation

/// What identifies one file or folder on disk, whatever its name or the version inside it.
public struct FileIdentity: Equatable, Sendable {
    public var device: UInt64
    public var inode: UInt64
    /// Size and modification time catch a file rewritten in place. Zero for folders, whose own
    /// time changes with their content.
    public var size: Int64
    public var modified: Int64

    public init(device: UInt64, inode: UInt64, size: Int64 = 0, modified: Int64 = 0) {
        self.device = device
        self.inode = inode
        self.size = size
        self.modified = modified
    }
}

/// The installed app at one moment, read at its original paths; nil for what is not there.
public struct AppFiles: Equatable, Sendable {
    public var bundle: FileIdentity?
    public var executable: FileIdentity?

    public init(bundle: FileIdentity?, executable: FileIdentity?) {
        self.bundle = bundle
        self.executable = executable
    }
}

/// Compares the app on disk with the one this process started from. A replacement stays confirmed
/// for the life of the detector, so only a new process (with a new detector) starts clean.
public struct AppReplacementDetector: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case unchanged
        /// The app is not (completely) there: an installer may be at work, or the app was moved
        /// away. Not a replacement yet; look again.
        case missing
        case replaced
    }

    public let original: AppFiles
    public private(set) var state = State.unchanged

    /// Nil when the app was not complete at the start, so there is nothing to compare with.
    public init?(original: AppFiles) {
        guard original.bundle != nil, original.executable != nil else { return nil }
        self.original = original
    }

    /// Takes a new look at the app. Returns true only for the look that confirms the replacement.
    @discardableResult
    public mutating func observe(_ files: AppFiles) -> Bool {
        guard state != .replaced else { return false }
        guard files.bundle != nil, files.executable != nil else {
            state = .missing
            return false
        }
        state = files == original ? .unchanged : .replaced
        return state == .replaced
    }
}

/// What Ting says about it.
public enum AppReplacementText {
    public static let title = "Ting was updated and needs to restart"
    /// The error of an action that a replaced Ting cannot do.
    public static let error = "Ting was updated and needs to restart. Choose Restart Ting in Ting's menu, then try again."
}
