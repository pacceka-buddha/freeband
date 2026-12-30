import Foundation
import CryptoKit
import zlib

/// Sends one file to the band: the request (Command{22,0}), the envelope around the file, its
/// parts, and which of them the band has acknowledged (docs/BAND-APPS.md section 2). Any type and
/// any file; what has to happen before and after belongs to the caller. No I/O.
struct FileUpload {
    /// What the band's answer to the request means.
    enum Start: Equatable {
        /// The parts are ready.
        case ready
        /// Not an answer to the request.
        case unreadable
        /// The status it gave instead of 0.
        case refused(UInt64)
        /// It names another file, or asks for compression.
        case wrongFile
        /// It already holds part of the file, and the rest can't be sent.
        case partlyThere
        /// A part size that can't be used.
        case badSlice
    }

    static let type: UInt64 = 22
    /// Parts sent and not yet acknowledged.
    static let window = 4

    let fileType: UInt8
    let md5: Data // Xiaomi's file identifier
    private var file: Data
    private let fallbackSlice: UInt64
    private let resumes: Bool
    /// The bytes of the file the band already had. Only the rest is sent.
    private(set) var resumed = 0
    private var bytes = Data()
    private(set) var slice = 0
    private(set) var total = 0
    private(set) var sent = 0
    private(set) var confirmed = 0
    private var awaiting = [UInt8]()
    private var retries = 0

    /// `fallbackSlice`: the part size when the band names none.
    /// `resumes`: whether to go on where an earlier try stopped, when the band says so.
    init(type: UInt8, file: Data, fallbackSlice: UInt64 = 2048, resumes: Bool = false) {
        fileType = type
        self.file = file
        self.fallbackSlice = fallbackSlice
        self.resumes = resumes
        md5 = Data(Insecure.MD5.hash(data: file))
    }

    var allSent: Bool { total > 0 && sent == total }
    var complete: Bool { total > 0 && confirmed == total }
    /// The share of the whole file the band has.
    var percent: Int {
        guard total > 0, !file.isEmpty else { return 0 }
        return (resumed * total + (file.count - resumed) * confirmed) * 100 / (file.count * total)
    }

    /// Command{22,0}.
    var request: Data {
        var prepare = PBWriter()
        prepare.varint(1, UInt64(fileType))
        prepare.bytes(2, md5)
        prepare.varint(3, UInt64(file.count))
        var payload = PBWriter()
        payload.message(1, prepare)
        var command = PBWriter()
        command.varint(1, Self.type)
        command.varint(2, 0)
        command.message(24, payload)
        return command.data
    }

    /// The band's answer to `request`. `hint`: the part size the feature's own prepare reply named,
    /// 0 when it named none.
    mutating func begin(_ message: PBMessage, hint: UInt64) -> Start {
        guard let ack = message.message(24)?.message(2), let status = ack.varints[2] else { return .unreadable }
        guard status == 0 else { return .refused(status) }
        guard ack.blobs[1] == md5, ack.varints[3, default: 0] == 0 else { return .wrongFile }
        let held = ack.varints[4] ?? 0
        guard held == 0 || (resumes && held < UInt64(file.count)) else { return .partlyThere }
        let limit = [ack.varints[5] ?? 0, hint, fallbackSlice].first(where: { $0 != 0 })!
        guard limit >= 32 && limit <= 64512 else { return .badSlice }
        let size = Int(limit) - 6
        let envelope = Self.envelope(file, type: fileType, from: Int(held))
        let parts = (envelope.count + size - 1) / size
        guard parts <= Int(UInt16.max) else { return .badSlice }
        (slice, bytes, total, resumed) = (size, envelope, parts, Int(held))
        return .ready
    }

    /// The band's pause, cancel or error about this file (Command{22} with field 3); nil otherwise.
    func interruption(_ message: PBMessage) -> UInt64? {
        guard message.varints[1] == Self.type, let control = message.message(24)?.message(3),
              control.blobs[3] == md5 else { return nil }
        return control.varints[1] ?? 0
    }

    /// 00 | type | MD5 | size | file | CRC32 of all before it. From `start` on: the size and the
    /// CRC are those of the rest, the MD5 stays the whole file's.
    static func envelope(_ file: Data, type: UInt8, from start: Int = 0) -> Data {
        let rest = file.dropFirst(start)
        var data = Data([0, type])
        data.append(contentsOf: Insecure.MD5.hash(data: file))
        withUnsafeBytes(of: UInt32(rest.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(rest)
        let crc = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)) }
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: crc).littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    /// The payload of the next data packet, which goes out under `seq`; nil while the window is
    /// full or nothing is left.
    mutating func next(seq: UInt8) -> Data? {
        guard sent < total, awaiting.count < Self.window else { return nil }
        let start = sent * slice
        sent += 1
        var payload = Data([2, 1])
        for n in [total, sent] {
            withUnsafeBytes(of: UInt16(n).littleEndian) { payload.append(contentsOf: $0) }
        }
        payload.append(bytes[start..<min(start + slice, bytes.count)])
        awaiting.append(seq)
        return payload
    }

    /// The band acknowledged the packet sent as `seq`, and with it those before it. False when no
    /// part waits under it.
    mutating func acknowledge(_ seq: UInt8) -> Bool {
        guard let i = awaiting.firstIndex(of: seq) else { return false }
        confirmed += i + 1
        awaiting.removeFirst(i + 1)
        retries = 0
        return true
    }

    /// The packets to send again, from `seq` or from the oldest waiting one. Empty when none waits
    /// under it; nil after three tries without an acknowledgement.
    mutating func retry(from seq: UInt8? = nil) -> [UInt8]? {
        guard !awaiting.isEmpty, let i = awaiting.firstIndex(of: seq ?? awaiting[0]) else { return [] }
        guard retries < 3 else { return nil }
        retries += 1
        return Array(awaiting[i...])
    }
}

/// What BandLink drives: commands both ways, and a file's parts in between.
protocol BandTransfer: AnyObject {
    /// Goes up whenever it moves on.
    var revision: Int { get }
    var isOver: Bool { get }
    /// Parts are on their way.
    var isUploading: Bool { get }
    /// The band has named a part size, so data packets have gone out.
    var hasParts: Bool { get }
    /// How long to wait for the next move.
    var patience: TimeInterval { get }
    /// A command from the band that belongs to this.
    func handles(_ message: PBMessage) -> Bool
    /// Returns at most one command to send.
    func accept(_ message: PBMessage) -> Data?
    func next(seq: UInt8) -> Data?
    func acknowledge(_ seq: UInt8)
    func retry(from seq: UInt8?) -> [UInt8]
    /// Nothing moved within `patience`, and no parts are on their way.
    func timedOut() -> Data?
}
