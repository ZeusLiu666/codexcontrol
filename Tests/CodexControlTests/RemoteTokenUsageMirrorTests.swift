import Foundation
import XCTest
@testable import CodexControl

final class RemoteTokenUsageMirrorTests: XCTestCase {
    func testLargeScriptSurvivesSSHExitingBeforeReadingInput() {
        // Force SSH to fail locally, without DNS, network access, or credentials.
        // The old live-pipe writer killed the test process with SIGPIPE here.
        XCTAssertThrowsError(try RemoteTokenUsageMirror.runCollector(
            script: String(repeating: " ", count: 1024 * 1024),
            arguments: [
                "-F", "/dev/null", "-T", "-o", "BatchMode=yes",
                "-o", "ProxyCommand=/usr/bin/false",
                "collector-failure.invalid", "python3", "-",
            ]))
    }

    func testLargeScriptSurvivesSuccessfulEarlyExit() throws {
        // Version output exits successfully without consuming stdin.
        let output = try RemoteTokenUsageMirror.runCollector(
            script: String(repeating: " ", count: 1024 * 1024), arguments: ["-V"])
        XCTAssertTrue(output.isEmpty)
    }
}
