import Foundation
import FSKit
import Darwin
import os

// Keep descriptors open across renames. Only single components are resolved,
// relative to a directory descriptor, never through a symlink.
private func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
private func component(_ name: FSFileName) throws -> String {
    guard let s = name.string, !s.isEmpty, s != ".", s != "..", !s.contains("/"), !s.contains("\0") else { throw POSIXError(.EINVAL) }
    return s
}

final class Node: FSItem {
    let fd: Int32
    private let parentID: OSAllocatedUnfairLock<FSItem.Identifier>
    var parent: FSItem.Identifier {
        get { parentID.withLock { $0 } }
        set { parentID.withLock { $0 = newValue } }
    }
    init(_ fd: Int32, parent: FSItem.Identifier) throws {
        guard fd >= 0 else { throw failure() }
        self.fd = fd
        parentID = OSAllocatedUnfairLock(initialState: parent)
        super.init()
    }
    deinit { close(fd) }
    func attributes() throws -> FSItem.Attributes {
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw failure() }
        let a = FSItem.Attributes()
        a.type = (st.st_mode & S_IFMT) == S_IFDIR ? .directory : .file
        let parent = self.parent
        a.fileID = parent == .parentOfRoot ? .rootDirectory : FSItem.Identifier(st.st_ino)
        a.parentID = parent
        a.mode = UInt32(st.st_mode & 0o777)
        a.uid = st.st_uid
        a.gid = st.st_gid
        a.flags = st.st_flags
        a.linkCount = UInt32(st.st_nlink)
        a.size = UInt64(st.st_size)
        a.allocSize = UInt64(st.st_blocks) * 512
        a.modifyTime = st.st_mtimespec
        a.accessTime = st.st_atimespec
        a.changeTime = st.st_ctimespec
        a.birthTime = st.st_birthtimespec
        return a
    }
    func child(_ name: String) throws -> Node {
        var st = stat()
        guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { throw failure() }
        let kind = st.st_mode & S_IFMT
        guard kind == S_IFDIR || (kind == S_IFREG && st.st_nlink == 1) else { throw POSIXError(.ENOTSUP) }
        let flags = kind == S_IFDIR ? O_RDONLY | O_DIRECTORY : O_RDWR
        let id = try attributes().fileID
        return try Node(openat(fd, name, flags | O_NOFOLLOW | O_NONBLOCK), parent: id)
    }
}

final class ProfileVolume: FSVolume, FSVolume.Operations, FSVolume.ReadWriteOperations {
    let root: Node
    init(directory: URL, id: UUID) throws {
        root = try Node(open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW), parent: .parentOfRoot)
        super.init(volumeID: FSVolume.Identifier(uuid: id), volumeName: FSFileName(string: "AppEnv"))
    }
    private func node(_ item: FSItem) throws -> Node {
        guard let n = item as? Node else { throw POSIXError(.EINVAL) }
        return n
    }
    let maximumLinkCount = 1
    let maximumNameLength = 255
    let restrictsOwnershipChanges = true
    let truncatesLongNames = false
    var supportedVolumeCapabilities: FSVolume.SupportedCapabilities {
        let c = FSVolume.SupportedCapabilities()
        c.caseFormat = .insensitiveCasePreserving
        c.supports64BitObjectIDs = true
        return c
    }
    var volumeStatistics: FSStatFSResult {
        let result = FSStatFSResult(fileSystemTypeName: "appenvfs")
        var info = statfs()
        if fstatfs(root.fd, &info) == 0 {
            result.blockSize = Int(info.f_bsize)
            result.ioSize = Int(info.f_iosize)
            result.totalBlocks = info.f_blocks
            result.freeBlocks = info.f_bfree
            result.availableBlocks = info.f_bavail
            result.totalFiles = info.f_files
            result.freeFiles = info.f_ffree
        }
        return result
    }
    func activate(options: FSTaskOptions) async throws -> FSItem { root }
    func deactivate(options: FSDeactivateOptions) async throws {}
    func mount(options: FSTaskOptions) async throws {}
    func unmount() async {}
    func synchronize(flags: FSSyncFlags) async throws { if fsync(root.fd) != 0 { throw failure() } }
    private let lock = NSLock()
    private let items = NSMapTable<NSNumber, Node>.strongToWeakObjects()

    // Each live backing inode must resolve to one FSItem across create and lookup.
    private func liveItem(_ candidate: Node) throws -> Node {
        let id = NSNumber(value: try candidate.attributes().fileID.rawValue)
        return lock.withLock {
            if let item = items.object(forKey: id) { return item }
            items.setObject(candidate, forKey: id)
            return candidate
        }
    }
    func reclaimItem(_ item: FSItem) async throws {
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            let id = NSNumber(value: try node(item).attributes().fileID.rawValue)
            lock.withLock {
                _ = item.tryReclaim { [items] in
                    if items.object(forKey: id) === item { items.removeObject(forKey: id) }
                }
            }
        }
        #endif
    }
    func lookupItem(named name: FSFileName, inDirectory directory: FSItem) async throws -> (FSItem, FSFileName) {
        (try liveItem(node(directory).child(component(name))), name)
    }
    func attributes(_ desiredAttributes: FSItem.GetAttributesRequest, of item: FSItem) async throws -> FSItem.Attributes {
        try node(item).attributes()
    }
    func setAttributes(_ a: FSItem.SetAttributesRequest, on item: FSItem) async throws -> FSItem.Attributes {
        let n = try node(item)
        if a.isValid(.size) {
            guard let size = off_t(exactly: a.size) else { throw POSIXError(.EFBIG) }
            guard ftruncate(n.fd, size) == 0 else { throw failure() }
            a.consumedAttributes.insert(.size)
        }
        if a.isValid(.mode) {
            guard fchmod(n.fd, mode_t(a.mode & 0o700)) == 0 else { throw failure() }
            a.consumedAttributes.insert(.mode)
        }
        return try n.attributes()
    }
    func createItem(named name: FSFileName, type: FSItem.ItemType, inDirectory directory: FSItem, attributes: FSItem.SetAttributesRequest) async throws -> (FSItem, FSFileName) {
        let dir = try node(directory), key = try component(name)
        switch type {
        case .directory:
            guard mkdirat(dir.fd, key, 0o700) == 0 else { throw failure() }
        case .file:
            let fd = openat(dir.fd, key, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw failure() }
            close(fd)
        default: throw POSIXError(.ENOTSUP)
        }
        let n = try dir.child(key)
        _ = try await setAttributes(attributes, on: n)
        return (try liveItem(n), name)
    }
    func renameItem(_ item: FSItem, inDirectory sourceDirectory: FSItem, named sourceName: FSFileName, to destinationName: FSFileName, inDirectory destinationDirectory: FSItem, overItem: FSItem?) async throws -> FSFileName {
        let moved = try node(item)
        let parent = try node(destinationDirectory).attributes().fileID
        guard try renameat(node(sourceDirectory).fd, component(sourceName), node(destinationDirectory).fd, component(destinationName)) == 0 else { throw failure() }
        moved.parent = parent
        return destinationName
    }
    func removeItem(_ item: FSItem, named name: FSFileName, fromDirectory directory: FSItem) async throws {
        let flags = try node(item).attributes().type == .directory ? AT_REMOVEDIR : 0
        guard try unlinkat(node(directory).fd, component(name), flags) == 0 else { throw failure() }
    }
    func enumerateDirectory(_ directory: FSItem, startingAt cookie: FSDirectoryCookie, verifier: FSDirectoryVerifier, attributes: FSItem.GetAttributesRequest?, packer: FSDirectoryEntryPacker) async throws -> FSDirectoryVerifier {
        let dir = try node(directory)
        let fd = openat(dir.fd, ".", O_DIRECTORY | O_RDONLY)
        guard fd >= 0 else { throw failure() }
        guard let stream = fdopendir(fd) else { close(fd); throw failure() }
        defer { closedir(stream) }
        var index: UInt64 = 0
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
            guard name != ".", name != ".." else { continue }
            index += 1
            if index <= cookie.rawValue { continue }
            let a: FSItem.Attributes
            do { a = try dir.child(name).attributes() }
            catch let e as POSIXError where e.code == .ENOTSUP || e.code == .ENOENT { continue }
            if !packer.packEntry(name: FSFileName(string: name), itemType: a.type, itemID: a.fileID,
                                 nextCookie: FSDirectoryCookie(index), attributes: attributes == nil ? nil : a) { break }
        }
        return verifier
    }
    func read(from item: FSItem, at offset: off_t, length: Int, into buffer: FSMutableFileDataBuffer) async throws -> Int {
        let fd = try node(item).fd
        let count = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, min(length, $0.count), offset) }
        guard count >= 0 else { throw failure() }
        return count
    }
    func write(contents: Data, to item: FSItem, at offset: off_t) async throws -> Int {
        let fd = try node(item).fd
        let count = contents.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, offset) }
        guard count >= 0 else { throw failure() }
        return count
    }
    func createLink(to item: FSItem, named name: FSFileName, inDirectory directory: FSItem) async throws -> FSFileName { throw POSIXError(.ENOTSUP) }
    func createSymbolicLink(named name: FSFileName, inDirectory directory: FSItem, attributes: FSItem.SetAttributesRequest, linkContents: FSFileName) async throws -> (FSItem, FSFileName) { throw POSIXError(.ENOTSUP) }
    func readSymbolicLink(_ item: FSItem) async throws -> FSFileName { throw POSIXError(.ENOTSUP) }
}
