// Shared by the watcher and the player.
import Foundation

/// Current size of a file in bytes, or -1 if it can't be read.
func fileSize(_ path: String) -> Int64 {
    var st = stat()
    return stat(path, &st) == 0 ? Int64(st.st_size) : -1
}

/// Final size of an MP4 from its top-level boxes: the end of the `mdat` box.
/// LINE's videos keep `moov` at the front, so this is known from the first few
/// KB even while the rest of the file is still downloading.
func mp4ExpectedSize(_ path: String) -> Int64? {
    guard let h = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? h.close() }
    let n = fileSize(path)
    var off: Int64 = 0
    while off + 8 <= n {
        guard (try? h.seek(toOffset: UInt64(off))) != nil else { return nil }
        let hdr = h.readData(ofLength: 8)
        guard hdr.count == 8 else { return nil }
        var size = Int64(hdr.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        let type = String(decoding: hdr.suffix(4), as: UTF8.self)
        if size == 1 {                                   // 64-bit box size follows
            let big = h.readData(ofLength: 8)
            guard big.count == 8 else { return nil }
            size = Int64(bitPattern: big.reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        }
        if size <= 0 { return nil }                      // 0 = "to end of file": unknown
        if type == "mdat" { return off + size }
        off += size
    }
    return nil
}

/// True once the file has reached its final size.
func mp4Complete(_ path: String) -> Bool {
    guard let total = mp4ExpectedSize(path) else { return false }
    return fileSize(path) >= total
}
