import AppKit

// AppKit state lives on the main thread. The session queue only reads the
// cancellation token and publishes a throttled stream of per-file updates.
final class Transfer: NSObject {
    let title: String
    let work: (Session) throws -> Void
    let row = NSStackView()
    private let detail = NSTextField(labelWithString: "Queued")
    private let bar = NSProgressIndicator()
    private let action = NSButton(title: "Cancel", target: nil, action: nil)
    var token = Progress(totalUnitCount: 1)
    var retry: (() -> Void)?
    var finished = false

    init(_ title: String, work: @escaping (Session) throws -> Void) {
        self.title = title
        self.work = work
        super.init()
        let name = NSTextField(labelWithString: title)
        name.lineBreakMode = .byTruncatingMiddle
        name.toolTip = title
        detail.font = .systemFont(ofSize: 11)
        detail.lineBreakMode = .byTruncatingMiddle
        detail.textColor = .secondaryLabelColor
        bar.isIndeterminate = false
        bar.maxValue = 1
        bar.controlSize = .small
        let labels = NSStackView(views: [name, bar, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        for view in [name, bar, detail] {
            view.widthAnchor.constraint(equalToConstant: 390).isActive = true
        }
        action.target = self
        action.action = #selector(clicked)
        action.widthAnchor.constraint(equalToConstant: 84).isActive = true
        row.addArrangedSubview(labels)
        row.addArrangedSubview(action)
    }

    @objc private func clicked() {
        if finished {
            retry?()
        } else {
            token.cancel()
            action.isEnabled = false
            detail.stringValue = "Cancelling…"
        }
    }

    func start() {
        token = Progress(totalUnitCount: 1)
        finished = false
        action.title = "Cancel"
        action.isEnabled = true
        detail.stringValue = "Queued"
        detail.toolTip = nil
        bar.doubleValue = 0
    }

    func update(_ name: String, _ bytes: UInt64, _ total: UInt64?, _ elapsed: TimeInterval) {
        guard !finished, !token.isCancelled else { return }
        let rate = Double(bytes) / max(0.001, elapsed)
        func size(_ n: UInt64) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file)
        }
        var text = "\(name) · \(size(bytes)) · \(size(UInt64(min(rate, 1e15))))/s"
        if let total, total > 0 {
            bar.doubleValue = min(1, Double(bytes) / Double(total))
            if total > bytes, rate > 0 {
                let seconds = Double(total - bytes) / rate
                text += " · " + (seconds < 60 ? "\(Int(seconds.rounded(.up)))s" : String(format: "%.0f min", ceil(seconds / 60))) + " left"
            }
        }
        detail.stringValue = text
    }

    func finish(_ error: Error?, skipped: Bool) {
        finished = true
        if let error {
            detail.stringValue = token.isCancelled ? "Cancelled" : error.localizedDescription
            detail.toolTip = detail.stringValue
            action.title = "Retry"
            action.isEnabled = true
        } else {
            detail.stringValue = skipped ? "Finished with skipped items" : "Complete"
            bar.doubleValue = 1
            action.isEnabled = false
            action.title = "Done"
            retry = nil
        }
    }
}

final class Transfers: NSObject {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 235),
                                styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
    private final class List: NSStackView {
        override var isFlipped: Bool { true }
    }
    private let rows = List()
    private var jobs = [Transfer]()
    var busy: Bool { jobs.contains { !$0.finished } }

    override init() {
        super.init()
        panel.title = "SFTP Transfers"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.center()
        let scroll = NSScrollView(frame: panel.contentView!.bounds)
        scroll.hasVerticalScroller = true
        rows.orientation = .vertical
        rows.spacing = 14
        rows.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        rows.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = rows
        panel.contentView!.addSubview(scroll)
        rows.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor).isActive = true
        rows.topAnchor.constraint(equalTo: scroll.contentView.topAnchor).isActive = true
    }

    @objc func show() { panel.makeKeyAndOrderFront(nil) }

    func add(_ job: Transfer) {
        while jobs.count >= 40, let index = jobs.firstIndex(where: { $0.finished }) {
            jobs.remove(at: index).row.removeFromSuperview()
        }
        jobs.append(job)
        rows.insertArrangedSubview(job.row, at: 0)
        panel.orderFront(nil)
    }
}

extension Browser {
    func enqueue(_ title: String, completion: ((Error?) -> Void)? = nil,
                 work: @escaping (Session) throws -> Void) {
        let job = Transfer(title, work: work)
        transfers.add(job)
        job.retry = { [weak self, weak job] in
            if let job { self?.run(job, completion: nil) }
        }
        run(job, completion: completion)
    }

    private func run(_ job: Transfer, completion: ((Error?) -> Void)?) {
        job.start()
        let token = job.token
        perform(job.title, completion: { [weak self] error in
            job.finish(error, skipped: token.userInfo[.init("skipped")] != nil)
            completion?(error)
            guard let self else { return }
            if self.pending == 0 { self.refresh() }
        }, transfer: job) { session in
            session.cancellation = token
            session.progress = { name, bytes, total, elapsed in
                DispatchQueue.main.async { job.update(name, bytes, total, elapsed) }
            }
            defer {
                session.progress = nil
                session.cancellation = nil
            }
            try session.checkCancellation()
            try job.work(session)
            return {}
        }
    }
}
