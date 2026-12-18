import AppKit
import CryptoKit
import UniformTypeIdentifiers

private func workingCopy(_ name: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ShellHopper-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    return folder.appendingPathComponent(name)
}

private func checksum(_ file: URL) throws -> SHA256.Digest {
    let stream = try FileHandle(forReadingFrom: file)
    defer { try? stream.close() }
    var hash = SHA256()
    while let chunk = try stream.read(upToCount: 262144), !chunk.isEmpty {
        hash.update(data: chunk)
    }
    return hash.finalize()
}

final class RemoteEdit {
    let file: URL
    var baseline: SHA256.Digest
    var uploading = false
    var paused = false
    var changed = false
    var monitor: DispatchSourceTimer?
    var debounce: DispatchWorkItem?

    init(_ file: URL, _ baseline: SHA256.Digest) {
        self.file = file
        self.baseline = baseline
    }

    // Check the path instead of watching one inode. Editors can either write
    // in place or swap in a new file on save. Wait for writes to settle.
    func watch(_ save: @escaping () -> Void) throws {
        let path = file.path
        func stamp() -> String? {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            return "\(info.st_ino)-\(info.st_size)-\(info.st_mtimespec.tv_sec)-\(info.st_mtimespec.tv_nsec)"
        }
        guard var previous = stamp() else { throw Failure("Cannot monitor this working copy.") }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + 0.4, repeating: 0.4, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in
            guard let self, !self.paused, let current = stamp(), current != previous else { return }
            previous = current
            self.changed = true
            self.debounce?.cancel()
            let next = DispatchWorkItem(block: save)
            self.debounce = next
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: next)
        }
        monitor = source
        source.resume()
    }

    deinit {
        monitor?.cancel()
        debounce?.cancel()
    }
}

extension Browser {
    @objc func quickLook() {
        guard pending == 0, table.numberOfSelectedRows == 1 else { return }
        let copy = item(table.selectedRow)
        guard copy.entry.regular else { return }
        perform("Previewing \(copy.entry.name)…") { session in
            let file = try workingCopy(copy.entry.name)
            let preview = Process()
            preview.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
            preview.arguments = ["-p", file.path]
            preview.standardOutput = FileHandle.nullDevice
            preview.terminationHandler = { _ in try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            do {
                try session.download(copy.entry, from: copy.remote, to: file)
                try preview.run()
            } catch {
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                throw error
            }
            return {}
        }
    }

    @objc func editRemote() { beginEditing(chooseEditor: false) }
    @objc func editRemoteWith() { beginEditing(chooseEditor: true) }

    private func editorURL(for copy: CopyItem, chooseEditor: Bool) -> URL? {
        let preferred = preferences.string(forKey: "editor").flatMap { path -> URL? in
            let app = URL(fileURLWithPath: path)
            guard let executable = Bundle(url: app)?.executableURL,
                  FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
            return app
        }
        if !chooseEditor, let preferred { return preferred }
        let picker = NSOpenPanel()
        picker.title = "Edit \(copy.entry.name)"
        picker.message = "Choose your preferred editor. Saving will upload changes to \(copy.remote) while this SFTP window is open."
        picker.prompt = "Edit and Sync"
        picker.allowedContentTypes = [.applicationBundle]
        picker.directoryURL = preferred?.deletingLastPathComponent() ?? URL(fileURLWithPath: "/Applications")
        if let preferred { picker.nameFieldStringValue = preferred.lastPathComponent }
        return picker.runModal() == .OK ? picker.url : nil
    }

    private func beginEditing(chooseEditor: Bool) {
        guard pending == 0, table.selectedRow >= 0 else { return }
        let copy = item(table.selectedRow)
        guard copy.entry.regular, let editor = editorURL(for: copy, chooseEditor: chooseEditor) else { return }
        if let editing = edits[copy.remote] {
            openEditor(editor, editing, copy.remote)
            return
        }
        perform("Opening \(copy.entry.name)…") { [self] session in
            try session.ensureEditable(copy.remote)
            let file = try workingCopy(copy.entry.name)
            do {
                try session.download(copy.entry, from: copy.remote, to: file)
                let editing = try RemoteEdit(file, checksum(file))
                try editing.watch { [weak self, weak editing] in
                    if let editing { self?.sync(editing, copy.remote) }
                }
                return { [self] in
                    edits[copy.remote] = editing
                    openEditor(editor, editing, copy.remote)
                }
            } catch {
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                throw error
            }
        }
    }

    private func openEditor(_ editor: URL, _ editing: RemoteEdit, _ remote: String) {
        NSWorkspace.shared.open([editing.file], withApplicationAt: editor, configuration: .init()) {
            [weak self] _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.showError(error.localizedDescription)
                    return
                }
                self.preferences.set(editor.path, forKey: "editor")
                if editing.paused {
                    editing.paused = false
                    self.sync(editing, remote)
                }
            }
        }
    }

    private func sync(_ editing: RemoteEdit, _ remote: String) {
        guard !editing.uploading, !editing.paused else { return }
        editing.uploading = true
        editing.changed = false
        let baseline = editing.baseline
        perform("Saving \(remote)…", completion: { [weak self] error in
            editing.uploading = false
            if error != nil {
                editing.paused = true
                NSWorkspace.shared.activateFileViewerSelecting([editing.file])
            } else if editing.changed {
                self?.sync(editing, remote)
            }
        }) { [self] session in
            // A save while uploading must not change the bytes of this upload.
            let snapshot = try workingCopy(editing.file.lastPathComponent)
            defer { try? FileManager.default.removeItem(at: snapshot.deletingLastPathComponent()) }
            do {
                try FileManager.default.copyItem(at: editing.file, to: snapshot)
                let info = try snapshot.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else {
                    throw Failure("The local working copy is no longer a regular file.")
                }
                let digest = try checksum(snapshot)
                guard digest != baseline else { return {} }
                try session.upload(snapshot, to: remote, editing: baseline)
                return { [self] in
                    editing.baseline = digest
                    refresh()
                }
            } catch {
                throw Failure("\(error.localizedDescription)\nSync paused. Your copy is at \(editing.file.path).")
            }
        }
    }
}
