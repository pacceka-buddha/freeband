import Foundation

/// The quick apps on the band: Command{20}, payload in field 22. Messages and rules:
/// docs/BAND-APPS.md.
enum MiApps {
    static let type: UInt64 = 20
    /// The upload's type for an app.
    static let fileType: UInt8 = 64
    /// How long a removal or a launch is given to be answered; the band may not answer at all.
    static let replyWait: TimeInterval = 3

    struct App: Equatable, Identifiable {
        let package: String
        /// Goes back to the band exactly as it came.
        let fingerprint: Data
        let version: UInt64
        /// False only when the band says so.
        let canRemove: Bool
        let name: String

        var id: String { package }
    }

    enum Change: Equatable {
        case remove(App), open(App)

        var app: App {
            switch self { case .remove(let app), .open(let app): return app }
        }
    }

    /// Why a change must not be sent.
    enum Obstacle: Equatable {
        /// The band no longer lists the app.
        case gone
        case notRemovable
        /// The band's list couldn't be read.
        case unreadable
    }

    enum Result: Equatable {
        /// The list was read, or the band's list no longer has the removed app.
        case done
        /// The band said the app is running.
        case opened
        /// The band was asked to open it; whether it did, it didn't say.
        case askedToOpen
        case openRefused
        /// The list still has the app.
        case stillThere(BandExchange.Answer)
        /// The change went out, but what came of it couldn't be read.
        case unknown
        /// Nothing went out.
        case notSent(Obstacle)
        case failed(BandExchange.Trouble)
    }

    /// What came of an install.
    enum InstallResult: Equatable {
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
        case stopped(BandInstall.Stop)
    }

    // MARK: commands

    static let listCommand = command(0)

    /// 20/1: may this app be installed?
    static func installCommand(_ file: RpkFile) -> Data {
        var info = PBWriter()
        info.string(1, file.package)
        info.varint(2, UInt64(file.versionCode))
        info.varint(3, UInt64(file.data.count))
        return command(1, field: 2, info)
    }

    static func removeCommand(_ app: App) -> Data { command(3, field: 5, reference(app)) }

    static func openCommand(_ app: App) -> Data {
        var launch = PBWriter()
        launch.message(1, reference(app))
        launch.string(2, app.package)
        return command(4, field: 6, launch)
    }

    private static func reference(_ app: App) -> PBWriter {
        var reference = PBWriter()
        reference.string(1, app.package)
        reference.bytes(2, app.fingerprint)
        return reference
    }

    private static func command(_ subtype: UInt64, field: Int = 0, _ inner: PBWriter? = nil) -> Data {
        var command = PBWriter()
        command.varint(1, type)
        command.varint(2, subtype)
        if let inner {
            var payload = PBWriter()
            payload.message(field, inner)
            command.message(22, payload)
        }
        return command.data
    }

    // MARK: answers

    /// The apps in the band's list, in its order. nil when it isn't a list, or when an app in it
    /// couldn't be told apart from the others.
    static func list(_ message: PBMessage) -> [App]? {
        guard let payload = message.blobs[22], let outer = PBFields(payload) else { return nil }
        // A list without apps may be left out altogether.
        if outer.fields.isEmpty { return [] }
        guard let body = message.message(22)?.blobs[1], let fields = PBFields(body)?.fields else { return nil }
        var apps: [App] = []
        for field in fields {
            guard field.number == 1, field.wire == 2, let entry = PBMessage(field.bytes),
                  let package = entry.blobs[1].flatMap({ String(data: $0, encoding: .utf8) }), !package.isEmpty,
                  !apps.contains(where: { $0.package == package }) else { return nil }
            apps.append(App(package: package, fingerprint: entry.blobs[2] ?? Data(), version: entry.varints[3] ?? 0,
                            canRemove: entry.varints[4] != 0,
                            name: entry.blobs[5].map { String(decoding: $0, as: UTF8.self) } ?? ""))
        }
        return apps
    }

    /// The reply to 20/1: field 22.3 {status 1, part size 2}.
    static func prepareReply(_ message: PBMessage) -> (status: UInt64, slice: UInt64)? {
        guard let reply = message.message(22)?.message(3), let status = reply.varints[1] else { return nil }
        return (status, reply.varints[2] ?? 0)
    }

    /// 20/2: field 22.4 {code 1, package 2 or app 3}. nil when it is about another app.
    static func verdict(_ message: PBMessage, for package: String) -> BandInstall.Verdict? {
        guard let result = message.message(22)?.message(4), let code = result.varints[1] else { return nil }
        let named = result.blobs[2] ?? result.message(3)?.blobs[1]
        if let named, named != Data(package.utf8) { return nil }
        return code == 0 ? .installed : .failed(code)
    }

    /// The list for the log: a line per app. The fingerprint only by its length.
    static func summary(_ message: PBMessage) -> [String]? {
        guard message.varints[1] == type, message.varints[2] ?? 0 == 0, let apps = list(message) else { return nil }
        return ["\(apps.count) app(s)"] + apps.map {
            "  \($0.package) \"\($0.name)\" version \($0.version), fingerprint \($0.fingerprint.count) bytes, removable \($0.canRemove ? 1 : 0)"
        }
    }

    // MARK: listing, opening, removing

    static func obstacle(to change: Change, in apps: [App]) -> Obstacle? {
        guard let app = apps.first(where: { $0.package == change.app.package }) else { return .gone }
        if case .remove = change, !app.canRemove { return .notRemovable }
        return nil
    }

    /// The band's reply to a removal or a launch. nil when the message isn't about it.
    static func answer(_ message: PBMessage, to change: Change) -> BandExchange.Answer? {
        if let status = message.varints[100], status != 0 { return .refused(status) }
        // 20/6 names the app that started.
        if message.varints[2] == 6 {
            guard message.message(22)?.message(5)?.blobs[1] == Data(change.app.package.utf8) else { return nil }
            return .accepted
        }
        return .unclear
    }

    /// Reads the list, and with a change makes it and reads the list again. `onEnd` gets the band's
    /// latest list (nil when it couldn't be read) and what became of the change.
    static func exchange(_ change: Change?, onEnd: @escaping ([App]?, Result) -> Void) -> BandExchange {
        var otherReplies: Set<UInt64> = []
        if case .open? = change { otherReplies = [6] }
        return BandExchange("apps", question: listCommand, change: { message in
            // The fingerprint from the list just read, not the one on the screen.
            guard let change, let apps = list(message), obstacle(to: change, in: apps) == nil,
                  let app = apps.first(where: { $0.package == change.app.package }) else { return nil }
            if case .open = change { return openCommand(app) }
            return removeCommand(app)
        }, otherReplies: otherReplies, changeWait: replyWait, answer: { message in
            change.flatMap { answer(message, to: $0) }
        }, summary: summary) { report in
            let latest = report.after.flatMap(list) ?? (report.sent ? nil : report.before.flatMap(list))
            onEnd(latest, result(of: change, report))
        }
    }

    static func result(of change: Change?, _ report: BandExchange.Report) -> Result {
        guard report.sent, let change else {
            if let trouble = report.trouble { return .failed(trouble) }
            guard let apps = report.before.flatMap(list) else { return .notSent(.unreadable) }
            guard let change, let obstacle = obstacle(to: change, in: apps) else { return .done }
            return .notSent(obstacle)
        }
        switch change {
        case .open:
            switch report.answer {
            case .accepted?: return .opened
            case .refused?: return .openRefused
            case .silent?, .unclear?: return .askedToOpen
            case nil: return .unknown
            }
        case .remove(let app):
            guard let apps = report.after.flatMap(list) else { return .unknown }
            return apps.contains { $0.package == app.package } ? .stillThere(report.answer ?? .silent) : .done
        }
    }

    // MARK: installing

    /// Lists the apps, installs the file and lists them again. `onEnd` gets the band's latest list
    /// (nil when it couldn't be read) and what became of the install.
    static func install(_ file: RpkFile, onProgress: @escaping (BandInstall.Stage, Int) -> Void = { _, _ in },
                        onEnd: @escaping ([App]?, InstallResult) -> Void) -> BandInstall {
        let rules = BandInstall.Rules(
            label: "install app", fileType: fileType, file: file.data, list: listCommand,
            proceed: { list($0) != nil }, prepare: installCommand(file), readPrepare: prepareReply,
            resultSubtype: 2, readResult: { verdict($0, for: file.package) }, summary: summary)
        return BandInstall(rules, onProgress: onProgress) { report in
            let latest = report.after.flatMap(list) ?? (report.allSent ? nil : report.before.flatMap(list))
            onEnd(latest, installResult(of: file.package, report))
        }
    }

    /// "Installed" only from the band's own list, or its own word: never because the file went out.
    static func installResult(of package: String, _ report: BandInstall.Report) -> InstallResult {
        if case .failed(let code)? = report.verdict { return .failed(code) }
        switch report.stop {
        case .cancelled?, .stalled?: return .stopped(report.stop!)
        case let stop?: if !report.allSent { return .stopped(stop) }
        case nil: break
        }
        let after = report.after.flatMap(list)
        let now = after?.first { $0.package == package }
        if report.verdict == .installed {
            if after == nil { return .reportedUnread }
            return now == nil ? .reportedMissing : .installed
        }
        // No verdict: the list counts only when it shows something that wasn't there before.
        guard let now, let before = report.before.flatMap(list),
              !before.contains(where: { $0.package == package && $0.version == now.version }) else { return .unknown }
        return .installed
    }
}
