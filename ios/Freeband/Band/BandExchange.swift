import Foundation

/// Ask the band, change something, ask again (docs/WATCH-FACES.md section 3).
///
/// BandLink runs one per session (`Purpose.exchange`) and does the Bluetooth and the waiting; this
/// only says what comes next, so it can be tested on the Mac. A feature gives it the question, the
/// change to make once the band has answered, how to read the band's yes or no, and what to do
/// with the report at the end.
///
/// Nothing is sent twice. After a change the band is asked again whatever it said to the change:
/// what counts is how things are then.
final class BandExchange: Equatable {
    /// What the band said to the change.
    enum Answer: Equatable {
        case accepted
        /// The status it gave, 0 when it said no without one.
        case refused(UInt64)
        /// An answer Freeband doesn't know how to read.
        case unclear
        /// No answer in time. The change may still have happened.
        case silent
    }

    /// Why the band's state couldn't be read.
    enum Trouble: Equatable {
        case silent
        case refused(UInt64)
        /// The session ended first: a lost connection or a stop.
        case interrupted
    }

    struct Report {
        /// The band's answer to the question.
        fileprivate(set) var before: PBMessage?
        /// The change went out.
        fileprivate(set) var sent = false
        /// What the band said to the change; nil when the session ended before that was known.
        fileprivate(set) var answer: Answer?
        /// The band's answer to the same question after the change.
        fileprivate(set) var after: PBMessage?
        fileprivate(set) var trouble: Trouble?
        /// The band left a question unanswered, but answered the check after it: the connection is fine,
        /// this band just doesn't answer that question.
        fileprivate(set) var connectionWorks = false
    }

    enum Step: Equatable {
        /// Send this and wait for its answer: `receive`, or `timedOut` when none comes.
        case send(Data)
        /// Wait this long, then call `resume`.
        case pause(TimeInterval)
        case finish
    }

    /// How long the band gets between its answer to a change and the next question.
    static let settling: TimeInterval = 1
    /// How long the band gets for the check after a silence.
    static let checkWait: TimeInterval = 5

    /// For the log.
    let label: String
    private let question: Data
    private let change: ((PBMessage) -> Data?)?
    private let otherReplies: Set<UInt64>
    private let changeWait: TimeInterval?
    private let check: Data?
    private let readAnswer: (PBMessage) -> Answer?
    /// What the log says about a message from the band; nil to log it whole.
    let summary: (PBMessage) -> [String]?
    private let onEnd: (Report) -> Void

    private enum Stage { case ready, asking, changing, pausing, askingAgain, checking, over }
    private var stage = Stage.ready
    private var closed = false
    /// The command whose answer is awaited.
    private var pending = Data()
    private(set) var report = Report()

    /// - Parameters:
    ///   - question: the command that asks for the state; its answer has the same type and subtype.
    ///   - change: from the state, the command that changes it; nil to change nothing after all.
    ///   - otherReplies: subtypes the reply to the change may have instead of the change's own.
    ///   - changeWait: for a change the band may not answer: how long to give it. Silence is then
    ///     no fault; the question asked again decides.
    ///   - check: a command every band answers, sent when the question got no answer. It tells a band that
    ///     doesn't answer this question from a dead connection, which is otherwise assumed and closed.
    ///   - answer: reads the reply to the change; nil when that message is not a reply.
    ///   - summary: the lines the log gets for a message it understands.
    ///   - onEnd: called once, when the session is over.
    init(_ label: String, question: Data, change: ((PBMessage) -> Data?)? = nil,
         otherReplies: Set<UInt64> = [], changeWait: TimeInterval? = nil, check: Data? = nil,
         answer: @escaping (PBMessage) -> Answer?, summary: @escaping (PBMessage) -> [String]?,
         onEnd: @escaping (Report) -> Void) {
        self.label = label
        self.question = question
        self.change = change
        self.otherReplies = otherReplies
        self.changeWait = changeWait
        self.check = check
        readAnswer = answer
        self.summary = summary
        self.onEnd = onEnd
    }

    static func == (a: BandExchange, b: BandExchange) -> Bool { a === b }

    /// Every command got its answer, so the connection can be used for something else.
    var answeredAll: Bool {
        guard stage == .over, report.answer != .silent || changeWait != nil else { return false }
        switch report.trouble {
        case nil, .refused?: return true
        case .silent?: return report.connectionWorks
        case .interrupted?: return false
        }
    }

    /// How long the answer awaited now may take, when not the usual time.
    var replyLimit: TimeInterval? {
        switch stage {
        case .changing: return changeWait
        case .checking: return Self.checkWait
        default: return nil
        }
    }

    func start() -> Step {
        stage = .asking
        return send(question)
    }

    /// It is about the same thing as the question.
    func isRelated(_ message: PBMessage) -> Bool {
        message.varints[1] == PBMessage(question)?.varints[1]
    }

    /// A command from the band. nil when it isn't the awaited answer.
    func receive(_ message: PBMessage) -> Step? {
        if stage == .checking {
            guard let expected = PBMessage(pending), message.varints[1] == expected.varints[1],
                  message.varints[2] ?? 0 == expected.varints[2] ?? 0 else { return nil }
            report.connectionWorks = true
            return finish()
        }
        guard isRelated(message), let expected = PBMessage(pending) else { return nil }
        let subtype = message.varints[2] ?? 0
        guard subtype == expected.varints[2] ?? 0 || stage == .changing && otherReplies.contains(subtype) else { return nil }
        switch stage {
        case .asking, .askingAgain:
            if let status = message.varints[100], status != 0 {
                report.trouble = .refused(status)
                return finish()
            }
            if stage == .askingAgain {
                report.after = message
                return finish()
            }
            report.before = message
            guard let command = change?(message) else { return finish() }
            stage = .changing
            report.sent = true
            return send(command)
        case .changing:
            guard let answer = readAnswer(message) else { return nil }
            report.answer = answer
            stage = .pausing
            return .pause(Self.settling)
        case .ready, .pausing, .checking, .over:
            return nil
        }
    }

    func timedOut() -> Step {
        switch stage {
        case .changing:
            report.answer = .silent
            return askAgain()
        case .asking, .askingAgain:
            report.trouble = .silent
            guard let check else { return finish() }
            stage = .checking
            return send(check)
        case .checking:
            return finish()
        case .ready, .pausing, .over:
            return .finish
        }
    }

    /// The pause is over.
    func resume() -> Step {
        stage == .pausing ? askAgain() : .finish
    }

    /// The session is over, with or without an end to the conversation.
    func close() {
        guard !closed else { return }
        closed = true
        if stage != .over {
            stage = .over
            report.trouble = .interrupted
        }
        onEnd(report)
    }

    private func askAgain() -> Step {
        stage = .askingAgain
        return send(question)
    }

    private func send(_ command: Data) -> Step {
        pending = command
        return .send(command)
    }

    private func finish() -> Step {
        stage = .over
        return .finish
    }
}
