import Darwin
import Foundation

/// Checks whether this (sandboxed) app may posix_spawn a child process.
enum SpawnProbe {
    static let childFlag = "-spawnprobe-child"
    static let childExitCode: Int32 = 42

    struct Result: Codable {
        let spawnReturn: Int32
        let spawnErrno: String
        let childExitStatus: Int32?
    }

    /// Call first thing at launch: a probe child exits immediately.
    static func exitIfChild() {
        if CommandLine.arguments.contains(childFlag) { exit(childExitCode) }
    }

    static func run() -> Result {
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(exe), strdup(childFlag), nil]
        defer { argv.forEach { free($0) } }
        let rc = posix_spawn(&pid, exe, nil, nil, argv, environ)
        guard rc == 0 else {
            return Result(spawnReturn: rc, spawnErrno: String(cString: strerror(rc)), childExitStatus: nil)
        }
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        let exited = (status & 0x7f) == 0
        return Result(spawnReturn: 0, spawnErrno: "OK",
                      childExitStatus: exited ? (status >> 8) & 0xff : -status)
    }
}
