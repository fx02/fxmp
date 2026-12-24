// One fxmp per data folder: the first one holds an exclusive lock on a file in
// it (released by the system when the process ends, even after a crash), with
// its process id written into the file for the next one to find.

import Foundation

final class InstanceLock {
    static let fileName = "fxmp.lock"
    private let descriptor: Int32

    /// Takes the lock in `folder`; nil while another process holds it.
    init?(folder: URL) {
        let path = folder.appendingPathComponent(InstanceLock.fileName).path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        descriptor = fd
        let pid = Array("\(getpid())\n".utf8)
        _ = ftruncate(fd, 0)
        _ = pid.withUnsafeBufferPointer { pwrite(fd, $0.baseAddress, $0.count, 0) }
    }

    deinit { close(descriptor) }

    /// The process id the holder wrote, if any.
    static func holder(in folder: URL) -> pid_t? {
        let url = folder.appendingPathComponent(fileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
