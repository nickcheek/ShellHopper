import Foundation
import CryptoKit

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Entry: Equatable {
    let name: String
    let mode: UInt32
    let size: UInt64?
    let modified: Date?
    var folder: Bool { mode & 0xf000 == 0x4000 }
    var regular: Bool { mode & 0xf000 == 0x8000 }
    var link: Bool { mode & 0xf000 == 0xa000 }
}

func child(_ parent: String, _ name: String) -> String {
    (parent == "/" ? "/" : parent + "/") + name
}

// SFTP v3 over OpenSSH. Keep paths as length-prefixed strings, including spaces
// and shell metacharacters. All requests run on the window's serial queue.
private func number<T: FixedWidthInteger>(_ value: T) -> Data {
    withUnsafeBytes(of: value.bigEndian) { Data($0) }
}
private func word(_ value: UInt32) -> Data { number(value) }
private func field(_ bytes: Data) -> Data { word(UInt32(bytes.count)) + bytes }
private func path(_ text: String) -> Data { field(Data(text.utf8)) }

private struct Packet {
    var data: Data
    mutating func take(_ count: Int) throws -> Data {
        guard count <= data.count else { throw Failure("Incomplete SFTP reply.") }
        defer { data.removeFirst(count) }
        return data.prefix(count)
    }
    mutating func uint() throws -> UInt32 {
        try take(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }
    mutating func bytes() throws -> Data {
        let count = try uint()
        return try take(Int(count))
    }
    mutating func text() throws -> String {
        guard let value = String(data: try bytes(), encoding: .utf8), !value.utf8.contains(0)
        else { throw Failure("The server returned an unsupported filename.") }
        return value
    }
    mutating func entry(_ name: String) throws -> Entry {
        let flags = try uint()
        let size = flags & 1 == 0 ? nil : try take(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        if flags & 2 != 0 { _ = try take(8) }
        let mode = flags & 4 == 0 ? 0 : try uint()
        var date: Date?
        if flags & 8 != 0 {
            _ = try uint()
            date = Date(timeIntervalSince1970: TimeInterval(try uint()))
        }
        if flags & 0x80000000 != 0 {
            for _ in 0..<(try uint()) { _ = try bytes(); _ = try bytes() }
        }
        return Entry(name: name, mode: mode, size: size, modified: date)
    }
}

private enum End: Error { case eof, missing }

enum CopyConflict { case folder, file, unsupportedReplacement }

final class Session {
    private let ssh = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private var id: UInt32 = 0
    var confirm: (_ destination: String, _ conflict: CopyConflict) -> Bool = { _, _ in false }
    private var atomicRename = false
    var progress: ((String, UInt64, UInt64?, TimeInterval) -> Void)?
    var cancellation: Progress?
    private var lastUpdate = Date.distantPast

    func checkCancellation() throws {
        if cancellation?.isCancelled == true { throw CocoaError(.userCancelled) }
    }

    private func skipped() {
        cancellation?.setUserInfoObject(true, forKey: .init("skipped"))
    }

    private func report(_ name: String, _ offset: UInt64, _ total: UInt64?, _ start: Date) {
        guard Date().timeIntervalSince(lastUpdate) >= 0.25 || offset == total else { return }
        lastUpdate = Date()
        progress?(name, offset, total, Date().timeIntervalSince(start))
    }
    private var diagnostic = Data()
    private let lock = NSLock()

    init(_ args: [String]) throws {
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.arguments = ["-T", "-s", "-oRemoteCommand=none", "-oClearAllForwardings=yes",
                         "-oConnectTimeout=15", "-oServerAliveInterval=15",
                         "-oServerAliveCountMax=3"] + args + ["sftp"]
        var env = ProcessInfo.processInfo.environment
        env["SSH_ASKPASS"] = CommandLine.arguments[0]
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["SHELLHOPPER_ASKPASS"] = "1"
        ssh.environment = env
        ssh.standardInput = input
        ssh.standardOutput = output
        ssh.standardError = errors
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil }
            guard let self else { return }
            self.lock.lock()
            self.diagnostic = (self.diagnostic + bytes).suffix(4096)
            self.lock.unlock()
        }
        try ssh.run()
        try send(Data([1]) + word(3))
        var version = try receive()
        guard try version.take(1) == Data([2]), try version.uint() == 3 else {
            throw Failure("This server does not support SFTP version 3.")
        }
        while !version.data.isEmpty {
            let key = try version.bytes()
            let value = try version.bytes()
            if key == Data("posix-rename@openssh.com".utf8), value == Data("1".utf8) {
                atomicRename = true
            }
        }
    }

    deinit {
        errors.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if ssh.isRunning { ssh.terminate() }
    }

    private func send(_ data: Data) throws {
        try input.fileHandleForWriting.write(contentsOf: field(data))
    }

    private func read(_ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let part = try output.fileHandleForReading.read(upToCount: count - data.count),
                  !part.isEmpty else {
                lock.lock()
                defer { lock.unlock() }
                throw Failure("SSH disconnected. " + String(decoding: diagnostic, as: UTF8.self))
            }
            data.append(part)
        }
        return data
    }

    private func receive() throws -> Packet {
        var header = Packet(data: try read(4))
        let length = try header.uint()
        guard length >= 5, length <= 4_194_304 else { throw Failure("Invalid SFTP response.") }
        return Packet(data: try read(Int(length)))
    }

    private func request(_ type: UInt8, _ body: Data, expect: UInt8 = 101) throws -> Packet {
        id &+= 1
        try send(Data([type]) + word(id) + body)
        var reply = try receive()
        let kind = try reply.take(1).first
        guard try reply.uint() == id else { throw Failure("Unexpected SFTP request ID.") }
        if kind == 101 {
            let status = try reply.uint()
            if status == 1 && (type == 12 || type == 5) { throw End.eof }
            if type == 7 && status == 2 { throw End.missing }
            if status != 0 {
                let reason = try reply.text()
                throw Failure("SFTP error \(status) — \(reason)")
            }
        }
        guard kind == expect else { throw Failure("Unexpected SFTP response.") }
        return reply
    }

    private func withHandle<T>(_ type: UInt8, _ body: Data, _ work: (Data) throws -> T) throws -> T {
        var result = try request(type, body, expect: 102)
        let handle = field(try result.bytes())
        let value: T
        do { value = try work(handle) }
        catch { _ = try? request(4, handle); throw error }
        _ = try request(4, handle)
        return value
    }

    // Each pane owns a separate SSH master. Run a no-PTY sibling on that
    // connection and look up only its one interactive sibling's directory.
    // A fresh SSH session would report its own home, so forbid fallback login.
    static func paneDirectory(_ socket: String) -> String? {
        let script = #"""
        set -f
        shell=
        for pid in $(pgrep -P "$PPID"); do
            [ "$pid" != "$$" ] || continue
            tty=$(ps -p "$pid" -o tty= | tr -d ' ') || continue
            case "$tty" in ''|'?'|'??'|'-') continue ;; esac
            [ -z "$shell" ] || exit 1
            shell=$pid
        done
        [ -n "$shell" ] || exit 1
        if [ -d /proc ]; then
            readlink "/proc/$shell/cwd" || exit 1
        else
            /usr/sbin/lsof -a -p "$shell" -d cwd -Fn | sed -n 's/^n//p'
        fi
        """#
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-F", "/dev/null", "-S", socket, "-T", "-n",
                             "-oBatchMode=yes", "-oProxyCommand=false", "--", "shellhopper",
                             "exec /bin/sh -c '" + script.replacingOccurrences(of: "'", with: "'\\''") + "'"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            if process.isRunning { process.terminate() }
        }
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, bytes.last == 10,
              let path = String(data: bytes.dropLast(), encoding: .utf8),
              path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return path
    }

    func resolve(_ directory: String) throws -> String {
        var reply = try request(16, path(directory), expect: 104)
        guard try reply.uint() == 1 else { throw Failure("Cannot resolve folder.") }
        return try reply.text()
    }

    func list(_ directory: String) throws -> [Entry] {
        try withHandle(11, path(directory)) { handle in
            var entries = [Entry]()
            while true {
                do {
                    try checkCancellation()
                    var reply = try request(12, handle, expect: 104)
                    let count = try reply.uint()
                    if count == 0 { break }
                    for _ in 0..<count {
                        let name = try reply.text()
                        _ = try reply.bytes()
                        let entry = try reply.entry(name)
                        if name == "." || name == ".." { continue }
                        guard !name.isEmpty, !name.utf8.contains(47) else { throw Failure("Invalid filename.") }
                        entries.append(entry)
                    }
                } catch End.eof { break }
            }
            return entries.sorted {
                if $0.folder != $1.folder { return $0.folder }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    private func remoteEntry(_ destination: String) throws -> Entry? {
        do {
            var attrs = try request(7, path(destination), expect: 105) // LSTAT
            return try attrs.entry(destination)
        } catch End.missing { return nil }
    }

    func changeMode(_ copy: CopyItem, _ bits: UInt32) throws {
        guard let current = try remoteEntry(copy.remote), current.regular || current.folder,
              current.mode == copy.entry.mode, bits <= 0o777 else {
            throw Failure("Item changed. Refresh before changing permissions.")
        }
        _ = try request(9, path(copy.remote) + word(4) + word((current.mode & 0o7000) | bits))
    }

    private func unusedPath(in directory: String, name: String) throws -> String {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.utf8.contains(47), !name.utf8.contains(0) else {
            throw Failure("Enter a single file or folder name without a slash.")
        }
        let destination = child(directory, name)
        guard try remoteEntry(destination) == nil else {
            throw Failure("“\(name)” already exists. Choose a different name.")
        }
        return destination
    }

    func createFolder(in directory: String, name: String) throws {
        let destination = try unusedPath(in: directory, name: name)
        _ = try request(14, path(destination) + word(0))
    }

    func renameItem(in directory: String, entry: Entry, to name: String) throws {
        let destination = try unusedPath(in: directory, name: name)
        // Standard SFTP v3 RENAME rejects an existing destination.
        _ = try request(18, path(child(directory, entry.name)) + path(destination))
    }

    func deleteItem(in directory: String, entry: Entry) throws {
        let target = child(directory, entry.name)
        // Check the current type without following links, even for nested items.
        guard let current = try remoteEntry(target),
              current.mode & 0xf000 == entry.mode & 0xf000 else {
            throw Failure("“\(target)” changed. Refresh and try again.")
        }
        if current.folder {
            for item in try list(target) {
                try deleteItem(in: target, entry: item)
            }
            _ = try request(15, path(target))
        } else {
            _ = try request(13, path(target))
        }
    }

    private func localEntry(_ url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw Failure("Cannot inspect \(url.path). \(String(cString: strerror(errno)))")
    }

    private func conflict(_ destination: String) -> Failure {
        Failure("Cannot merge a file with a folder, link, or special item at \(destination). Nothing there was replaced.")
    }

    func download(_ entry: Entry, from remote: String, to local: URL, merging: Bool = false) throws {
        try checkCancellation()
        let existing = try localEntry(local)
        if entry.folder {
            if let existing {
                guard existing.st_mode & S_IFMT == S_IFDIR else { throw conflict(local.path) }
                guard merging || confirm(local.path, .folder) else { skipped(); return }
            } else if mkdir(local.path, 0o700) != 0 {
                throw Failure("Cannot create \(local.lastPathComponent). \(String(cString: strerror(errno)))")
            }
            for item in try list(remote) {
                try download(item, from: child(remote, item.name), to: local.appendingPathComponent(item.name),
                             merging: existing != nil)
            }
            return
        }
        guard entry.regular else { throw Failure("Cannot copy links or special files. \(entry.name)") }
        guard let existing else {
            try readFile(entry, from: remote, to: local)
            return
        }
        guard existing.st_mode & S_IFMT == S_IFREG else { throw conflict(local.path) }
        guard confirm(local.path, .file) else { skipped(); return }
        let temp = local.deletingLastPathComponent().appendingPathComponent(".shellhopper-\(UUID().uuidString)")
        try readFile(entry, from: remote, to: temp)
        defer { unlink(temp.path) }
        guard let current = try localEntry(local), current.st_ino == existing.st_ino,
              current.st_dev == existing.st_dev, current.st_size == existing.st_size,
              current.st_ctimespec.tv_sec == existing.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == existing.st_ctimespec.tv_nsec else {
            throw Failure("The destination changed during the download. Retry \(local.path).")
        }
        guard chmod(temp.path, existing.st_mode & 0o777) == 0, rename(temp.path, local.path) == 0 else {
            throw Failure("Cannot replace \(local.path). \(String(cString: strerror(errno)))")
        }
    }

    private func readFile(_ entry: Entry, from remote: String, to local: URL) throws {
        try withHandle(3, path(remote) + word(1) + word(0)) { handle in
            let fd = open(local.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else { throw Failure("Cannot create \(local.lastPathComponent). \(String(cString: strerror(errno)))") }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                let start = Date()
                var offset: UInt64 = 0
                while true {
                    try checkCancellation()
                    do {
                        var reply = try request(5, handle + number(offset) + word(32768), expect: 103)
                        let bytes = try reply.bytes()
                        guard !bytes.isEmpty else { throw Failure("Empty SFTP read.") }
                        try file.write(contentsOf: bytes)
                        offset += UInt64(bytes.count)
                        report(entry.name, offset, entry.size, start)
                    } catch End.eof { break }
                }
                if let size = entry.size, size != offset { throw Failure("File size changed. Refresh and retry.") }
                try file.close()
            } catch {
                unlink(local.path)
                throw error
            }
        }
    }

    func ensureEditable(_ remote: String) throws {
        guard atomicRename, try remoteEntry(remote)?.regular == true else {
            throw Failure("Remote editing needs a regular file and support for safe file replacement.")
        }
    }

    private func digest(_ remote: String) throws -> SHA256.Digest {
        try withHandle(3, path(remote) + word(1) + word(0)) { handle in
            var hash = SHA256()
            var offset: UInt64 = 0
            while true {
                do {
                    var reply = try request(5, handle + number(offset) + word(32768), expect: 103)
                    let bytes = try reply.bytes()
                    guard !bytes.isEmpty else { throw Failure("Empty SFTP read.") }
                    hash.update(data: bytes)
                    offset += UInt64(bytes.count)
                } catch End.eof { return hash.finalize() }
            }
        }
    }

    func upload(_ local: URL, to remote: String, merging: Bool = false, editing: SHA256.Digest? = nil) throws {
        try checkCancellation()
        let info = try local.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        if info.isSymbolicLink == true { throw Failure("Cannot upload symbolic links.") }
        let existing = try remoteEntry(remote)
        if let editing {
            guard let existing, existing.regular, info.isRegularFile == true, atomicRename else {
                throw Failure("The original file is unavailable or this server cannot safely replace it.")
            }
            guard try digest(remote) == editing else {
                throw Failure("The server file changed. Your local changes were kept separately.")
            }
        }
        if info.isDirectory == true {
            if let existing {
                guard existing.folder else { throw conflict(remote) }
                guard merging || confirm(remote, .folder) else { skipped(); return }
            } else {
                _ = try request(14, path(remote) + word(0))
            }
            for url in try FileManager.default.contentsOfDirectory(at: local, includingPropertiesForKeys: nil) {
                try upload(url, to: child(remote, url.lastPathComponent), merging: existing != nil)
            }
            return
        }
        guard info.isRegularFile == true else { throw Failure("Only files and folders can be uploaded.") }
        if let existing {
            guard existing.regular else { throw conflict(remote) }
            guard atomicRename else {
                skipped()
                _ = confirm(remote, .unsupportedReplacement)
                return
            }
            guard editing != nil || confirm(remote, .file) else { skipped(); return }
        }
        let file = try FileHandle(forReadingFrom: local)
        defer { try? file.close() }
        // Stage replacements in the same directory so an interrupted copy leaves the original intact.
        let target = child((remote as NSString).deletingLastPathComponent,
                           ".shellhopper-\(UUID().uuidString)")
        var created = false
        defer {
            if created { _ = try? request(13, path(target)) }
        }
        // WRITE | CREAT | EXCL, including for temporary files.
        let attrs = existing == nil ? word(0) : word(4) + word(0o600)
        try withHandle(3, path(target) + word(0x2a) + attrs) { handle in
            created = true
            let start = Date()
            let total = try local.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(UInt64.init)
            var offset: UInt64 = 0
            while let bytes = try file.read(upToCount: 32768), !bytes.isEmpty {
                try checkCancellation()
                _ = try request(6, handle + number(offset) + field(bytes))
                offset += UInt64(bytes.count)
                report(local.lastPathComponent, offset, total, start)
            }
            try checkCancellation()
            if let existing {
                _ = try request(10, handle + word(4) + word(existing.mode & 0o777))
            }
        }
        if let existing {
            if let editing, try digest(remote) != editing {
                throw Failure("Remote file changed while saving. The server copy was left alone.")
            }
            try checkCancellation()
            guard try remoteEntry(remote) == existing else {
                throw Failure("The destination changed during the upload. Retry \(remote).")
            }
            _ = try request(200, path("posix-rename@openssh.com") + path(target) + path(remote))
        } else {
            try checkCancellation()
            _ = try request(18, path(target) + path(remote))
        }
        created = false
    }
}
