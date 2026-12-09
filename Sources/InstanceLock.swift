import Foundation
import Darwin

/// The resident app owns this lock. Diagnostic processes intentionally do not.
final class InstanceLock {
    private let descriptor: Int32

    init?(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let failure = errno
            close(descriptor)
            if failure == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }
}

enum LaunchMode: Equatable {
    case normal
    case diagnostic(output: URL, selectRegion: Bool)

    static func parse(_ arguments: [String]) throws -> LaunchMode {
        let indices = arguments.indices.filter { arguments[$0] == "--diagnose" }
        guard let index = indices.first else {
            if arguments.contains("--select-region") { throw MoriError.message("--select-region 需要同时指定 --diagnose 报告路径。") }
            return .normal
        }
        guard indices.count == 1, arguments.indices.contains(index + 1),
              !arguments[index + 1].isEmpty, !arguments[index + 1].hasPrefix("--") else {
            throw MoriError.message("用法：--diagnose 报告路径 [--select-region]")
        }
        return .diagnostic(output: URL(fileURLWithPath: arguments[index + 1]),
                           selectRegion: arguments.contains("--select-region"))
    }
}
