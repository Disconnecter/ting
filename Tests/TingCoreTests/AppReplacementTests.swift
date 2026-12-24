import Testing
import TingCore

/// The rules that tell a replaced Ting.app from an unchanged or a missing one (#137).
@Suite struct AppReplacementTests {
    private let original = AppFiles(bundle: FileIdentity(device: 1, inode: 10),
                                    executable: FileIdentity(device: 1, inode: 11, size: 500, modified: 7))

    private func detector() throws -> AppReplacementDetector { try #require(AppReplacementDetector(original: original)) }

    @Test func theSameFilesAreNoReplacement() throws {
        var detector = try detector()
        for _ in 0..<3 {
            let confirmed1 = detector.observe(original)
            #expect(!confirmed1)
            #expect(detector.state == .unchanged)
        }
    }

    /// The version is not part of the identity, so a reinstall of the same version counts too.
    @Test func anyNewFileIsAReplacement() throws {
        let executable = try #require(original.executable), bundle = try #require(original.bundle)
        let replacements = [
            // A new bundle with the same size and date of its executable: the same version again.
            AppFiles(bundle: FileIdentity(device: 1, inode: 20),
                     executable: FileIdentity(device: 1, inode: 21, size: executable.size, modified: executable.modified)),
            // Homebrew can keep the folder and replace what is in it.
            AppFiles(bundle: bundle, executable: FileIdentity(device: 1, inode: 21, size: 500, modified: 7)),
            AppFiles(bundle: FileIdentity(device: 1, inode: 20), executable: executable),
            // Rewritten in place.
            AppFiles(bundle: bundle, executable: FileIdentity(device: 1, inode: 11, size: 501, modified: 7)),
            AppFiles(bundle: bundle, executable: FileIdentity(device: 1, inode: 11, size: 500, modified: 8)),
            // The same number on another disk.
            AppFiles(bundle: FileIdentity(device: 2, inode: 10), executable: FileIdentity(device: 2, inode: 11, size: 500, modified: 7)),
        ]
        for files in replacements {
            var detector = try detector()
            let confirmed2 = detector.observe(files)
            #expect(confirmed2, "\(files)")
            #expect(detector.state == .replaced)
        }
    }

    @Test func aMissingAppIsNoReplacementYet() throws {
        var detector = try detector()
        // The old bundle away, then the new one without its executable: an install at work.
        for files in [AppFiles(bundle: nil, executable: nil), AppFiles(bundle: FileIdentity(device: 1, inode: 20), executable: nil)] {
            let confirmed3 = detector.observe(files)
            #expect(!confirmed3)
            #expect(detector.state == .missing)
        }
        // The same copy is back.
        let confirmed4 = detector.observe(original)
        #expect(!confirmed4)
        #expect(detector.state == .unchanged)
        // Away again, and another copy comes.
        detector.observe(AppFiles(bundle: nil, executable: nil))
        let confirmed5 = detector.observe(AppFiles(bundle: FileIdentity(device: 1, inode: 20), executable: FileIdentity(device: 1, inode: 21)))
        #expect(confirmed5)
    }

    @Test func aReplacementIsConfirmedOnceAndStays() throws {
        var detector = try detector()
        let next = AppFiles(bundle: FileIdentity(device: 1, inode: 20), executable: FileIdentity(device: 1, inode: 21))
        let confirmed6 = detector.observe(next)
        #expect(confirmed6)
        for files in [next, original, AppFiles(bundle: nil, executable: nil)] {
            let confirmed7 = detector.observe(files)
            #expect(!confirmed7, "reported once")
            #expect(detector.state == .replaced)
        }
    }

    @Test func aFreshLaunchStartsClean() throws {
        let next = AppFiles(bundle: FileIdentity(device: 1, inode: 20), executable: FileIdentity(device: 1, inode: 21))
        var old = try detector()
        old.observe(next)
        var fresh = try #require(AppReplacementDetector(original: next))
        #expect(fresh.state == .unchanged)
        let confirmed8 = fresh.observe(next)
        #expect(!confirmed8)
    }

    @Test func anIncompleteAppHasNothingToCompareWith() {
        #expect(AppReplacementDetector(original: AppFiles(bundle: nil, executable: original.executable)) == nil)
        #expect(AppReplacementDetector(original: AppFiles(bundle: original.bundle, executable: nil)) == nil)
    }
}
