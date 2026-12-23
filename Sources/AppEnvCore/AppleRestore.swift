#if arch(arm64)
import Foundation
import Virtualization

package struct AppleRestore {
    let url: URL
    package let version: String
    package let build: String
    package let bytes: Int64?

    package static func latest() async throws -> AppleRestore {
        let image = try await VZMacOSRestoreImage.latestSupported
        guard image.isSupported, image.url.scheme == "https" else {
            throw AppEnvError("Apple did not return a compatible macOS restore image.")
        }
        let v = image.operatingSystemVersion
        var request = URLRequest(url: image.url, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        // Some CDN endpoints omit the size. The download can still proceed.
        let response = try? await URLSession.shared.data(for: request).1 as? HTTPURLResponse
        let size = response?.statusCode == 200 ? response?.expectedContentLength ?? -1 : -1
        return AppleRestore(url: image.url, version: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
                            build: image.buildVersion, bytes: size > 0 ? size : nil)
    }

    func validate(response: URLResponse, file: URL) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https" else {
            throw AppEnvError("Apple did not return the full restore image. Try again or choose a local IPSW.")
        }
        let length = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard length > 0, bytes == nil || bytes == Int64(length),
              http.expectedContentLength < 0 || http.expectedContentLength == Int64(length) else {
            throw AppEnvError("The IPSW download is incomplete. Please retry.")
        }
    }

    func download(to destination: URL, progress: Progress) async throws {
        if let bytes, let available = try FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           available < bytes {
            throw AppEnvError("Insufficient temporary storage for the macOS download.")
        }
        let (file, response) = try await URLSession.shared.download(from: url, delegate: DownloadProgress(progress))
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        try validate(response: response, file: file)
        try FileManager.default.moveItem(at: file, to: destination)
    }
}

private final class DownloadProgress: NSObject, URLSessionTaskDelegate {
    let progress: Progress
    init(_ progress: Progress) { self.progress = progress }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        progress.addChild(task.progress, withPendingUnitCount: 1)
    }
}
#endif
