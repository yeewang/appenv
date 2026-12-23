import XCTest
@testable import AppEnvCore

final class VMFolderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testCreateReservesNewFolderWithoutDisk() throws {
        for name in ["", "  ", ".", "../work", ".vm", "a/b", "a:b"] {
            XCTAssertThrowsError(try VMFolder.create(name: name, in: root))
        }
        let folder = try VMFolder.create(name: " Work.vm ", in: root)
        XCTAssertEqual(folder.name, "Work")
        XCTAssertEqual(folder.id.lastPathComponent, "Work.vm")
        XCTAssertEqual(folder.state, .empty)
        XCTAssertThrowsError(try VMFolder.create(name: "Work", in: root))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.id.appendingPathComponent("Disk.img").path))
        try Data().write(to: folder.id.appendingPathComponent(".lock"))
        XCTAssertEqual(folder.state, .empty)
        try Data().write(to: folder.id.appendingPathComponent("unrelated"))
        XCTAssertEqual(folder.state, .incomplete)
    }

    func testInstalledRequiresCompleteVMAndPreservesFiles() throws {
        let folder = try VMFolder.create(name: "Guest", in: root)
        let staging = root.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        for file in VMFolder.files {
            try Data(file.utf8).write(to: staging.appendingPathComponent(file))
        }
        try folder.install(from: staging)
        XCTAssertEqual(VMFolder(folder.id).state, .installed)
        let disk = folder.id.appendingPathComponent("Disk.img")
        try Data().write(to: staging.appendingPathComponent("Disk.img"))
        XCTAssertThrowsError(try folder.install(from: staging))
        XCTAssertEqual(try Data(contentsOf: disk), Data("Disk.img".utf8))
        try FileManager.default.removeItem(at: disk)
        XCTAssertEqual(folder.state, .incomplete)
        try FileManager.default.removeItem(at: folder.id)
        XCTAssertEqual(folder.state, .missing)
    }
}
