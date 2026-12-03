import Darwin
import Foundation

/// File descriptors survive a rename and release their flock if the owner crashes.
/// The parent lock closes the gap between creating a directory and acquiring its lease.
final class ModelStaging {
    enum Kind: String {
        case sage = ".sage-download-"
        case gguf = ".import-"
    }

    let url: URL
    private let fd: Int32

    init(in parent: URL, kind: Kind) throws {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        url = parent.appendingPathComponent(kind.rawValue + "v2-" + UUID().uuidString, isDirectory: true)
        let path = url.path
        fd = try Self.withDirectoryLock(parent) {
            guard mkdir(path, 0o700) == 0 else { throw Self.error() }
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { _ = rmdir(path); throw Self.error() }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                let failure = Self.error()
                close(fd)
                _ = rmdir(path)
                throw failure
            }
            return fd
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
        close(fd)
    }

    private static func error() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    static func withDirectoryLock<T>(_ directory: URL, _ body: () throws -> T) throws -> T {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw error() }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw error() }
        }
        return try body()
    }

    static func reap(in parent: URL, kind: Kind) {
        try? withDirectoryLock(parent) {
            let manager = FileManager.default
            var boot = timeval()
            var length = MemoryLayout.size(ofValue: boot)
            let bootTime = sysctlbyname("kern.boottime", &boot, &length, nil, 0) == 0 ? boot.tv_sec : 0
            for url in try manager.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
                let name = url.lastPathComponent
                guard name.hasPrefix(kind.rawValue) else { continue }
                let suffix = name.dropFirst(kind.rawValue.count)
                let managed = suffix.hasPrefix("v2-")
                let id = String(managed ? suffix.dropFirst(3) : suffix)
                guard UUID(uuidString: id)?.uuidString == id else { continue }
                let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { continue }
                defer { close(fd) }
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { continue }
                if !managed {
                    // A pre-lease build could still own this directory during the same boot.
                    var st = stat()
                    guard fstat(fd, &st) == 0, st.st_birthtimespec.tv_sec > 0,
                          st.st_birthtimespec.tv_sec < bootTime,
                          let files = try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil),
                          files.allSatisfy({ file in
                              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                              guard info?.isRegularFile == true, info?.isSymbolicLink == false else { return false }
                              switch kind {
                              case .sage:
                                  return ["encoder_model.onnx", "decoder_model.onnx", "vocab.json", "merges.txt"]
                                      .contains(file.lastPathComponent)
                              case .gguf:
                                  return files.count == 1 && file.pathExtension.lowercased() == "gguf"
                              }
                          }) else { continue }
                }
                try? manager.removeItem(at: url)
            }
        }
    }
}
