import XCTest
@testable import TingCore

/// Timings of launcha's file-search filters on 20,000 paths shaped like a developer's home folder:
/// 40 repositories, half of each in node_modules, __pycache__, build output and the like.
/// `swift test --filter FileIgnoreBenchmarks` prints the average of each; `-c release` gives the
/// numbers of a shipped build. Release, Apple silicon, 2026-12: 19 patterns ~2 µs a path; .gitignore
/// ~1 µs (in memory). On real Spotlight results a first search also reads the .gitignore files on
/// disk: ~15 µs a path, ~8 µs after it. launcha checks at most 2000 paths a search.
final class FileIgnoreBenchmarks: XCTestCase {
    /// Raycast's default ignore list plus `__pycache__`.
    static let patterns = [
        "*.tmp", "*.temp", "node_modules", "**/tmp/**", "**/temp/**", "**/[Cc]ache/**", "**/[Cc]aches/**",
        "**/Library/Application Support/**", "**/Mobile Documents/**/PreferenceSync/**",
        "**/Mobile Documents/**/Application Support/**", "**/.claude/worktrees/**", "**/.codex/worktrees/**",
        "**/.cursor/worktrees/**", "**/.gemini/worktrees/**", "**/.windsurf/worktrees/**",
        "**/.local/share/opencode/worktree/**", "**/conductor/workspaces/**", "**/.raycast*/worktrees/**",
        "__pycache__",
    ]
    static let repositories = (0..<40).map { "/Users/me/Projects/app\($0)" }

    /// 500 paths a repository; 250 of them ignored by the patterns and 250 by .gitignore.
    static let paths: [String] = repositories.flatMap { root -> [String] in
        var paths: [String] = []
        for index in 0..<100 {
            paths.append("\(root)/node_modules/pkg\(index % 30)/lib/file\(index).js")
            paths.append("\(root)/src/feature\(index % 10)/File\(index).swift")
        }
        for index in 0..<50 {
            paths.append("\(root)/py/__pycache__/m\(index).pyc")
            paths.append("\(root)/tmp/scratch\(index).txt")
            paths.append("\(root)/Cache/blob\(index)")
            paths.append("\(root)/build/out\(index).o")
            paths.append("\(root)/logs/run\(index).log")
            paths.append("\(root)/docs/guide\(index).md")
        }
        return paths
    }

    static func fileSystem() -> GitIgnoreMatcher.FileSystem {
        var files: [String: String] = [:]
        for root in repositories {
            files[root + "/.git"] = ""
            files[root + "/.gitignore"] = "build/\n*.log\nnode_modules\n__pycache__/\n"
        }
        let tree = files
        return GitIgnoreMatcher.FileSystem(
            exists: { tree[$0] != nil },
            isFolder: { !($0.split(separator: "/").last ?? "").contains(".") },
            read: { tree[$0] })
    }

    func testPatterns() {
        let list = LaunchaIgnorePatterns(Self.patterns, home: "/Users/me")
        measure {
            XCTAssertEqual(Self.paths.filter { list.ignores($0) }.count, 10_000)
        }
    }

    func testGitIgnoreFirstSearch() {
        let fileSystem = Self.fileSystem()
        measure {
            let git = GitIgnoreMatcher(globalExcludesFile: nil, fileSystem: fileSystem)
            XCTAssertEqual(Self.paths.filter(git.ignores).count, 10_000)
        }
    }

    func testGitIgnoreLaterSearch() {
        let git = GitIgnoreMatcher(globalExcludesFile: nil, fileSystem: Self.fileSystem())
        _ = Self.paths.filter(git.ignores)
        measure {
            XCTAssertEqual(Self.paths.filter(git.ignores).count, 10_000)
        }
    }
}
