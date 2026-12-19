import Darwin
import Foundation

/// The system replaces or updates Assertions.json when the active Focus changes.
/// Its file metadata can be observed without reading the protected Focus database.
struct FocusFileRevision: Equatable {
    let inode: UInt64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let length: Int64

    static let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json").path

    static func read(path: String = path) -> FocusFileRevision? {
        var info = stat()
        guard path.withCString({ lstat($0, &info) }) == 0 else { return nil }
        return FocusFileRevision(inode: info.st_ino,
                                 modifiedSeconds: info.st_mtimespec.tv_sec,
                                 modifiedNanoseconds: info.st_mtimespec.tv_nsec,
                                 length: info.st_size)
    }
}
