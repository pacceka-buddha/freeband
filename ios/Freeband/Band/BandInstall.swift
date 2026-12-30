import Foundation

/// Asks the band what is installed, sends a file it has agreed to take, waits for its verdict and
/// asks again (docs/BAND-APPS.md section 3). Apps and watch faces: `Rules` says what differs.
///
/// BandLink runs one per session (`Purpose.install`) and does the Bluetooth and the waiting; this
/// only says what comes next. It judges nothing: `onEnd` gets what the band said.
final class BandInstall: BandTransfer, Equatable {
    /// What the band said about the install.
    enum Verdict: Equatable {
        case installed
        case failed(UInt64)
    }

    struct Rules {
        /// For the log.
        let label: String
        /// 64 for apps, 16 for watch faces.
        let fileType: UInt8
        let file: Data
        /// Asks what is installed; the answer has the same type and subtype.
        let list: Data
        /// From the first list: false to send nothing after all.
        let proceed: (PBMessage) -> Bool
        /// Asks whether the file may come; the reply has the same type and subtype.
        let prepare: Data
        /// From that reply: the status (0 to go on) and the part size it names, 0 when it names
        /// none. nil when it can't be read.
        let readPrepare: (PBMessage) -> (status: UInt64, slice: UInt64)?
        /// The verdict's subtype, under the prepare command's type.
        let resultSubtype: UInt64
        /// nil: not about this file, or not readable.
        let readResult: (PBMessage) -> Verdict?
        /// What the log says about a message from the band; nil to log it whole.
        let summary: (PBMessage) -> [String]?
    }

    /// What came of an install.
    enum Result: Equatable {
        /// The band's list has it.
        case installed
        /// The band said so, but its list couldn't be read.
        case reportedUnread
        /// The band said so, but its list doesn't have it.
        case reportedMissing
        /// The band said the install failed, with this code.
        case failed(UInt64)
        /// The file went out, and nothing says whether it was installed.
        case unknown
        /// It ended before the band could have installed it.
        case stopped(Stop)
    }

    enum Stage: Equatable { case listing, preparing, negotiating, uploading, confirming, listingAgain, over }

    /// Why it ended before the last step.
    enum Stop: Equatable {
        /// No answer in time.
        case silent(Stage)
        /// A status (field 100) other than 0.
        case refused(Stage, UInt64)
        /// The status it gave to the prepare command or the upload request.
        case declined(UInt64)
        case unreadable(Stage)
        case wrongFile, partlyThere, badSlice
        /// The band paused or cancelled the upload, or reported an error.
        case cancelled(UInt64)
        /// No acknowledgement after three tries.
        case stalled
        /// The session ended first: a lost connection or a stop.
        case interrupted(Stage)
        /// `Rules.proceed` said no.
        case notWanted
    }

    struct Report {
        /// The band's list before and after.
        fileprivate(set) var before: PBMessage?
        fileprivate(set) var after: PBMessage?
        fileprivate(set) var verdict: Verdict?
        /// The last part went out: the band may have the whole file.
        fileprivate(set) var allSent = false
        fileprivate(set) var stop: Stop?
    }

    /// "Installed" only from the band's own list, or its own word: never because the file went out.
    /// `listed`: whether the list read afterwards has it; nil when that list couldn't be read.
    /// `appeared`: whether that list shows something the list from before didn't.
    static func result(_ report: Report, listed: Bool?, appeared: Bool) -> Result {
        if case .failed(let code)? = report.verdict { return .failed(code) }
        switch report.stop {
        case .cancelled?, .stalled?: return .stopped(report.stop!)
        case let stop?: if !report.allSent { return .stopped(stop) }
        case nil: break
        }
        if report.verdict == .installed {
            guard let listed else { return .reportedUnread }
            return listed ? .installed : .reportedMissing
        }
        // No verdict: the list counts only when it shows something that wasn't there before.
        return appeared ? .installed : .unknown
    }

    private let rules: Rules
    private(set) var stage = Stage.listing
    private(set) var revision = 0
    private(set) var report = Report()
    private var upload: FileUpload?
    private var closed = false
    private let onProgress: (Stage, Int) -> Void
    private let onEnd: (Report) -> Void

    /// `onProgress`: the stage and the share of the file the band has, in percent.
    /// `onEnd`: called once, when the session is over.
    init(_ rules: Rules, onProgress: @escaping (Stage, Int) -> Void = { _, _ in },
         onEnd: @escaping (Report) -> Void) {
        self.rules = rules
        self.onProgress = onProgress
        self.onEnd = onEnd
    }

    static func == (a: BandInstall, b: BandInstall) -> Bool { a === b }

    var label: String { rules.label }
    var summary: (PBMessage) -> [String]? { rules.summary }
    var slice: Int { upload?.slice ?? 0 }
    var total: Int { upload?.total ?? 0 }
    var confirmed: Int { upload?.confirmed ?? 0 }
    var resumed: Int { upload?.resumed ?? 0 }

    /// The first command.
    func start() -> Data {
        report = Report()
        onProgress(stage, 0)
        return rules.list
    }

    /// The session is over, with or without an end to the conversation.
    func close() {
        guard !closed else { return }
        closed = true
        if stage != .over { end(.interrupted(stage)) }
        upload = nil
        onEnd(report)
    }

    private func move(_ next: Stage) {
        stage = next
        revision += 1
        onProgress(next, upload?.percent ?? 0)
    }

    private func end(_ stop: Stop?) {
        guard stage != .over else { return }
        report.stop = stop
        move(.over)
    }

    private func matches(_ message: PBMessage, _ command: Data) -> Bool {
        let command = PBMessage(command)
        return message.varints[1] == command?.varints[1]
            && message.varints[2] ?? 0 == command?.varints[2] ?? 0
    }

    // MARK: BandTransfer

    var isOver: Bool { stage == .over }
    var isUploading: Bool { stage == .uploading }
    var hasParts: Bool { total > 0 }

    var patience: TimeInterval {
        switch stage {
        case .listing, .listingAgain, .over: 10
        case .preparing, .negotiating: 30
        case .uploading: 6
        case .confirming: 120
        }
    }

    func handles(_ message: PBMessage) -> Bool {
        let type = message.varints[1]
        return type == PBMessage(rules.prepare)?.varints[1] || type == FileUpload.type
    }

    func accept(_ message: PBMessage) -> Data? {
        guard stage != .over else { return nil }
        if let op = upload?.interruption(message) {
            end(.cancelled(op))
            return nil
        }
        let status = message.varints[100] ?? 0
        switch stage {
        case .listing:
            guard matches(message, rules.list) else { return nil }
            guard status == 0 else { end(.refused(stage, status)); return nil }
            report.before = message
            guard rules.proceed(message) else { end(.notWanted); return nil }
            move(.preparing)
            return rules.prepare
        case .preparing:
            guard matches(message, rules.prepare) else { return nil }
            guard status == 0 else { end(.refused(stage, status)); return nil }
            guard let reply = rules.readPrepare(message) else { end(.unreadable(stage)); return nil }
            guard reply.status == 0 else { end(.declined(reply.status)); return nil }
            let upload = FileUpload(type: rules.fileType, file: rules.file, resumes: true)
            self.upload = upload
            hint = reply.slice
            move(.negotiating)
            return upload.request
        case .negotiating:
            guard message.varints[1] == FileUpload.type, message.varints[2] ?? 0 == 0, var upload else { return nil }
            guard status == 0 else { end(.refused(stage, status)); return nil }
            switch upload.begin(message, hint: hint) {
            case .ready:
                self.upload = upload
                move(.uploading)
            case .unreadable: end(.unreadable(stage))
            case .refused(let code): end(.declined(code))
            case .wrongFile: end(.wrongFile)
            case .partlyThere: end(.partlyThere)
            case .badSlice: end(.badSlice)
            }
            return nil
        case .uploading, .confirming:
            guard message.varints[1] == PBMessage(rules.prepare)?.varints[1],
                  message.varints[2] ?? 0 == rules.resultSubtype,
                  let verdict = rules.readResult(message) else { return nil }
            // A success before the last part is out is not about this upload.
            if verdict == .installed, !report.allSent { return nil }
            report.verdict = verdict
            move(.listingAgain)
            return rules.list
        case .listingAgain:
            guard matches(message, rules.list) else { return nil }
            guard status == 0 else { end(.refused(stage, status)); return nil }
            report.after = message
            end(nil)
            return nil
        case .over:
            return nil
        }
    }

    private var hint: UInt64 = 0

    func next(seq: UInt8) -> Data? {
        guard stage == .uploading, var upload, let payload = upload.next(seq: seq) else { return nil }
        self.upload = upload
        report.allSent = upload.allSent
        return payload
    }

    func acknowledge(_ seq: UInt8) {
        guard stage == .uploading, var upload, upload.acknowledge(seq) else { return }
        self.upload = upload
        move(upload.complete ? .confirming : .uploading)
    }

    func retry(from seq: UInt8?) -> [UInt8] {
        guard stage == .uploading, var upload else { return [] }
        let again = upload.retry(from: seq)
        self.upload = upload
        guard let again else { end(.stalled); return [] }
        if !again.isEmpty { revision += 1 }
        return again
    }

    func timedOut() -> Data? {
        switch stage {
        case .confirming:
            // No verdict: the list may still tell.
            move(.listingAgain)
            return rules.list
        case .uploading:
            end(.stalled)
        case .listing, .preparing, .negotiating, .listingAgain:
            end(.silent(stage))
        case .over:
            break
        }
        return nil
    }
}
