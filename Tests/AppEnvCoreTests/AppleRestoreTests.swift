#if arch(arm64)
import XCTest
@testable import AppEnvCore

final class AppleRestoreTests: XCTestCase {
    func testDownloadRequiresCompleteHTTPSResponse() throws {
        let url = URL(string: "https://updates.cdn-apple.com/test.ipsw")!
        let release = AppleRestore(url: url, version: "test", build: "test", bytes: 4)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func response(_ code: Int, _ size: Int) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: ["Content-Length": String(size)])!
        }
        try Data("test".utf8).write(to: file)
        try release.validate(response: response(200, 4), file: file)
        XCTAssertThrowsError(try release.validate(response: response(206, 4), file: file))
        XCTAssertThrowsError(try release.validate(response: response(404, 4), file: file))
        XCTAssertThrowsError(try release.validate(response: response(200, 5), file: file))
        let insecure = HTTPURLResponse(url: URL(string: "http://example.test/")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        XCTAssertThrowsError(try release.validate(response: insecure, file: file))
        try Data("cut".utf8).write(to: file)
        XCTAssertThrowsError(try release.validate(response: response(200, 3), file: file))
    }

    @MainActor func testAppleInstallRefusesNonemptyVMBeforeDownloading() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = root.appendingPathComponent("Disk.img")
        try Data("existing".utf8).write(to: disk)
        let vm = MacVM(directory: root)
        vm.onDownload = { _ in XCTFail("Unexpected download") }
        let release = AppleRestore(url: URL(string: "https://example.invalid/test.ipsw")!, version: "test", build: "test", bytes: nil)
        do {
            try await vm.run(restore: .apple(release))
            XCTFail("Expected rejection")
        } catch is AppEnvError {}
        XCTAssertEqual(try Data(contentsOf: disk), Data("existing".utf8))
    }
}
#endif
