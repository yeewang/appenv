import Foundation
#if canImport(FSKit) && compiler(>=6.4)
import FSKit
#endif

// The provisioned host owns the FSKit Mounter entitlement.
@main enum AppEnvEntry {
    @MainActor static func main() {
        guard CommandLine.arguments.dropFirst().first == "--mount" else {
            AppEnvApp.main()
            return
        }
        guard CommandLine.arguments.count == 3 else {
            fputs("Usage: AppEnvDesktop --mount /path/Work.appenvfs\n", stderr)
            exit(1)
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        Task {
            do {
                let mountPoint = try await mountSnapshot(url)
                print(mountPoint.path)
                exit(0)
            } catch {
                fputs("Mount failed: \(error as NSError)\n", stderr)
                exit(1)
            }
        }
        dispatchMain()
    }

    static func mountSnapshot(_ url: URL) async throws -> URL {
        #if canImport(FSKit) && compiler(>=6.4)
        if #available(macOS 27, *) {
            guard url.pathExtension == "appenvfs",
                  let id = try? String(contentsOf: url.appendingPathComponent("VolumeID"), encoding: .utf8),
                  UUID(uuidString: id) != nil else { throw POSIXError(.EINVAL) }
            // FSKit forwards the security scope to the sandboxed module.
            let bookmark = try url.bookmarkData(options: .withSecurityScope)
            var stale = false
            let scopedURL = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                                    relativeTo: nil, bookmarkDataIsStale: &stale)
            guard scopedURL.startAccessingSecurityScopedResource() else { throw POSIXError(.EACCES) }
            defer { scopedURL.stopAccessingSecurityScopedResource() }
            let resource = FSPathURLResource(url: scopedURL, writable: true)
            return try await FSClient.shared.mountSingleVolume(resource: resource, bundleID: "im.bots.appenv.fs", options: [])
        }
        #endif
        throw POSIXError(.ENOTSUP)
    }
}
