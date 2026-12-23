import Foundation
import FSKit

@main struct AppEnvModule: UnaryFileSystemExtension {
    let fileSystem = ProfileFileSystem()
}

final class ProfileFileSystem: FSUnaryFileSystem, FSUnaryFileSystemOperations {
    private var scopedURL: URL?
    private func identify(_ url: URL) throws -> UUID {
        guard url.pathExtension == "appenvfs",
              let id = UUID(uuidString: try String(contentsOf: url.appendingPathComponent("VolumeID"), encoding: .utf8))
        else { throw POSIXError(.EINVAL) }
        return id
    }
    func probeResource(resource: FSResource) async throws -> FSProbeResult {
        guard let path = resource as? FSPathURLResource else { return .notRecognized }
        let url = path.url
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let id = try? identify(url) else { return .notRecognized }
        return .usable(name: "AppEnv", containerID: FSContainerIdentifier(uuid: id))
    }
    func loadResource(resource: FSResource, options: FSTaskOptions) async throws -> FSVolume {
        guard let path = resource as? FSPathURLResource, path.isWritable else { throw POSIXError(.EROFS) }
        let url = path.url
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            let volume = try ProfileVolume(directory: url.appendingPathComponent("Home"), id: identify(url))
            if scoped { scopedURL = url }
            containerStatus = .ready
            return volume
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }
    func unloadResource(resource: FSResource, options: FSTaskOptions) async throws {
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
    }
}
