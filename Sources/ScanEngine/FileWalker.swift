import Foundation
import Darwin

struct InodeKey: Hashable { let dev: dev_t; let ino: ino_t }

/// Duyệt cây thư mục bằng lstat/readdir. Tính allocated size (st_blocks), dedupe hard link,
/// không đi theo symlink, không băng qua mount point khác.
public enum FileWalker {
    public struct Metrics: Sendable {
        public var bytes: Int64 = 0
        public var files: Int = 0
        var pendingFiles = 0
        var pendingBytes: Int64 = 0
    }

    public static func metrics(of url: URL, crossDevices: Bool = false, progress: ScanProgress? = nil) -> Metrics {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return Metrics() }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        if !isDir {
            var m = Metrics(); var seen = Set<InodeKey>()
            account(file: st, seen: &seen, m: &m, progress: progress)
            flush(&m, progress)
            ScanCounter.add(m.files)
            return m
        }
        var total = Metrics()
        total.bytes = Int64(st.st_blocks) * 512
        guard let dir = opendir(url.path) else { return total }
        // Cấp đầu: file tính ngay, thư mục con quét song song (một thư mục khổng lồ không còn chạy trên một luồng).
        var subdirs: [String] = []
        var seen = Set<InodeKey>()
        let dfd = dirfd(dir)
        while let ent = readdir(dir) {
            let name = entryName(ent)
            if name == "." || name == ".." { continue }
            var cst = stat()
            guard fstatat(dfd, name, &cst, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            if (cst.st_mode & S_IFMT) == S_IFDIR {
                if !crossDevices && cst.st_dev != st.st_dev { continue }
                total.bytes += Int64(cst.st_blocks) * 512
                subdirs.append(name)
            } else {
                account(file: cst, seen: &seen, m: &total, progress: progress)
            }
        }
        if subdirs.isEmpty { closedir(dir); flush(&total, progress); ScanCounter.add(total.files); return total }
        let parts = UnsafeMutableBufferPointer<Metrics>.allocate(capacity: subdirs.count)
        parts.initialize(repeating: Metrics())
        defer { parts.deallocate() }
        let base = url.path
        let rootDev = st.st_dev
        DispatchQueue.concurrentPerform(iterations: subdirs.count) { i in
            var m = Metrics(); var sn = Set<InodeKey>()
            let fd = openat(dfd, subdirs[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if fd >= 0 {
                walkDir(fd: fd, path: base == "/" ? "/" + subdirs[i] : base + "/" + subdirs[i], rootDev: rootDev,
                        crossDevices: crossDevices, seen: &sn, m: &m, progress: progress)
            }
            flush(&m, progress)
            parts[i] = m
        }
        closedir(dir)
        for m in parts { total.bytes += m.bytes; total.files += m.files }
        flush(&total, progress)
        ScanCounter.add(total.files)
        return total
    }

    public static func allocatedSize(of url: URL) -> Int64 { metrics(of: url).bytes }

    private static func entryName(_ ent: UnsafeMutablePointer<dirent>) -> String {
        withUnsafePointer(to: &ent.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
        }
    }

    private static func flush(_ m: inout Metrics, _ progress: ScanProgress?) {
        if let progress, m.pendingFiles > 0 { progress.add(files: m.pendingFiles, bytes: m.pendingBytes) }
        m.pendingFiles = 0; m.pendingBytes = 0
    }

    @inline(__always)
    private static func account(file st: stat, seen: inout Set<InodeKey>, m: inout Metrics, progress: ScanProgress?) {
        // Hard link: chỉ tính một lần.
        if st.st_nlink > 1 {
            let k = InodeKey(dev: st.st_dev, ino: st.st_ino)
            if !seen.insert(k).inserted { return }
        }
        let size = Int64(st.st_blocks) * 512
        m.bytes += size
        m.files += 1
        if progress != nil {
            m.pendingFiles += 1; m.pendingBytes += size
            if m.pendingFiles >= 1024 { flush(&m, progress) }
        }
    }

    /// Đường nhanh: getattrlistbulk trả về hàng trăm mục (tên, loại, dung lượng cấp phát, số hard link…) chỉ trong một syscall,
    /// thay vì một lần fstatat cho từng file. Nếu hệ tập tin không hỗ trợ thì lùi về walkDirLegacy.
    /// `fd` được đóng ở đây.
    private static func walkDir(fd: Int32, path: String, rootDev: dev_t, crossDevices: Bool,
                                seen: inout Set<InodeKey>, m: inout Metrics, progress: ScanProgress?) {
        if Task.isCancelled { close(fd); return }
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(truncatingIfNeeded: ATTR_CMN_NAME) | attrgroup_t(truncatingIfNeeded: ATTR_CMN_DEVID) | attrgroup_t(truncatingIfNeeded: ATTR_CMN_OBJTYPE) | attrgroup_t(truncatingIfNeeded: ATTR_CMN_FILEID)
        al.fileattr = attrgroup_t(truncatingIfNeeded: ATTR_FILE_LINKCOUNT) | attrgroup_t(truncatingIfNeeded: ATTR_FILE_ALLOCSIZE)
        let cap = 128 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 8)
        defer { buf.deallocate() }
        let cName = attrgroup_t(truncatingIfNeeded: ATTR_CMN_NAME), cDev = attrgroup_t(truncatingIfNeeded: ATTR_CMN_DEVID)
        let cType = attrgroup_t(truncatingIfNeeded: ATTR_CMN_OBJTYPE), cId = attrgroup_t(truncatingIfNeeded: ATTR_CMN_FILEID)
        let fLink = attrgroup_t(truncatingIfNeeded: ATTR_FILE_LINKCOUNT), fAlloc = attrgroup_t(truncatingIfNeeded: ATTR_FILE_ALLOCSIZE)
        var first = true
        progress?.setCurrent(path)
        while true {
            let n = getattrlistbulk(fd, &al, buf, cap, 0)
            if n < 0 {
                if first { walkDirLegacy(fd: fd, path: path, rootDev: rootDev, crossDevices: crossDevices, seen: &seen, m: &m, progress: progress); return }
                break
            }
            if n == 0 { break }
            first = false
            var p = UnsafeRawPointer(buf)
            for _ in 0..<Int(n) {
                let entryLen = Int(p.loadUnaligned(as: UInt32.self))
                var q = p + 4
                let ra = q.loadUnaligned(as: attribute_set_t.self); q += MemoryLayout<attribute_set_t>.size
                var namePtr: UnsafePointer<CChar>? = nil
                var dev: UInt32 = 0, type: UInt32 = 0, ino: UInt64 = 0, link: UInt32 = 1, alloc: Int64 = 0
                if ra.commonattr & cName != 0 {
                    let off = Int(q.loadUnaligned(as: Int32.self))
                    namePtr = (q + off).assumingMemoryBound(to: CChar.self); q += MemoryLayout<attrreference_t>.size
                }
                if ra.commonattr & cDev != 0 { dev = q.loadUnaligned(as: UInt32.self); q += 4 }
                if ra.commonattr & cType != 0 { type = q.loadUnaligned(as: UInt32.self); q += 4 }
                if ra.commonattr & cId != 0 { ino = q.loadUnaligned(as: UInt64.self); q += 8 }
                if ra.fileattr & fLink != 0 { link = q.loadUnaligned(as: UInt32.self); q += 4 }
                if ra.fileattr & fAlloc != 0 { alloc = q.loadUnaligned(as: Int64.self); q += 8 }
                p += entryLen
                if type == 2 {   // VDIR
                    if !crossDevices && Int32(bitPattern: dev) != rootDev { continue }
                    guard let namePtr else { continue }
                    let cfd = openat(fd, namePtr, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    if cfd >= 0 {
                        let name = String(cString: namePtr)
                        walkDir(fd: cfd, path: path == "/" ? "/" + name : path + "/" + name, rootDev: rootDev,
                                crossDevices: crossDevices, seen: &seen, m: &m, progress: progress)
                    }
                } else {
                    if link > 1, !seen.insert(InodeKey(dev: Int32(bitPattern: dev), ino: ino_t(ino))).inserted { continue }
                    m.bytes += alloc; m.files += 1
                    if progress != nil {
                        m.pendingFiles += 1; m.pendingBytes += alloc
                        if m.pendingFiles >= 1024 { flush(&m, progress) }
                    }
                }
            }
            if Task.isCancelled { break }
        }
        close(fd)
    }

    /// Duyệt đệ quy qua file descriptor của thư mục (fstatat/openat) — tránh phân giải lại cả đường dẫn cho mỗi file.
    /// `fd` được đóng ở đây.
    private static func walkDirLegacy(fd: Int32, path: String, rootDev: dev_t, crossDevices: Bool,
                                      seen: inout Set<InodeKey>, m: inout Metrics, progress: ScanProgress?) {
        if Task.isCancelled { close(fd); return }
        guard let dir = fdopendir(fd) else { close(fd); return }
        defer { closedir(dir) }
        progress?.setCurrent(path)
        while let ent = readdir(dir) {
            let isDirHint = ent.pointee.d_type == UInt8(DT_DIR)
            if isDirHint {
                let name = entryName(ent)
                if name == "." || name == ".." { continue }
                var cst = stat()
                guard fstatat(fd, name, &cst, AT_SYMLINK_NOFOLLOW) == 0, (cst.st_mode & S_IFMT) == S_IFDIR else { continue }
                if !crossDevices && cst.st_dev != rootDev { continue }
                m.bytes += Int64(cst.st_blocks) * 512
                let cfd = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                if cfd >= 0 {
                    walkDir(fd: cfd, path: path == "/" ? "/" + name : path + "/" + name, rootDev: rootDev,
                            crossDevices: crossDevices, seen: &seen, m: &m, progress: progress)
                }
            } else {
                var cst = stat()
                let ok = withUnsafePointer(to: &ent.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { fstatat(fd, $0, &cst, AT_SYMLINK_NOFOLLOW) }
                }
                if ok != 0 { continue }
                if (cst.st_mode & S_IFMT) == S_IFDIR {   // d_type không đáng tin trên một số FS
                    if !crossDevices && cst.st_dev != rootDev { continue }
                    m.bytes += Int64(cst.st_blocks) * 512
                    let name = entryName(ent)
                    let cfd = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    if cfd >= 0 {
                        walkDir(fd: cfd, path: path == "/" ? "/" + name : path + "/" + name, rootDev: rootDev,
                                crossDevices: crossDevices, seen: &seen, m: &m, progress: progress)
                    }
                } else {
                    account(file: cst, seen: &seen, m: &m, progress: progress)
                }
            }
        }
    }

    /// Liệt kê con trực tiếp (tên, stat) của một thư mục.
    public static func children(of url: URL) -> [(url: URL, isDir: Bool, isSymlink: Bool)] {
        guard let dir = opendir(url.path) else { return [] }
        defer { closedir(dir) }
        var out: [(URL, Bool, Bool)] = []
        while let ent = readdir(dir) {
            let name = withUnsafePointer(to: &ent.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            let child = url.appendingPathComponent(name)
            var st = stat()
            guard lstat(child.path, &st) == 0 else { continue }
            let t = st.st_mode & S_IFMT
            out.append((child, t == S_IFDIR, t == S_IFLNK))
        }
        return out
    }

    public static func mtime(of url: URL) -> Date? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
    }

    public static func atime(of url: URL) -> Date? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(st.st_atimespec.tv_sec))
    }
}

/// Tổng số file engine đã duyệt trong phiên này; UI lấy phần tăng thêm để cộng vào thống kê "đã quét".
public enum ScanCounter {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pending: Int64 = 0
    public static func add(_ n: Int) { lock.lock(); pending += Int64(n); lock.unlock() }
    public static func takeDelta() -> Int64 { lock.lock(); defer { lock.unlock() }; let d = pending; pending = 0; return d }
}
