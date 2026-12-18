import AppKit
import UniformTypeIdentifiers
import CryptoKit

signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.activate(ignoringOtherApps: true)

if ProcessInfo.processInfo.environment["SHELLHOPPER_ASKPASS"] == "1" {
    let alert = NSAlert()
    alert.messageText = "ShellHopper SFTP"
    alert.informativeText = CommandLine.arguments.last ?? ""
    let confirm = ProcessInfo.processInfo.environment["SSH_ASKPASS_PROMPT"] == "confirm"
        || alert.informativeText.contains("(yes/no")
    let answer = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
    if !confirm {
        alert.accessoryView = answer
        alert.window.initialFirstResponder = answer
    }
    alert.addButton(withTitle: confirm ? "Yes" : "Continue")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn else { exit(1) }
    print(confirm ? "yes" : answer.stringValue)
    exit(0)
}
guard CommandLine.arguments.count >= 4 else { exit(1) }

struct CopyItem {
    let entry: Entry
    let remote: String
}

final class FileTable: NSTableView {
    var preview: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", !event.isARepeat {
            preview?()
        } else {
            super.keyDown(with: event)
        }
    }

    var contextMenu: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        return contextMenu?(index)
    }
}

final class Browser: NSObject, NSWindowDelegate, NSTableViewDelegate, NSTableViewDataSource,
                     NSFilePromiseProviderDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 810, height: 510),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
    let table = FileTable()
    let location = NSTextField()
    let search = NSSearchField()
    let transfers = Transfers()
    var edits = [String: RemoteEdit]()
    let preferences = UserDefaults(suiteName: "com.nicholascheek.shellhopper.sftp")!
    let folderKey = "folder-" + Data(SHA256.hash(data: Data(CommandLine.arguments.dropFirst().joined(separator: "\0").utf8))).base64EncodedString()

    let status = NSTextField(labelWithString: "")
    let spinner = NSProgressIndicator()
    let queue = DispatchQueue(label: "ShellHopper.SFTP")
    var session: Session?
    var directory = "."
    var previous = [String]()
    var entries = [Entry]()
    var visible = [Entry]()
    var hidden = false
    var pending = 0
    var controls = [NSButton]()
    var uploadButton: NSButton!
    var downloadButton: NSButton!
    var backButton: NSButton!

    func button(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title)!
        let button = NSButton(image: icon, target: self, action: action)
        button.toolTip = title
        button.bezelStyle = .texturedRounded
        controls.append(button)
        return button
    }

    func show() {
        window.title = "\(CommandLine.arguments[1]) — SFTP"
        window.delegate = self
        window.minSize = NSSize(width: 740, height: 320)
        window.isReleasedWhenClosed = false
        location.placeholderString = "Go to folder"
        location.target = self
        location.action = #selector(go)
        location.setContentHuggingPriority(.defaultLow, for: .horizontal)
        location.cell?.isScrollable = true
        backButton = button("chevron.left", "Back", #selector(back))
        uploadButton = button("arrow.up.circle", "Upload files or folders", #selector(upload))
        downloadButton = button("arrow.down.circle", "Download selected items", #selector(download))
        search.placeholderString = "Filter files"
        search.target = self
        search.action = #selector(filter)
        search.sendsSearchStringImmediately = true
        search.widthAnchor.constraint(equalToConstant: 145).isActive = true
        let queueButton = NSButton(image: NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Transfers")!,
                                   target: transfers, action: #selector(Transfers.show))
        queueButton.bezelStyle = .texturedRounded
        queueButton.toolTip = "Transfers"
        let bar = NSStackView(views: [
            backButton!, button("arrow.up", "Enclosing folder", #selector(up)),
            button("house", "Home folder", #selector(home)), location,
            button("arrow.clockwise", "Refresh", #selector(refresh)),
            button("eye", "Toggle hidden files", #selector(toggleHidden)),
            uploadButton!, downloadButton!, queueButton, search
        ])
        for (title, width) in [("Name", 425), ("Date Modified", 210), ("Size", 120)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
            column.title = title
            column.width = CGFloat(width)
            column.minWidth = 90
            table.addTableColumn(column)
        }
        table.style = .inset
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(openRow)
        table.preview = { [weak self] in self?.quickLook() }
        table.contextMenu = { [weak self] row in self?.fileMenu(row) }
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [spinner, status])
        let root = window.contentView!
        for view in [bar, scroll, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            footer.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor),
            footer.heightAnchor.constraint(equalToConstant: 20)
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
        let socket = ProcessInfo.processInfo.environment["SHELLHOPPER_PANE_SOCKET"]
        let saved = preferences.string(forKey: folderKey)
        navigate(saved ?? ".", restoring: true, paneSocket: socket)
    }

    func windowWillClose(_ notification: Notification) {
        if directory != "." { preferences.set(directory, forKey: folderKey) }
        preferences.synchronize()
        NSApp.terminate(nil)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !edits.isEmpty {
            let warning = NSAlert()
            warning.messageText = "Stop syncing remote edits?"
            warning.informativeText = "Save your files and close them in the editor first. After this window closes, further changes won’t upload. Local copies will remain in the temporary folder."
            warning.addButton(withTitle: "Keep Editing")
            warning.addButton(withTitle: "Stop Syncing")
            guard warning.runModal() == .alertSecondButtonReturn else { return false }
        }
        if pending == 0 { return true }
        let alert = NSAlert()
        alert.messageText = "Stop the current operation?"
        alert.informativeText = "Interrupted transfers can leave partial copies."
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Stop and Close")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func updateControls() {
        for button in controls { button.isEnabled = pending == 0 }
        uploadButton.isEnabled = (pending == 0 || transfers.busy) && directory != "."
        location.isEnabled = pending == 0
        backButton.isEnabled = pending == 0 && !previous.isEmpty
        downloadButton.isEnabled = (pending == 0 || transfers.busy) && table.numberOfSelectedRows > 0
        if pending == 0 {
            spinner.stopAnimation(nil)
            let selected = table.selectedRowIndexes.map { visible[$0] }
            var stats = [listingStats]
            if !edits.isEmpty {
                let active = edits.values.filter { !$0.paused }.count
                if active > 0 { stats.append("Syncing \(active) edits") }
                if active < edits.count { stats.append("Sync paused") }
            }
            if !selected.isEmpty {
                var summary = "\(selected.count) selected"
                if selected.allSatisfy({ $0.regular }), let size = fileSize(selected) {
                    summary += " (\(size))"
                }
                stats.append(summary)
            }
            status.stringValue = stats.joined(separator: "    •    ")
        }
    }

    // Called from the serial transfer queue. Only the dialog runs on the main thread.
    private static func confirmCopy(_ destination: String, conflict: CopyConflict) -> Bool {
        DispatchQueue.main.sync {
            let alert = NSAlert()
            let name = (destination as NSString).lastPathComponent
            if conflict == .unsupportedReplacement {
                alert.messageText = "Skipping “\(name)”"
                alert.informativeText = "The server doesn’t support safe replacement. To keep both files, rename the upload and try again.\n\n\(destination)"
                alert.addButton(withTitle: "Continue")
                alert.runModal()
                return false
            }
            let folder = conflict == .folder
            alert.messageText = folder ? "Merge “\(name)” with the existing folder?" : "Replace “\(name)”?"
            let detail = folder
                ? "Matching subfolders will merge too. You’ll be asked before replacing each file."
                : "Replacing this file will overwrite its current contents."
            alert.informativeText = "\(detail)\n\nDestination\n\(destination)"
            alert.addButton(withTitle: "Skip")
            alert.addButton(withTitle: folder ? "Merge" : "Replace").hasDestructiveAction = !folder
            return alert.runModal() == .alertSecondButtonReturn
        }
    }

    func perform(_ label: String, completion: ((Error?) -> Void)? = nil,
                 transfer: Transfer? = nil, work: @escaping (Session) throws -> (() -> Void)) {
        pending += 1
        updateControls()
        spinner.startAnimation(nil)
        status.stringValue = label
        queue.async { [self] in
            do {
                if transfer?.token.isCancelled == true { throw CocoaError(.userCancelled) }
                if session == nil {
                    session = try Session(Array(CommandLine.arguments.dropFirst(2)))
                    session?.confirm = Browser.confirmCopy
                }
                let finish = try work(session!)
                DispatchQueue.main.async { [self] in
                    pending -= 1
                    finish()
                    updateControls()
                    completion?(nil)
                }
            } catch {
                if (error as? CocoaError)?.code != .userCancelled { session = nil }
                DispatchQueue.main.async { [self] in
                    pending -= 1
                    location.stringValue = directory
                    updateControls()
                    completion?(error)
                    if transfer != nil { return }
                    let alert = NSAlert()
                    alert.messageText = label
                    alert.informativeText = error.localizedDescription
                    alert.beginSheetModal(for: window)
                }
            }
        }
    }

    func navigate(_ target: String, returning: Bool = false, restoring: Bool = false, paneSocket: String? = nil) {
        guard pending == 0 else { return }
        let label = paneSocket == nil ? "Opening \(target)…" : "Opening terminal folder…"
        perform(label) { [self] session in
            let panePath = paneSocket.flatMap(Session.paneDirectory)
            let resolved: String
            let files: [Entry]
            let fallback: Bool
            do {
                let path = try session.resolve(panePath ?? target)
                files = try session.list(path)
                resolved = path
                fallback = paneSocket != nil && panePath == nil
            } catch where restoring {
                resolved = try session.resolve(".")
                files = try session.list(resolved)
                fallback = paneSocket != nil
            }
            return { [self] in
                if returning { _ = previous.popLast() }
                else if directory != "." && directory != resolved { previous.append(directory) }
                if directory != resolved { search.stringValue = "" }
                directory = resolved
                preferences.set(resolved, forKey: folderKey)
                location.stringValue = resolved
                entries = files
                display()
                table.enclosingScrollView?.contentView.scroll(to: .zero)
                if fallback {
                    showError("The terminal folder was unavailable. SFTP opened \(resolved) instead.")
                }
            }
        }
    }

    private var listingStats = ""

    private func fileSize(_ files: [Entry]) -> String? {
        var total: Int64 = 0
        for file in files {
            guard let size = file.size, size <= UInt64(Int64.max - total) else { return nil }
            total += Int64(size)
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    func display() {
        table.deselectAll(nil)
        let query = search.stringValue
        visible = entries.filter {
            (hidden || !$0.name.hasPrefix(".")) && (query.isEmpty || $0.name.localizedStandardContains(query))
        }
        let folders = visible.filter { $0.folder }.count
        let files = visible.filter { $0.regular }
        let others = visible.count - folders - files.count
        var stats = [folders == 1 ? "1 folder" : "\(folders) folders",
                     files.count == 1 ? "1 file" : "\(files.count) files"]
        if others > 0 { stats.append("\(others) other") }
        if !files.isEmpty, let size = fileSize(files) { stats.append("\(size) in files") }
        listingStats = stats.joined(separator: "    •    ")
        table.reloadData()
        updateControls()
    }

    @objc func filter() { display() }
    @objc func findFiles() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(search)
        search.selectText(nil)
    }
    @objc func back() { if let last = previous.last { navigate(last, returning: true) } }
    @objc func up() { navigate(child(directory, "..")) }
    @objc func home() { navigate(".") }
    @objc func refresh() { navigate(directory) }
    @objc func toggleHidden() { hidden.toggle(); display() }
    @objc func go() {
        let value = location.stringValue
        if value == "~" || value == "~/" { home() }
        else if value.hasPrefix("~/") { navigate(String(value.dropFirst(2))) }
        else if !value.isEmpty { navigate(value.hasPrefix("/") ? value : child(directory, value)) }
    }
    @objc func openRow() {
        guard table.clickedRow >= 0, pending == 0 else { return }
        let entry = visible[table.clickedRow]
        if entry.folder || entry.link { navigate(child(directory, entry.name)) }
        else { download() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }
    func tableViewSelectionDidChange(_ notification: Notification) { updateControls() }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = visible[row]
        switch column?.identifier.rawValue {
        case "Name":
            let type = UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
            let icon = NSImageView(image: NSWorkspace.shared.icon(for: item.folder ? .folder : type))
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let name = NSTextField(labelWithString: item.name + (item.link ? " ↗" : ""))
            name.lineBreakMode = .byTruncatingMiddle
            let stack = NSStackView(views: [icon, name])
            stack.distribution = .gravityAreas
            return stack
        case "Size":
            let size = item.regular ? item.size : nil
            return NSTextField(labelWithString: size.map {
                ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .file)
            } ?? "—")
        default:
            return NSTextField(labelWithString: item.modified?.formatted(date: .abbreviated, time: .shortened) ?? "—")
        }
    }

    private func fileMenu(_ row: Int) -> NSMenu? {
        guard pending == 0, directory != "." else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "New Folder…", action: #selector(editName(_:)), keyEquivalent: "").target = self
        let terminal = menu.addItem(withTitle: "Open Terminal Here", action: #selector(openTerminal(_:)), keyEquivalent: "")
        terminal.target = self
        terminal.representedObject = directory
        if visible.indices.contains(row) {
            let entry = visible[row]
            if entry.folder { terminal.representedObject = child(directory, entry.name) }
            if entry.regular {
                menu.addItem(.separator())
                menu.addItem(withTitle: "Quick Look", action: #selector(quickLook), keyEquivalent: "").target = self
                menu.addItem(withTitle: "Edit", action: #selector(editRemote), keyEquivalent: "").target = self
                menu.addItem(withTitle: "Edit With…", action: #selector(editRemoteWith), keyEquivalent: "").target = self
            }
            if entry.folder || entry.regular {
                menu.addItem(withTitle: "Permissions…", action: #selector(permissions), keyEquivalent: "").target = self
            }
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            menu.addItem(.separator())
            let rename = menu.addItem(withTitle: "Rename…", action: #selector(editName(_:)), keyEquivalent: "")
            rename.target = self
            rename.representedObject = visible[row]
            let delete = menu.addItem(withTitle: "Delete…", action: #selector(deleteItem(_:)), keyEquivalent: "")
            delete.target = self
            delete.representedObject = visible[row]
        } else {
            table.deselectAll(nil)
        }
        return menu
    }

    @objc private func openTerminal(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String,
              path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil else {
            showError("This folder name cannot be sent to a terminal.")
            return
        }
        do {
            try FileHandle.standardOutput.write(contentsOf: Data("terminal:\(path)\n".utf8))
        } catch { showError("Reopen SFTP from ShellHopper to open a new tab.") }
    }

    func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }

    @objc private func permissions() {
        guard pending == 0, table.selectedRow >= 0 else { return }
        let copy = item(table.selectedRow)
        let alert = NSAlert()
        alert.messageText = "Permissions for “\(copy.entry.name)”"
        alert.informativeText = "Enter three octal digits for owner, group and others. Read = 4, write = 2, execute = 1."
        let mode = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        mode.stringValue = String(format: "%03o", copy.entry.mode & 0o777)
        alert.accessoryView = mode
        alert.window.initialFirstResponder = mode
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard mode.stringValue.utf8.count == 3, mode.stringValue.utf8.allSatisfy({ (48...55).contains($0) }),
              let bits = UInt32(mode.stringValue, radix: 8) else {
            showError("Use three digits from 0 to 7, such as 644 or 755.")
            return
        }
        perform("Changing permissions…") { [self] session in
            try session.changeMode(copy, bits)
            return { [self] in refresh() }
        }
    }

    @objc private func editName(_ sender: NSMenuItem) {
        guard pending == 0 else { return }
        let entry = sender.representedObject as? Entry
        let parent = directory
        let alert = NSAlert()
        alert.messageText = entry.map { "Rename “\($0.name)”" } ?? "New Folder"
        alert.informativeText = parent
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.stringValue = entry?.name ?? "untitled folder"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: entry == nil ? "Create" : "Rename")
        alert.addButton(withTitle: "Cancel")
        field.selectText(nil)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue
        if let entry, entry.name.utf8.elementsEqual(name.utf8) { return }
        perform(entry == nil ? "Creating folder…" : "Renaming item…") { [self] session in
            if let entry {
                try session.renameItem(in: parent, entry: entry, to: name)
            } else {
                try session.createFolder(in: parent, name: name)
            }
            return { [self] in refresh() }
        }
    }

    @objc private func deleteItem(_ sender: NSMenuItem) {
        guard pending == 0, let entry = sender.representedObject as? Entry else { return }
        let parent = directory
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Permanently delete “\(entry.name)”?"
        let scope = entry.folder ? "This deletes the folder and all its contents, including hidden files." :
            "This deletes the item from the server."
        alert.informativeText = "\(scope) This can’t be undone.\n\n\(window.title)\n\(child(parent, entry.name))"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        // A failed recursive delete may already have removed some children.
        perform("Deleting \(entry.name)…", completion: { [weak self] _ in self?.refresh() }) { session in
            try session.deleteItem(in: parent, entry: entry)
            return {}
        }
    }

    @objc func upload() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { uploadURLs(panel.urls) }
    }

    func uploadURLs(_ urls: [URL]) {
        let destination = directory
        for url in urls {
            let target = child(destination, url.lastPathComponent)
            enqueue("Upload · \(target)") { try $0.upload(url, to: target) }
        }
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard pending == 0 || transfers.busy, directory != ".", info.draggingSourceOperationMask.contains(.copy) else { return [] }
        table.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation operation: NSTableView.DropOperation) -> Bool {
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        uploadURLs(urls)
        return true
    }

    func item(_ row: Int) -> CopyItem {
        let entry = visible[row]
        return CopyItem(entry: entry, remote: child(directory, entry.name))
    }

    @objc func download() {
        let items = table.selectedRowIndexes.map(item)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Download Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        for copy in items {
            let target = folder.appendingPathComponent(copy.entry.name)
            enqueue("Download · \(copy.remote)") { try $0.download(copy.entry, from: copy.remote, to: target) }
        }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard pending == 0 || transfers.busy else { return nil }
        let copy = item(row)
        let type = UTType(filenameExtension: (copy.entry.name as NSString).pathExtension) ?? .data
        let provider = NSFilePromiseProvider(fileType: copy.entry.folder ? UTType.folder.identifier : type.identifier,
                                             delegate: self)
        provider.userInfo = copy
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
        (provider.userInfo as! CopyItem).entry.name
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { .main }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        let copy = provider.userInfo as! CopyItem
        enqueue("Download · \(copy.remote)", completion: completionHandler) { session in
            try session.download(copy.entry, from: copy.remote, to: url)
        }
    }
}

let menu = NSMenu()
let applicationMenu = NSMenu()
menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = applicationMenu
applicationMenu.addItem(withTitle: "Close SFTP Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
let edit = NSMenu(title: "Edit")
menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
app.mainMenu = menu

let browser = Browser()
edit.addItem(withTitle: "Find", action: #selector(Browser.findFiles), keyEquivalent: "f").target = browser
browser.show()
app.run()
