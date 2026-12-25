import BobukCore
import Darwin
import Foundation
import TingCore

/// Ting and Widga share this file. Lock only the read-modify-write, never a user prompt.
public enum MicroAppApprovalFile {
    @discardableResult
    public static func merge(at url: URL, grants: [String: String]) throws -> MicroAppApprovals {
        try update(at: url) { current in
            for (id, hash) in grants { current.approve(id: id, hash: hash) }
        }
    }

    @discardableResult
    public static func revoke(at url: URL, id: String) throws -> MicroAppApprovals {
        try update(at: url) { current in
            current.approvals.removeValue(forKey: id)
        }
    }

    private static func update(at url: URL, _ edit: (inout MicroAppApprovals) -> Void) throws -> MicroAppApprovals {
        try SafeFile.check(url)
        try SafeFile.prepareDirectory(url.deletingLastPathComponent())
        let lock = try microAppLock(at: url.appendingPathExtension("lock"))
        return try withExtendedLifetime(lock) {
            var current: MicroAppApprovals
            do { current = MicroAppApprovals.decode(try Data(contentsOf: url)) }
            catch CocoaError.fileReadNoSuchFile { current = MicroAppApprovals() }
            edit(&current)
            try SafeFile.write(current.encoded(), to: url)
            return current
        }
    }
}

/// A held lock; it ends with the object. The release unlocks before it closes: a program that another
/// thread is starting has a copy of the descriptor until its exec, and a close alone would leave the
/// lock with that copy for some milliseconds.
final class MicroAppLock {
    let fileDescriptor: Int32

    fileprivate init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
    }

    deinit {
        flock(fileDescriptor, LOCK_UN)
        close(fileDescriptor)
    }
}

/// Callers prepare the parent directory. Acquire the lock as part of open so
/// a failed attempt never owns (or closes) a descriptor. The kit's `FileLock`
/// (0.26.1) closes it twice then, and `SwiftProgram` tries a busy lock again and again.
func microAppLock(at url: URL) throws -> MicroAppLock {
    try SafeFile.check(url)
    let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK, 0o600)
    guard fd >= 0 else {
        if errno == EWOULDBLOCK { throw SafeFileError.locked("Another operation is in progress. Try again.") }
        throw SafeFileError.cannotLock(url.path)
    }
    return MicroAppLock(fileDescriptor: fd)
}
