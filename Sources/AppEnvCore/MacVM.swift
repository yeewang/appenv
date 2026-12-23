import AppKit
import Virtualization

#if arch(arm64)
@MainActor package final class MacVM: NSObject, VZVirtualMachineDelegate, NSWindowDelegate {
    private var machine: VZVirtualMachine!
    private var window: NSWindow?
    private var installer: VZMacOSInstaller?
    private var lockFD: Int32 = -1
    package static var supported: Bool { VZVirtualMachine.isSupported }
    package var onStop: (Error?) -> Void = { _ in }
    package var onStopRequested: () -> Void = {}
    package enum Restore {
        case local(URL)
        case apple(AppleRestore)
    }
    package var onDownload: (Progress?) -> Void = { _ in }
    package var onInstall: (Progress) -> Void = { _ in }
    private let directory: URL
    private func file(_ name: String) -> URL { directory.appendingPathComponent(name) }

    package init(directory: URL) { self.directory = directory }
    deinit { if lockFD >= 0 { close(lockFD) } }

    package func run(restore: Restore?, createDirectory: Bool = false) async throws {
        guard VZVirtualMachine.isSupported else { throw AppEnvError("Virtualization unavailable. Use a signed build of AppEnv on Apple silicon.") }
        let platform = VZMacPlatformConfiguration()
        let config = VZVirtualMachineConfiguration()
        config.cpuCount = min(4, VZVirtualMachineConfiguration.maximumAllowedCPUCount)
        config.memorySize = min(8 * 1024 * 1024 * 1024, VZVirtualMachineConfiguration.maximumAllowedMemorySize)
        let folder = VMFolder(directory)
        if createDirectory, mkdir(directory.path, 0o700) != 0 {
            throw AppEnvError("Installation requires a new directory in an existing folder.")
        }
        guard folder.state == (restore == nil ? .installed : .empty) else {
            throw AppEnvError(restore == nil ? "Missing or incomplete macOS VM." : "Choose an empty VM folder for installation.")
        }
        lockFD = open(file(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { throw AppEnvError("VM disk unavailable or already in use.") }
        let staging = directory.appendingPathComponent(".install-" + UUID().uuidString)
        if restore != nil {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        }
        defer { if restore != nil { try? FileManager.default.removeItem(at: staging) } }
        let storage = restore == nil ? directory : staging
        func resource(_ name: String) -> URL { storage.appendingPathComponent(name) }
        let disk = resource("Disk.img")
        let aux = resource("AuxiliaryStorage")
        let restoreURL: URL?
        switch restore {
        case .none: restoreURL = nil
        case .local(let url): restoreURL = url
        case .apple(let release):
            let progress = Progress(totalUnitCount: 1)
            onDownload(progress)
            let url = resource("Restore.ipsw")
            try await release.download(to: url, progress: progress)
            try Task.checkCancellation()
            onDownload(nil)
            restoreURL = url
        }
        if let restoreURL {
            let image = try await VZMacOSRestoreImage.image(from: restoreURL)
            if case .apple(let release) = restore, image.buildVersion != release.build {
                throw AppEnvError("The downloaded macOS build differs from the selected version. Check for the latest image again.")
            }
            guard let req = image.mostFeaturefulSupportedConfiguration else { throw AppEnvError("Unsupported restore image.") }
            config.cpuCount = max(config.cpuCount, req.minimumSupportedCPUCount)
            config.memorySize = max(config.memorySize, req.minimumSupportedMemorySize)
            platform.hardwareModel = req.hardwareModel
            platform.machineIdentifier = VZMacMachineIdentifier()
            try platform.hardwareModel.dataRepresentation.write(to: resource("HardwareModel"))
            try platform.machineIdentifier.dataRepresentation.write(to: resource("MachineIdentifier"))
            platform.auxiliaryStorage = try VZMacAuxiliaryStorage(creatingStorageAt: aux, hardwareModel: platform.hardwareModel, options: [])
            let fd = open(disk.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
            guard fd >= 0 else { throw AppEnvError("Could not create disk.") }
            defer { close(fd) }
            guard ftruncate(fd, 64 * 1024 * 1024 * 1024) == 0 else { throw AppEnvError("Could not size the sparse disk.") }
        } else {
            guard FileManager.default.fileExists(atPath: file("Installed").path),
                  let model = VZMacHardwareModel(dataRepresentation: try Data(contentsOf: file("HardwareModel"))), model.isSupported,
                  let id = VZMacMachineIdentifier(dataRepresentation: try Data(contentsOf: file("MachineIdentifier"))),
                  FileManager.default.fileExists(atPath: aux.path) else { throw AppEnvError("Missing or incompatible macOS VM.") }
            platform.hardwareModel = model
            platform.machineIdentifier = id
            platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: aux)
        }
        config.platform = platform
        config.bootLoader = VZMacOSBootLoader()
        let graphics = VZMacGraphicsDeviceConfiguration()
        graphics.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: 1920, heightInPixels: 1200, pixelsPerInch: 144)]
        config.graphicsDevices = [graphics]
        config.keyboards = [VZMacKeyboardConfiguration()]
        config.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]
        config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(url: disk, readOnly: false))]
        let network = VZVirtioNetworkDeviceConfiguration()
        network.attachment = VZNATNetworkDeviceAttachment()
        config.networkDevices = [network]
        try config.validate()
        machine = VZVirtualMachine(configuration: config)
        machine.delegate = self
        if let restoreURL {
            let installer = VZMacOSInstaller(virtualMachine: machine, restoringFromImageAt: restoreURL)
            self.installer = installer
            onInstall(installer.progress)
            try await installer.install()
            try Data().write(to: resource("Installed"), options: .atomic)
            try folder.install(from: staging)
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let view = VZVirtualMachineView()
        view.virtualMachine = machine
        view.automaticallyReconfiguresDisplay = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        self.window = window
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = directory.lastPathComponent
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate()
        do { try await machine.start() }
        catch { window.close(); throw error }
    }

    package func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    package func requestStop() throws {
        guard machine.canRequestStop else { throw AppEnvError("Shutdown is unavailable. Try again after startup.") }
        try machine.requestStop()
        onStopRequested()
    }

    package func windowShouldClose(_ sender: NSWindow) -> Bool {
        do { try requestStop() } catch { NSAlert(error: error).runModal() }
        return false
    }

    private func finished(_ error: Error?) {
        guard installer == nil, let window else { return }
        self.window = nil
        window.close()
        onStop(error)
    }

    nonisolated package func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        Task { @MainActor in self.finished(nil) }
    }
    nonisolated package func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        Task { @MainActor in self.finished(error) }
    }
}
#endif
