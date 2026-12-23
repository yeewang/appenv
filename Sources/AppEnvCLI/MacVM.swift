import AppEnvCore
import AppKit

#if arch(arm64)
@MainActor final class VMCommand: NSObject, NSApplicationDelegate {
    private let vm: MacVM
    private let directory: URL

    init(directory: URL) {
        self.directory = directory
        vm = MacVM(directory: directory)
    }

    func run(restore: URL?) async throws {
        vm.onInstall = { _ in print("Installing macOS. Leave this process running until installation completes.") }
        vm.onStop = { error in
            if let error { fputs("VM stopped: \(error.localizedDescription)\n", stderr); exit(1) }
            exit(0)
        }
        if restore == nil { NSApplication.shared.delegate = self }
        try await vm.run(restore: restore.map(MacVM.Restore.local), createDirectory: restore != nil)
        if restore != nil { print("Installed macOS at \(directory.path)") }
        else { eventLoop() }
    }

    private func eventLoop() { NSApplication.shared.run() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        do { try vm.requestStop() } catch { NSAlert(error: error).runModal() }
        return .terminateCancel
    }
}
#endif
