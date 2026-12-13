import Foundation
enum PublicTestPaths {
    static let root: URL = {
        let location = ProcessInfo.processInfo.environment["CONTEXT_HELPER_TEST_ROOT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/CodexContextHelperTests")
        return location.standardizedFileURL.resolvingSymlinksInPath()
    }()
}
