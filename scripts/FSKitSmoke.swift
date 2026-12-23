// Run directly with Volume.swift, without loading a system extension.
import Foundation
import FSKit

@main struct FSKitSmoke {
    static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let source = base.appendingPathComponent("source")
        try Data("abc".utf8).write(to: source)
        try fm.createSymbolicLink(at: base.appendingPathComponent("link"), withDestinationURL: source)
        let volume = try ProfileVolume(directory: base, id: UUID())
        let root = volume.root
        for invalid in ["..", "link", "../source"] {
            do {
                _ = try await volume.lookupItem(named: FSFileName(string: invalid), inDirectory: root)
                fatalError("Unsafe path accepted")
            } catch let error as POSIXError where [.EINVAL, .ENOTSUP].contains(error.code) {}
        }
        let name = FSFileName(string: "source")
        let (file, _) = try await volume.lookupItem(named: name, inDirectory: root)
        let (again, _) = try await volume.lookupItem(named: name, inDirectory: root)
        precondition(again === file, "Repeated lookups must preserve FSItem identity")
        let count = try await volume.write(contents: Data("de".utf8), to: file, at: 1)
        let bytes = try Data(contentsOf: source)
        precondition(count == 2 && bytes == Data("ade".utf8))
        let renamed = try await volume.renameItem(file, inDirectory: root, named: name, to: FSFileName(string: "dest"), inDirectory: root, overItem: nil)
        let (afterRename, _) = try await volume.lookupItem(named: renamed, inDirectory: root)
        precondition(afterRename === file, "Rename must preserve FSItem identity")
        try await volume.removeItem(file, named: renamed, fromDirectory: root)
        precondition(!fm.fileExists(atPath: base.appendingPathComponent("dest").path))
        print("FSKit volume operations passed")
    }
}
