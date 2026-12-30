import Foundation

/// The watch faces on the band: Command{4, 0 list / 1 show / 2 delete / 4 may this come / 5 what
/// came of it}, payload in field 6.
/// Messages and rules: docs/WATCH-FACES.md.
enum MiWatchFaces {
    struct Face: Equatable, Identifiable {
        /// Digits as text; goes back to the band exactly as it came.
        let id: String
        let name: String
        /// The band shows this face now.
        var isCurrent: Bool
        /// False for the faces built into the band.
        let canDelete: Bool
    }

    enum Change: Equatable {
        case show(Face), delete(Face)

        var face: Face {
            switch self { case .show(let face), .delete(let face): return face }
        }
    }

    /// Why a change must not be sent.
    enum Obstacle: Equatable {
        /// The band no longer lists the face.
        case gone
        /// The band shows the face now: it can't be deleted, and needs no switch.
        case current
        case builtIn
        /// The band's list couldn't be read.
        case unreadable
    }

    enum Result: Equatable {
        /// The band's own list shows the change.
        case done
        /// The list was read again and doesn't show it.
        case unchanged(BandExchange.Answer)
        /// The change went out, but the list couldn't be read afterwards.
        case unknown(BandExchange.Answer?)
        /// Nothing went out.
        case notSent(Obstacle)
        case failed(BandExchange.Trouble)
    }

    typealias InstallResult = BandInstall.Result

    /// The upload's type for a face.
    static let fileType: UInt8 = 16

    // MARK: commands

    static let listCommand = command(0)
    static func showCommand(_ id: String) -> Data { command(1, id) }
    static func deleteCommand(_ id: String) -> Data { command(2, id) }

    /// 4/4: may this face be installed?
    static func installCommand(_ file: WatchFaceFile) -> Data {
        var info = PBWriter()
        info.string(1, file.id)
        info.varint(2, UInt64(file.data.count))
        info.varint(3, UInt64(file.version))
        var payload = PBWriter()
        payload.message(6, info)
        var command = PBWriter()
        command.varint(1, 4)
        command.varint(2, 4)
        command.message(6, payload)
        return command.data
    }

    private static func command(_ subtype: UInt64, _ id: String? = nil) -> Data {
        var command = PBWriter()
        command.varint(1, 4)
        command.varint(2, subtype)
        if let id {
            var face = PBWriter()
            face.string(2, id)
            command.message(6, face)
        }
        return command.data
    }

    // MARK: answers

    /// The faces in the band's list, in its order. nil when it isn't a list, or when a face in it
    /// couldn't be told apart from the others.
    static func list(_ message: PBMessage) -> [Face]? {
        guard let entries = items(message) else { return nil }
        var faces: [Face] = []
        for entry in entries {
            guard let id = entry.bytes(1).flatMap({ String(data: $0, encoding: .utf8) }), !id.isEmpty,
                  !faces.contains(where: { $0.id == id }) else { return nil }
            faces.append(Face(id: id, name: entry.bytes(2).map { String(decoding: $0, as: UTF8.self) } ?? "",
                              isCurrent: entry.varint(3) == 1, canDelete: entry.varint(4) == 1))
        }
        return faces
    }

    private static func items(_ message: PBMessage) -> [PBFields]? {
        guard let list = message.message(6)?.blobs[1], let fields = PBFields(list)?.fields else { return nil }
        let entries = fields.compactMap { $0.number == 1 && $0.wire == 2 ? PBFields($0.bytes) : nil }
        return entries.count == fields.count ? entries : nil
    }

    /// The band's yes or no to 4/1 and 4/2. nil for a 4/1 that only names a face: the band sends
    /// that on its own when its face changes.
    static func answer(_ message: PBMessage) -> BandExchange.Answer? {
        if let status = message.varints[100], status != 0 { return .refused(status) }
        let payload = message.message(6)
        switch payload?.varints[4] {
        case 1?: return .accepted
        case 0?: return .refused(0)
        case nil: return payload?.blobs[2] == nil ? .unclear : nil
        default: return .unclear
        }
    }

    /// The reply to 4/4: field 6.9 {id 1, status 2, compression 3, part size 4}, or the bare status
    /// in 6.5. nil when it names another face, asks for compression or has no status.
    static func prepareReply(_ message: PBMessage, for id: String) -> (status: UInt64, slice: UInt64)? {
        guard let payload = message.message(6) else { return nil }
        if let reply = payload.message(9) {
            guard reply.blobs[1] == Data(id.utf8), reply.varints[3, default: 0] == 0,
                  let status = reply.varints[2] else { return nil }
            return (status, reply.varints[4] ?? 0)
        }
        return payload.varints[5].map { ($0, 0) }
    }

    /// 4/5: field 6.7 {id 1, code 2}. 2 and 3 are success. nil when it is about another face.
    static func verdict(_ message: PBMessage, for id: String) -> BandInstall.Verdict? {
        guard let result = message.message(6)?.message(7), result.blobs[1] == Data(id.utf8),
              let code = result.varints[2] else { return nil }
        return code == 2 || code == 3 ? .installed : .failed(code)
    }

    /// The list for the log: a line per face, with the fields Freeband doesn't use as they came.
    static func summary(_ message: PBMessage) -> [String]? {
        guard let faces = list(message), let entries = items(message) else { return nil }
        return ["\(faces.count) watch face(s)"] + zip(faces, entries).map { face, entry in
            let rest = entry.fields.filter { !(1...2).contains($0.number) }.map { field in
                "\(field.number)=" + (field.wire == 0 ? "\(field.varint)" : "\(field.bytes.count) bytes")
            }
            return "  \(face.id) \"\(face.name)\" \(rest.joined(separator: " "))"
        }
    }

    // MARK: changing

    static func obstacle(to change: Change, in faces: [Face]) -> Obstacle? {
        guard let face = faces.first(where: { $0.id == change.face.id }) else { return .gone }
        if face.isCurrent { return .current }
        if case .delete = change, !face.canDelete { return .builtIn }
        return nil
    }

    static func command(for change: Change) -> Data {
        switch change {
        case .show(let face): return showCommand(face.id)
        case .delete(let face): return deleteCommand(face.id)
        }
    }

    /// Reads the list, and with a change makes it and reads the list again. `onEnd` gets the band's
    /// latest list (nil when it couldn't be read) and what became of the change.
    static func exchange(_ change: Change?, onEnd: @escaping ([Face]?, Result) -> Void) -> BandExchange {
        BandExchange("watch faces", question: listCommand, change: { message in
            guard let change, let faces = list(message), obstacle(to: change, in: faces) == nil else { return nil }
            return command(for: change)
        }, answer: answer, summary: summary) { report in
            onEnd((report.sent ? report.after : report.before).flatMap(list), result(of: change, report))
        }
    }

    // MARK: installing

    /// Lists the faces, installs the file and lists them again. `onEnd` gets the band's latest list
    /// (nil when it couldn't be read) and what became of the install.
    static func install(_ file: WatchFaceFile, onProgress: @escaping (BandInstall.Stage, Int) -> Void = { _, _ in },
                        onEnd: @escaping ([Face]?, InstallResult) -> Void) -> BandInstall {
        let rules = BandInstall.Rules(
            label: "install face", fileType: fileType, file: file.data, list: listCommand,
            proceed: { list($0) != nil }, prepare: installCommand(file),
            readPrepare: { prepareReply($0, for: file.id) },
            resultSubtype: 5, readResult: { verdict($0, for: file.id) }, summary: summary)
        return BandInstall(rules, onProgress: onProgress) { report in
            let latest = report.after.flatMap(list) ?? (report.allSent ? nil : report.before.flatMap(list))
            onEnd(latest, installResult(of: file.id, report))
        }
    }

    static func installResult(of id: String, _ report: BandInstall.Report) -> InstallResult {
        let listed = report.after.flatMap(list).map { faces in faces.contains { $0.id == id } }
        let before = report.before.flatMap(list)
        let appeared = listed == true && before?.contains { $0.id == id } == false
        return BandInstall.result(report, listed: listed, appeared: appeared)
    }

    static func result(of change: Change?, _ report: BandExchange.Report) -> Result {
        guard report.sent, let change else {
            if let trouble = report.trouble { return .failed(trouble) }
            guard let faces = report.before.flatMap(list) else { return .notSent(.unreadable) }
            guard let change, let obstacle = obstacle(to: change, in: faces) else { return .done }
            if case .show = change, obstacle == .current { return .done }
            return .notSent(obstacle)
        }
        guard let faces = report.after.flatMap(list) else { return .unknown(report.answer) }
        let face = faces.first { $0.id == change.face.id }
        switch change {
        case .show where face?.isCurrent == true: return .done
        case .delete where face == nil: return .done
        default: return .unchanged(report.answer ?? .silent)
        }
    }
}
