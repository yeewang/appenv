import Foundation
import Darwin

extension Store {
    func privateVariables(_ id: UUID) throws -> [String: String] {
        let paths = ["HOME": "", "TMPDIR": "tmp", "XDG_CONFIG_HOME": ".config",
                     "XDG_DATA_HOME": ".local/share", "XDG_STATE_HOME": ".local/state",
                     "XDG_CACHE_HOME": ".cache", "XDG_RUNTIME_DIR": "run"]
        var result = [String: String]()
        let fm = FileManager.default
        for (key, relative) in paths {
            var url = directory(id)
            for component in ["Home"] + relative.split(separator: "/").map(String.init) {
                url.appendPathComponent(component)
                if mkdir(url.path, 0o700) != 0 && errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let attrs = try fm.attributesOfItem(atPath: url.path)
                guard attrs[.type] as? FileAttributeType == .typeDirectory,
                      (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                      (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700 else {
                    throw AppEnvError("Expected a private directory owned by you at \(url.path)")
                }
            }
            result[key] = url.path + (key == "TMPDIR" ? "/" : "")
        }
        return result
    }

    // Only the explicit CLI experiment uses this policy. No unsandboxed retry.
    public func restrictedCommand(_ selector: String, arguments: [String]) throws -> Int32 {
        guard arguments.first?.hasPrefix("/") == true else { throw AppEnvError("Specify an absolute executable path.") }
        return try withStoppedEnvironment(selector) { env in
            try runRestricted(env, arguments: arguments)
        }
    }

    private func runRestricted(_ env: Environment, arguments: [String]) throws -> Int32 {
        func canonical(_ path: String) throws -> String {
            guard let pointer = realpath(path, nil) else { throw AppEnvError("Cannot resolve sandbox directory.") }
            defer { free(pointer) }
            return String(cString: pointer)
        }
        let home = directory(env.id).appendingPathComponent("Home")
        let process = Process()
        process.environment = try privateVariables(env.id).merging(["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]) { a, _ in a }
        process.currentDirectoryURL = home
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        let policy = """
        (version 1)
        (allow default)
        (deny file-write*)
        (allow file-write* (subpath (param "HOME_DIR")) (literal "/dev/null"))
        (deny file-read* (subpath (param "STORE")))
        (allow file-read* (subpath (param "HOME_DIR")))
        """
        process.arguments = ["-D", "HOME_DIR=" + (try canonical(home.path)), "-D", "STORE=" + (try canonical(root.path)), "-p", policy] + arguments
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}
