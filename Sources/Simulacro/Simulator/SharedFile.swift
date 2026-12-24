import Foundation

/// The files in /tmp the app and the injected library talk through. Every user of the Mac can write in that folder, so
/// a file is read only when it is a plain file of this user (the library does the same: `Injected/OwnFile.h`).
enum SharedFile {
    static func read(_ path: String) -> Data? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { return nil }
        return FileManager.default.contents(atPath: path)
    }

    /// Replaces the file in one go, readable by this user only from the first byte: it may carry typed text, or bodies
    /// copied from real responses. The temporary file has to be new, so a link left with that name is not followed.
    static func write(_ data: Data, to path: String) throws {
        let temporary = path + ".\(getpid())"
        unlink(temporary)
        let file = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        do {
            try FileHandle(fileDescriptor: file, closeOnDealloc: true).write(contentsOf: data)
            guard rename(temporary, path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(temporary)
            throw error
        }
    }
}
