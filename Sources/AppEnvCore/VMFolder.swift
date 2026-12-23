import Foundation

// A VM is independent of the profile registry. Only empty folders are install targets.
package struct VMFolder: Identifiable {
    package enum State: Equatable { case empty, installed, incomplete, missing }
    package let id: URL
    package var name: String { id.pathExtension == "vm" ? id.deletingPathExtension().lastPathComponent : id.lastPathComponent }
    package static let files = ["Disk.img", "HardwareModel", "MachineIdentifier", "AuxiliaryStorage", "Installed"]

    package init(_ url: URL) {
        id = url.standardizedFileURL.resolvingSymlinksInPath()
    }

    package static func create(name: String, in parent: URL) throws -> VMFolder {
        var title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.hasSuffix(".vm") { title.removeLast(3) }
        guard !title.isEmpty, !title.hasPrefix("."), !title.contains("/"), !title.contains(":"),
              !title.contains("\0") else { throw AppEnvError("Enter a valid VM name.") }
        let url = parent.appendingPathComponent(title + ".vm", isDirectory: true)
        guard mkdir(url.path, 0o700) == 0 else {
            throw AppEnvError("Cannot create \(url.lastPathComponent). Choose an unused name and a writable folder.")
        }
        return VMFolder(url)
    }

    package var state: State {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: id.path) else { return .missing }
        if Set(names).subtracting([".DS_Store", ".lock"]).isEmpty { return .empty }
        for file in Self.files {
            let url = id.appendingPathComponent(file)
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return .incomplete }
        }
        return .installed
    }

    // Publish the Installed marker last. Never replace existing files.
    package func install(from staging: URL) throws {
        for file in Self.files {
            try FileManager.default.moveItem(at: staging.appendingPathComponent(file), to: id.appendingPathComponent(file))
        }
    }
}
