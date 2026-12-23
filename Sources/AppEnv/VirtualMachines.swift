import AppEnvCore
import SwiftUI
import UniformTypeIdentifiers

struct OpenVMsButton: View {
    @SwiftUI.Environment(\.openWindow) private var openWindow
    var body: some View {
        Button {
            NSApp.setActivationPolicy(.regular)
            openWindow(id: "vms")
            NSApp.activate()
        } label: { Label("Virtual Machines", systemImage: "desktopcomputer") }
    }
}

#if arch(arm64)
@MainActor final class VMLibrary: ObservableObject {
    static let shared = VMLibrary()
    enum Phase { case downloading(Progress), preparing, installing(Progress), starting, running, stopping }
    struct Session {
        let vm: MacVM
        var phase: Phase
        var task: Task<Void, Never>?
    }
    private let key = "macOSVMFolders"
    @Published private(set) var folders: [VMFolder] = []
    @Published private(set) var sessions: [URL: Session] = [:]
    @Published var error: String?

    private init() {
        folders = (UserDefaults.standard.stringArray(forKey: key) ?? []).map { VMFolder(URL(fileURLWithPath: $0, isDirectory: true)) }
    }

    func remember(_ folder: VMFolder) {
        guard !folders.contains(where: { $0.id == folder.id }) else { return }
        folders.append(folder)
        save()
    }

    func forget(_ folder: VMFolder) {
        guard sessions[folder.id] == nil else { return }
        folders.removeAll { $0.id == folder.id }
        save()
    }

    private func save() { UserDefaults.standard.set(folders.map { $0.id.path }, forKey: key) }

    func openExisting() {
        guard let url = chooseFolder("Choose an existing AppEnv VM folder.") else { return }
        let folder = VMFolder(url)
        guard folder.state == .installed || folder.state == .empty else {
            error = "Choose a complete AppEnv VM or an empty folder for a new installation."
            return
        }
        remember(folder)
    }

    func install(_ folder: VMFolder) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ipsw") ?? .data]
        panel.message = "Choose a compatible macOS restore image (.ipsw). Keep AppEnv open until installation finishes."
        panel.prompt = "Install macOS"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run(folder, restore: .local(url))
    }

    func run(_ folder: VMFolder, restore: MacVM.Restore? = nil) {
        let id = folder.id
        guard sessions[id] == nil else { return }
        let vm = MacVM(directory: id)
        sessions[id] = Session(vm: vm, phase: restore == nil ? .starting : .preparing)
        vm.onDownload = { [weak self] in self?.sessions[id]?.phase = $0.map(Phase.downloading) ?? .preparing }
        vm.onInstall = { [weak self] in self?.sessions[id]?.phase = .installing($0) }
        vm.onStopRequested = { [weak self] in self?.sessions[id]?.phase = .stopping }
        vm.onStop = { [weak self] failure in
            self?.sessions[id] = nil
            if let failure { self?.error = failure.localizedDescription }
        }
        sessions[id]?.task = Task {
            do {
                try await vm.run(restore: restore)
                if restore == nil { sessions[id]?.phase = .running }
                else { sessions[id] = nil }
            } catch {
                sessions[id] = nil
                guard !Task.isCancelled else { return }
                self.error = "\(folder.name): \(error.localizedDescription)"
            }
        }
    }

    func stop(_ vm: MacVM) {
        do { try vm.requestStop() } catch { self.error = error.localizedDescription }
    }
}

@MainActor private func chooseFolder(_ message: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.treatsFilePackagesAsDirectories = true
    panel.message = message
    return panel.runModal() == .OK ? panel.url : nil
}

struct VMManager: View {
    @ObservedObject private var library = VMLibrary.shared
    @State private var creating = false
    @State private var download: VMFolder?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("macOS Virtual Machines", systemImage: "desktopcomputer").font(.title2.bold())
                Spacer()
                Button("Open Existing…") { library.openExisting() }
                Button("New VM…") { creating = true }.buttonStyle(.borderedProminent)
            }.padding(20)
            Divider()
            if !MacVM.supported {
                ContentUnavailableView("Virtualization unavailable", systemImage: "exclamationmark.triangle",
                    description: Text("Use the signed AppEnv app on a Mac with virtualization support."))
            } else if library.folders.isEmpty {
                ContentUnavailableView("No virtual machines", systemImage: "desktopcomputer",
                    description: Text("Create a VM, then download macOS from Apple or choose a local IPSW. You can also open a VM created with AppEnv."))
            } else {
                List(library.folders) { folder in
                    HStack(spacing: 14) {
                        Image(systemName: "desktopcomputer").font(.title).foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(folder.name).font(.headline)
                            Text(folder.id.path).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(folder.id.path)
                        }
                        Spacer()
                        controls(folder)
                        Menu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.id]) }
                            Button("Remove from List") { library.forget(folder) }.disabled(library.sessions[folder.id] != nil)
                        } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                    }.padding(.vertical, 9)
                }.listStyle(.inset)
            }
            Divider()
            Text("Each installation uses a sparse 64 GiB disk. Stop requests a graceful shutdown inside macOS.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .frame(minWidth: 660, minHeight: 360)
        .sheet(isPresented: $creating) { NewVMView(library: library) }
        .sheet(item: $download) { folder in
            AppleInstallView(folder: folder) { release in library.run(folder, restore: .apple(release)) }
        }
        .alert("Virtual Machine", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button("OK") { library.error = nil }
        } message: { Text(library.error ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            library.objectWillChange.send()
        }
    }

    @ViewBuilder private func controls(_ folder: VMFolder) -> some View {
        if let session = library.sessions[folder.id] {
            switch session.phase {
            case .downloading(let progress):
                VStack(alignment: .leading) {
                    Text("Downloading macOS…").font(.caption)
                    ProgressView(progress).labelsHidden()
                }.frame(width: 150)
                Button("Cancel") { session.task?.cancel() }.buttonStyle(.bordered)
            case .preparing: ProgressView().controlSize(.small); Text("Checking IPSW…")
            case .installing(let progress): ProgressView(progress).frame(width: 140); Text("Installing…")
            case .starting: ProgressView().controlSize(.small); Text("Starting…")
            case .running, .stopping:
                Button("Show") { session.vm.show() }
                if case .running = session.phase {
                    Text("Running").foregroundStyle(.green)
                    Button("Stop") { library.stop(session.vm) }
                } else { Text("Stopping…") }
            }
        } else {
            switch folder.state {
            case .empty:
                Menu("Install macOS…") {
                    Button("Download Latest from Apple…") { download = folder }
                    Button("Choose Local IPSW…") { library.install(folder) }
                }.fixedSize()
            case .installed:
                Text("Stopped").foregroundStyle(.secondary)
                Button("Start") { library.run(folder) }.buttonStyle(.borderedProminent)
            case .missing: Text("Folder unavailable").foregroundStyle(.secondary)
            case .incomplete: Text("Incomplete VM").foregroundStyle(.orange).help("Check the files in Finder. Installation requires an empty folder.")
            }
        }
    }
}

private struct AppleInstallView: View {
    let folder: VMFolder
    let install: (AppleRestore) -> Void
    @SwiftUI.Environment(\.dismiss) private var dismiss
    @State private var release: AppleRestore?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Install macOS on \(folder.name)").font(.title2.bold())
            if let release {
                let size = release.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "several GB"
                Text("macOS \(release.version) · Build \(release.build) · \(size)").font(.headline)
                Text("Keep AppEnv open while it downloads macOS from Apple and installs it on this VM. AppEnv removes the temporary IPSW afterward.")
                    .fixedSize(horizontal: false, vertical: true)
            } else if let error {
                Text(error).foregroundStyle(.red)
                Text("Check your connection or choose a local IPSW.")
            } else {
                HStack { ProgressView().controlSize(.small); Text("Checking compatible versions with Apple…") }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if let release {
                    Button("Download & Install") {
                        dismiss()
                        install(release)
                    }.buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(24).frame(width: 440).frame(minHeight: 230)
        .task {
            do { release = try await AppleRestore.latest() }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct NewVMView: View {
    let library: VMLibrary
    @SwiftUI.Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var parent = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Virtual Machines")
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New macOS VM").font(.title2.bold())
            TextField("VM name", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Text(parent.path).lineLimit(1).truncationMode(.middle).help(parent.path)
                Spacer()
                Button("Choose Folder…") {
                    if let url = chooseFolder("Choose where to store the new VM.") { parent = url }
                }
            }
            Text("AppEnv creates a .vm folder here. Choose Install macOS after creation to select a restore image.").foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    do {
                        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                        library.remember(try VMFolder.create(name: name, in: parent))
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 440)
    }
}
#else
struct VMManager: View {
    var body: some View { ContentUnavailableView("macOS guests require Apple silicon", systemImage: "desktopcomputer") }
}
#endif
