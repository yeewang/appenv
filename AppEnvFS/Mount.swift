import Foundation

// Preserve the original CLI while running the mount operation in the signed host.
@main struct Mount {
    static func main() throws {
        guard CommandLine.arguments.count == 2, let executable = Bundle.main.executableURL else {
            fputs("Usage: appenv-mount /path/Work.appenvfs\n", stderr)
            exit(1)
        }
        let host = Process()
        host.executableURL = executable.deletingLastPathComponent().appendingPathComponent("AppEnvDesktop")
        host.arguments = ["--mount", CommandLine.arguments[1]]
        try host.run()
        host.waitUntilExit()
        exit(host.terminationStatus)
    }
}
