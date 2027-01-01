// Prints MiProtocol outputs for fixed inputs; check_vectors.py recomputes them independently.
// Build: the command in AGENTS.md, Tests.
// Run with TZ=UTC: check_vectors.py formats notify_cmd's timestamp in UTC.
import CryptoKit
import Foundation

func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

let key = Data(0..<16)
let phone = Data(16..<32)
let watch = Data(32..<48)
let ccmNonce = Data(48..<60)
let short = Data("hello".utf8)
let long = Data("BandProbe companion device test vector!".utf8)
let ctrIn = Data((0..<40).map { UInt8($0 * 7 & 0xFF) })

let okm = MiCrypto.sessionKeyMaterial(authKey: key, phoneNonce: phone, watchNonce: watch)
let o = [UInt8](okm)
let watchHmac = MiCrypto.hmacSHA256(key: Data(o[0..<16]), watch + phone)
let confirm = MiAuth.confirmCommand(authKey: key, phoneNonce: phone, watchNonce: watch, watchHmac: watchHmac, deviceName: "BandProbe")!
let wrong = MiAuth.confirmCommand(authKey: Data(count: 16), phoneNonce: phone, watchNonce: watch, watchHmac: watchHmac, deviceName: "BandProbe")

var buf = [UInt8](Data([0x00, 0xA5]) + MiFrame.encode(kind: 3, seq: 7, payload: Data([1, 2, 0xAA])) + MiFrame.encode(kind: 1, seq: 9, payload: Data()) + Data([0xA5, 0xA5, 3]))
let drained = MiFrame.drain(&buf)

var battery = PBWriter(); battery.varint(1, 87)
var power = PBWriter(); power.message(1, battery)
var system = PBWriter(); system.message(2, power)
var resp = PBWriter(); resp.varint(1, 2); resp.varint(2, 1); resp.message(4, system)

var rts = PBWriter(); rts.varint(1, 8421); rts.varint(2, 312); rts.varint(3, 5); rts.varint(4, 74); rts.varint(5, 49); rts.varint(6, 9)
var health = PBWriter(); health.message(39, rts)
var liveCmd = PBWriter(); liveCmd.varint(1, 8); liveCmd.varint(2, 47); liveCmd.message(10, health)
let live = MiAuth.liveStats(PBMessage(liveCmd.data)!)!

// BLE V1 (docs/BLE-V1.md): CCM decryption, the V1 nonce, and MiV1Channel scenarios. Each scenario
// step prints the writes, then the events: "w:<hex>", "msg:<hex>", "ack:<bool>", "bad:<n>", "?".
func d(_ s: String) -> Data {
    Data(stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! })
}
func fmt(_ o: MiV1Channel.Output) -> [String] {
    o.writes.map { "w:" + hex($0) } + o.events.map { (event) -> String in
        switch event {
        case .message(let data): return "msg:" + hex(data)
        case .acknowledged(let ok): return "ack:\(ok)"
        case .undecryptable(let n): return "bad:\(n)"
        case .unexpected: return "?"
        }
    }
}
let v1Keys = confirm.keys
let v1Cipher = MiV1Cipher(keys: v1Keys)
/// What the watch sends: its key and nonce, counter 0.
func fromWatch(_ p: Data) -> Data {
    MiCrypto.ccmEncrypt(key: v1Keys.decryptionKey, nonce: MiV1Cipher.nonce(v1Keys.decryptionNonce, counter: 0), plaintext: p)
}
let longCipher = MiCrypto.ccmEncrypt(key: key, nonce: ccmNonce, plaintext: long)
var tampered = longCipher
tampered[tampered.count - 1] ^= 1
let nonceCmd = MiAuth.nonceCommand(phoneNonce: phone)
let batteryCmd = MiAuth.batteryCommand()
let big = Data(0..<40)
let plain30 = Data(0x80..<0x9E)
let inPlain = Data("watch says hi".utf8)
let inBig = Data((0..<41).map { UInt8(255 - $0) })

// plain single writes, the second waiting for the first one's acknowledgement
var chA = MiV1Channel()
let plainQueue = [fmt(chA.send(nonceCmd)), fmt(chA.send(batteryCmd)), fmt(chA.receive(d("00000300")))]

// encrypted single writes count from 1
var chB = MiV1Channel()
chB.cipher = v1Cipher
chB.authenticated()
let encSingle = [fmt(chB.send(batteryCmd)), fmt(chB.receive(d("00000300"))), fmt(chB.send(batteryCmd))]

// encrypted chunked: start, ready, slices, resend of slice 2, done
var chC = MiV1Channel(maxWrite: 20)
chC.cipher = v1Cipher
chC.authenticated()
let encChunked = [fmt(chC.send(big)), fmt(chC.receive(d("00000101"))), fmt(chC.receive(d("000001050200"))),
                  fmt(chC.receive(d("00000100")))]

// plain chunked, refused
var chD = MiV1Channel(maxWrite: 20)
let plainChunked = [fmt(chD.send(plain30)), fmt(chD.receive(d("00000101"))), fmt(chD.receive(d("00000102")))]

// incoming single writes: plain, encrypted, a bad tag
var chE = MiV1Channel()
chE.cipher = v1Cipher
let inEncFrame = d("00000201") + fromWatch(inPlain)
let inSingle = [fmt(chE.receive(d("00000202") + inPlain)), fmt(chE.receive(inEncFrame)),
                fmt(chE.receive(d("00000201") + Data(repeating: 0x5A, count: 8)))]

// incoming chunked, encrypted: slice 2 first, missing 1 and 3 requested, then the rest
var chF = MiV1Channel(maxWrite: 20)
chF.cipher = v1Cipher
let inCT = [UInt8](fromWatch(inBig))
let inSlices = [d("0100") + Data(inCT[0..<18]), d("0200") + Data(inCT[18..<36]), d("0300") + Data(inCT[36...])]
var inChunked = [fmt(chF.receive(d("000000010300"))), fmt(chF.receive(inSlices[1]))]
inChunked.append(["receiving:\(chF.isReceiving)"])
inChunked.append(fmt(chF.requestMissing()))
inChunked.append(fmt(chF.receive(inSlices[0])))
inChunked.append(fmt(chF.receive(inSlices[2])))
inChunked.append(["receiving:\(chF.isReceiving)"])
inChunked.append(fmt(chF.requestMissing()))

// out of place: an acknowledgement and a ready with nothing in flight, a slice with no start, a short value
var chG = MiV1Channel()
let unexpected = [fmt(chG.receive(d("00000300"))), fmt(chG.receive(d("00000101"))), fmt(chG.receive(d("0500aa"))),
                  fmt(chG.receive(d("0000")))]

// authentication drops the plain message in flight; the next goes out encrypted with counter 1
var chH = MiV1Channel()
chH.cipher = v1Cipher
var authReset = [fmt(chH.send(nonceCmd))]
chH.authenticated()
authReset.append(fmt(chH.send(batteryCmd)))

// Find Phone (docs/STAY-CONNECTED.md section 1): start, stop, a missing value, no system field, another subtype
func findPhone(_ build: (inout PBWriter) -> Void, subtype: UInt64 = 17) -> String {
    var command = PBWriter(); command.varint(1, 2); command.varint(2, subtype); build(&command)
    return MiAuth.findPhoneRequest(PBMessage(command.data)!).map { "\($0)" } ?? "nil"
}
let findPhoneParsed = [
    findPhone { var s = PBWriter(); s.varint(5, 0); $0.message(4, s) },
    findPhone { var s = PBWriter(); s.varint(5, 1); $0.message(4, s) },
    findPhone { $0.message(4, PBWriter()) },
    findPhone { _ in },
    findPhone({ var s = PBWriter(); s.varint(5, 0); $0.message(4, s) }, subtype: 18),
]

let v1: [String: Any] = [
    "ccm_decrypt": hex(MiCrypto.ccmDecrypt(key: key, nonce: ccmNonce, ciphertextAndTag: longCipher) ?? Data()),
    "ccm_decrypt_empty": MiCrypto.ccmDecrypt(key: key, nonce: ccmNonce,
                                             ciphertextAndTag: MiCrypto.ccmEncrypt(key: key, nonce: ccmNonce, plaintext: Data())).map(hex) ?? "nil",
    "ccm_decrypt_rejects": [MiCrypto.ccmDecrypt(key: key, nonce: ccmNonce, ciphertextAndTag: tampered) == nil,
                            MiCrypto.ccmDecrypt(key: key, nonce: ccmNonce, ciphertextAndTag: Data([1, 2, 3])) == nil],
    "v1_nonce": hex(MiV1Cipher.nonce(Data([1, 2, 3, 4]), counter: 0x0A0B_0C0D)),
    "v1_plain_queue": plainQueue,
    "v1_enc_single": encSingle,
    "v1_enc_chunked": encChunked,
    "v1_plain_chunked": plainChunked,
    "v1_in_single": inSingle,
    "v1_in_enc_frame": hex(inEncFrame),
    "v1_in_slices": inSlices.map(hex),
    "v1_in_chunked": inChunked,
    "v1_unexpected": unexpected,
    "v1_auth_reset": authReset,
]

// Health monitoring settings (docs/CAPABILITIES.md §9.1-9.3). hrBody is what a band could
// return, with fields the app doesn't know (20, 21, a fixed32 22) that must come back unchanged.
func pb(_ build: (inout PBWriter) -> Void) -> PBWriter { var w = PBWriter(); build(&w); return w }
let hrBody = pb {
    $0.varint(1, 0); $0.varint(2, 30); $0.varint(3, 1); $0.varint(4, 120)
    $0.message(5, pb { $0.varint(1, 1) }); $0.varint(7, 1)
    $0.message(8, pb { $0.varint(1, 0); $0.varint(2, 40) })
    $0.varint(9, 2); $0.varint(10, 0); $0.varint(11, 1); $0.varint(20, 300); $0.string(21, "ab")
}.data + Data([0xB5, 0x01, 1, 2, 3, 4])
let spo2Body = pb { $0.varint(1, 1); $0.varint(2, 0); $0.message(4, pb { $0.varint(1, 1); $0.varint(2, 90) }) }.data
let stressBody = pb { $0.varint(1, 0); $0.message(2, pb { $0.varint(1, 1); $0.varint(2, 0) }) }.data
let hrReply = pb { $0.varint(1, 8); $0.varint(2, 10); $0.message(10, pb { $0.bytes(8, hrBody) }) }.data
func hrSet(_ body: Data, _ mode: MiMonitoring.HeartRateMode?, _ sleep: Bool? = nil) -> String {
    MiMonitoring.heartRate(body, mode: mode, sleep: sleep).map { hex(MiMonitoring.set(.heartRate, $0)) } ?? "nil"
}
var monitoring: [String: Any] = [
    "mon_get": MiMonitoring.Setting.allCases.map { hex(MiMonitoring.get($0)) },
    "mon_reply": hex(MiMonitoring.reply(PBMessage(hrReply)!, .heartRate) ?? Data()),
    "mon_reply_other": MiMonitoring.reply(PBMessage(hrReply)!, .spo2) == nil,
    "mon_hr_parsed": "\(MiMonitoring.heartRateMode(hrBody)!)/\(MiMonitoring.sleepHeartRate(hrBody)!)",
    "mon_hr_1min": hrSet(hrBody, .every(1)),
    "mon_hr_off": hrSet(hrBody, .off),
    "mon_hr_smart_nosleep": hrSet(hrBody, .smart, false),
    "mon_hr_empty_smart": hrSet(Data(), .smart),
    "mon_hr_garbage": hrSet(Data([0x0A, 0x05, 0x01]), .smart),
    "mon_spo2_parsed": MiMonitoring.spo2Mode(spo2Body) ?? -1,
    "mon_spo2_allday": hex(MiMonitoring.set(.spo2, MiMonitoring.spo2(spo2Body, mode: 2)!)),
    "mon_stress_parsed": MiMonitoring.stressAllDay(stressBody) ?? true,
    "mon_stress_on": hex(MiMonitoring.set(.stress, MiMonitoring.stress(stressBody, allDay: true)!)),
]

// Heart rate and blood oxygen alerts (docs/CAPABILITIES.md §9.2a), on made-up settings. Fields
// 6, 20 and the extra ones inside 5 and 8 stand for what the app doesn't know.
func hrAlerts(high: (UInt64, UInt64), low: (UInt64, UInt64), breathing: UInt64? = nil, rhythm: UInt64? = nil, rate: UInt64? = nil) -> Data {
    pb {
        $0.varint(1, 0); $0.varint(2, 10); $0.varint(3, high.0); $0.varint(4, high.1)
        $0.message(5, pb { $0.varint(1, 1); $0.varint(2, 9) })
        $0.message(6, pb { $0.varint(1, 0); $0.varint(2, 180) })
        $0.varint(7, 1)
        $0.message(8, pb { $0.varint(1, low.0); $0.varint(2, low.1); $0.varint(3, 7) })
        if let breathing { $0.varint(9, breathing) }
        if let rhythm { $0.varint(10, rhythm) }
        if let rate { $0.varint(11, rate) }
        $0.varint(20, 300)
    }.data
}
func spo2Alerts(_ enabled: UInt64, _ limit: UInt64, mode: UInt64 = 2) -> Data {
    pb {
        $0.varint(1, 1); $0.varint(2, mode); $0.varint(3, 0)
        $0.message(4, pb { $0.varint(1, enabled); $0.varint(2, limit); $0.varint(3, 5) })
        $0.string(21, "ab")
    }.data
}
func alertText(_ body: Data, _ kind: MiMonitoring.AlertKind) -> String {
    switch MiMonitoring.alert(body, kind) {
    case .off?: "off"
    case .on(let limit)?: "on \(limit)"
    case nil: "none"
    }
}
func alertSet(_ body: Data, _ kind: MiMonitoring.AlertKind, _ value: MiMonitoring.Alert) -> String {
    MiMonitoring.alert(body, kind, value).map { hex(MiMonitoring.set(kind.setting, $0)) } ?? "nil"
}
func switchSet(_ body: Data, _ which: MiMonitoring.OptionalSwitch, _ on: Bool) -> String {
    MiMonitoring.turn(body, which, on: on).map { hex(MiMonitoring.set(.heartRate, $0)) } ?? "nil"
}
let hrQuiet = hrAlerts(high: (0, 100), low: (0, 45), rate: 1)
let hrLoud = hrAlerts(high: (1, 120), low: (1, 40), breathing: 2, rhythm: 2, rate: 2)
let hrZeros = hrAlerts(high: (0, 100), low: (0, 45), breathing: 0, rhythm: 0, rate: 0)
let hrOnes = hrAlerts(high: (0, 100), low: (0, 45), breathing: 1, rhythm: 1, rate: 1)
let hrOdd = hrAlerts(high: (1, 125), low: (1, 0), rhythm: 3)
let spo2Quiet = spo2Alerts(0, 90)
let spo2Loud = spo2Alerts(1, 90, mode: 0)
// Settings without any alert field.
let hrPlain = pb { $0.varint(1, 0); $0.varint(2, 10); $0.message(5, pb { $0.varint(1, 1) }); $0.varint(7, 1) }.data
let spo2Plain = pb { $0.varint(2, 2) }.data
let brokenInner = pb { $0.varint(1, 0); $0.bytes(8, Data([0x0A, 0x05])); $0.bytes(4, Data([0x0A, 0x05])) }.data
let alertHeartParsed: [String] = [hrQuiet, hrLoud, hrOdd, hrPlain].map { (body: Data) -> String in
    alertText(body, .highHeartRate) + ", " + alertText(body, .lowHeartRate)
}
let alertOxygenParsed: [String] = [spo2Quiet, spo2Loud, spo2Plain].map { alertText($0, .lowSpO2) }
let switchParsed: [String] = [hrZeros, hrOnes, hrLoud, hrPlain, hrOdd].map { (body: Data) -> String in
    let switches: [MiMonitoring.OptionalSwitch] = [.irregularRhythm, .sleepBreathingRate]
    return switches.map { MiMonitoring.isOn(body, $0).map { "\($0)" } ?? "none" }.joined(separator: " ")
}
monitoring.merge([
    "alert_limits": MiMonitoring.AlertKind.allCases.map { $0.limits },
    "alert_parsed": alertHeartParsed + alertOxygenParsed,
    "alert_high_on": alertSet(hrQuiet, .highHeartRate, .on(130)),
    "alert_high_changed": alertSet(hrLoud, .highHeartRate, .on(150)),
    "alert_high_off": alertSet(hrLoud, .highHeartRate, .off),
    "alert_low_on": alertSet(hrQuiet, .lowHeartRate, .on(50)),
    "alert_low_changed": alertSet(hrLoud, .lowHeartRate, .on(45)),
    "alert_low_off": alertSet(hrLoud, .lowHeartRate, .off),
    "alert_spo2_on": alertSet(spo2Quiet, .lowSpO2, .on(85)),
    "alert_spo2_changed": alertSet(spo2Loud, .lowSpO2, .on(80)),
    "alert_spo2_off": alertSet(spo2Loud, .lowSpO2, .off),
    // the band's own limit, kept when another alert changes and when the pick is its "on"
    "alert_odd_low_on": alertSet(hrOdd, .lowHeartRate, .on(0)),
    "alert_odd_high_off": alertSet(hrOdd, .highHeartRate, .off),
    "alert_zeros_high": alertSet(hrZeros, .highHeartRate, .on(100)),
    "alert_plain_high": alertSet(hrPlain, .highHeartRate, .on(110)),
    "alert_plain_low": alertSet(hrPlain, .lowHeartRate, .off),
    "alert_plain_spo2": alertSet(spo2Plain, .lowSpO2, .on(90)),
    "alert_broken": [alertSet(brokenInner, .lowHeartRate, .on(40)), alertSet(brokenInner, .lowSpO2, .on(90)),
                     alertSet(Data([0x0A, 0x05, 0x01]), .highHeartRate, .off)],
    "switch_parsed": switchParsed,
    "switch_rhythm_off": switchSet(hrOnes, .irregularRhythm, false),
    "switch_rhythm_on": switchSet(hrLoud, .irregularRhythm, true),
    "switch_rate_off": switchSet(hrOnes, .sleepBreathingRate, false),
    "switch_rate_on": switchSet(hrLoud, .sleepBreathingRate, true),
    "switch_absent": [switchSet(hrZeros, .irregularRhythm, true), switchSet(hrZeros, .sleepBreathingRate, false),
                      switchSet(hrPlain, .irregularRhythm, true), switchSet(hrOdd, .irregularRhythm, true)],
]) { $1 }

// The stand-up reminder (docs/CAPABILITIES.md §9.4), on made-up settings. Field 3 inside the start
// time and fields 5, 20 and 21 stand for what the app doesn't change.
func standTime(_ hour: UInt64, _ minute: UInt64) -> PBWriter { pb { $0.varint(1, hour); $0.varint(2, minute) } }
func standBody(on: UInt64 = 1, start: (UInt64, UInt64) = (9, 0), end: (UInt64, UInt64) = (18, 30), quiet: UInt64 = 0,
               quietStart: (UInt64, UInt64) = (12, 0), quietEnd: (UInt64, UInt64) = (13, 15)) -> Data {
    pb {
        $0.varint(1, on)
        $0.message(2, pb { $0.varint(1, start.0); $0.varint(2, start.1); $0.varint(3, 7) })
        $0.message(3, standTime(end.0, end.1))
        $0.varint(4, quiet); $0.varint(5, 2)
        $0.message(6, standTime(quietStart.0, quietStart.1))
        $0.message(7, standTime(quietEnd.0, quietEnd.1))
        $0.varint(20, 300); $0.string(21, "ab")
    }.data
}
func at(_ hour: Int, _ minute: Int) -> MiMonitoring.ClockTime { .init(hour: hour, minute: minute) }
func clockText(_ time: MiMonitoring.ClockTime?) -> String { time.map { "\($0.hour):\($0.minute)" } ?? "-" }
func onText(_ on: Bool?) -> String { on.map { $0 ? "on" : "off" } ?? "-" }
func standText(_ s: MiMonitoring.Standing?) -> String {
    guard let s else { return "none" }
    return "\(onText(s.on)) \(clockText(s.start))-\(clockText(s.end)) quiet \(onText(s.quiet)) \(clockText(s.quietStart))-\(clockText(s.quietEnd))"
}
func changeText(_ c: MiMonitoring.StandingChange) -> String {
    "\(onText(c.on)) \(clockText(c.start))-\(clockText(c.end)) quiet \(onText(c.quiet)) \(clockText(c.quietStart))-\(clockText(c.quietEnd))"
}
func standSet(_ body: Data, _ change: MiMonitoring.StandingChange) -> String {
    MiMonitoring.standing(body, change).map { hex(MiMonitoring.set(.standing, $0)) } ?? "nil"
}
/// As the screen sends it: the edits over what the band reports.
func standSave(_ body: Data, _ edit: MiMonitoring.StandingChange) -> String {
    standSet(body, MiMonitoring.change(MiMonitoring.standing(body)!, saving: edit))
}
let standFull = standBody()
let standLunch = standBody(quiet: 1)
let standNight = standBody(start: (22, 0), end: (6, 0), quiet: 1)  // times Freeband wouldn't write
let standOnOnly = pb { $0.varint(1, 1) }.data
let standNoQuietTimes = pb { $0.varint(1, 1); $0.message(2, standTime(9, 0)); $0.message(3, standTime(18, 30)); $0.varint(4, 0) }.data
let standNoMinute = pb { $0.varint(1, 1); $0.message(2, pb { $0.varint(1, 8) }); $0.message(3, standTime(17, 0)) }.data
let standNoSwitch = pb { $0.message(2, standTime(9, 0)); $0.message(3, standTime(18, 30)) }.data
let standBadHour = standBody(start: (24, 0), end: (18, 60))
let standBadTime = pb { $0.varint(1, 1); $0.bytes(2, Data([0x08])); $0.message(3, standTime(18, 30)) }.data
let standBroken = Data([0x0A, 0x05, 0x01])
let standReply = pb { $0.varint(1, 8); $0.varint(2, 12); $0.message(10, pb { $0.bytes(9, standFull) }) }.data
let standEmptyReply = pb { $0.varint(1, 8); $0.varint(2, 12); $0.message(10, pb { _ in }) }.data
let standBodies: [Data] = [standFull, standNight, standOnOnly, standNoQuietTimes, standNoMinute, standNoSwitch,
                           Data(), standBroken, standBadHour, standBadTime]
let standProblems: [Data] = [
    standFull, standLunch, standNight, standBody(start: (9, 0), end: (9, 0)),
    standBody(quiet: 1, quietStart: (13, 0), quietEnd: (13, 0)), standBody(quiet: 1, quietStart: (8, 59)),
    standBody(quiet: 1, quietEnd: (18, 31)), standBody(quiet: 1, quietStart: (9, 0), quietEnd: (18, 30)),
    standBody(quiet: 0, quietStart: (23, 0), quietEnd: (1, 0)),
    pb { $0.varint(1, 1); $0.varint(4, 1); $0.message(6, standTime(12, 0)); $0.message(7, standTime(13, 0)) }.data,
]
// a band that answers without the setting, and each setting only reads its own field
let standReplyNone: [Bool] = [MiMonitoring.reply(PBMessage(standEmptyReply)!, .standing) == nil,
                              MiMonitoring.reply(PBMessage(hrReply)!, .standing) == nil,
                              MiMonitoring.reply(PBMessage(standReply)!, .heartRate) == nil,
                              MiMonitoring.reply(PBMessage(standReply)!, .spo2) == nil,
                              MiMonitoring.reply(PBMessage(standReply)!, .stress) == nil]
let standRefused: [String] = [
        standSet(standFull, .init(end: at(8, 0))), standSet(standFull, .init(end: at(9, 0))),
        standSet(standFull, .init(start: at(19, 0))), standSet(standLunch, .init(start: at(12, 1))),
        standSet(standLunch, .init(end: at(13, 14))), standSet(standLunch, .init(quietStart: at(8, 59))),
        standSet(standLunch, .init(quietEnd: at(18, 31))), standSet(standLunch, .init(quietEnd: at(11, 0))),
        standSet(standLunch, .init(quietStart: at(13, 15))), standSet(standNight, .init(quiet: true)),
        standSet(standNight, .init(start: at(5, 0))), standSet(standBody(quietStart: (7, 0)), .init(quiet: true)),
        standSet(standFull, .init(start: at(24, 0))), standSet(standFull, .init(end: at(20, 60))),
        standSet(standFull, .init(quietStart: at(-1, 0))), standSet(standBadTime, .init(start: at(9, 0))),
        standSet(standNoSwitch, .init(on: true)), standSet(Data(), .init(on: true)),
        standSet(standBroken, .init(on: false)),
    ]
monitoring.merge([
    "stand_reply": hex(MiMonitoring.reply(PBMessage(standReply)!, .standing) ?? Data()),
    "stand_reply_none": standReplyNone,
    "stand_parsed": standBodies.map { standText(MiMonitoring.standing($0)) },
    "stand_off": standSet(standLunch, .init(on: false)),
    "stand_on": standSet(standBody(on: 0), .init(on: true)),
    "stand_start": standSet(standFull, .init(start: at(7, 45))),
    "stand_end": standSet(standFull, .init(end: at(21, 0))),
    "stand_quiet_on": standSet(standFull, .init(quiet: true)),
    "stand_quiet_off": standSet(standLunch, .init(quiet: false)),
    "stand_quiet_start": standSet(standLunch, .init(quietStart: at(11, 30))),
    "stand_quiet_end": standSet(standLunch, .init(quietEnd: at(14, 0))),
    "stand_all": standSet(standFull, .init(on: false, start: at(0, 0), end: at(23, 59), quiet: true,
                                           quietStart: at(0, 0), quietEnd: at(23, 59))),
    "stand_nothing": standSet(standFull, .init()),
    "stand_no_minute": standSet(standNoMinute, .init(start: at(8, 30))),
    "stand_plain_off": standSet(standOnOnly, .init(on: false)),
    "stand_plain_quiet": standSave(standOnOnly, .init(quiet: true)),
    "stand_plain_hours": standSet(standOnOnly, .init(start: at(10, 0), end: at(16, 0))),
    "stand_default_quiet": standSave(standNoQuietTimes, .init(quiet: true)),
    "stand_own_quiet": standSave(standNoQuietTimes, .init(quiet: true, quietStart: at(12, 30))),
    // the switches work whatever times the band has
    "stand_odd_allowed": [standSet(standNight, .init(on: false)), standSet(standNight, .init(on: true)),
                          standSet(standNight, .init(quiet: false))],
    // with the quiet period off, its stored times don't stop a change of hours
    "stand_hours_past_quiet": standSet(standFull, .init(start: at(14, 0))),
    "stand_refused": standRefused,
    "stand_problems": standProblems.map { body in MiMonitoring.problem(MiMonitoring.standing(body)!).map { "\($0)" } ?? "fine" },
    "stand_shown": [
        standText(MiMonitoring.standing(MiMonitoring.standing(standFull)!, with: .init())),
        standText(MiMonitoring.standing(MiMonitoring.standing(standFull)!,
                                        with: .init(on: false, start: at(8, 0), end: at(20, 0), quiet: true,
                                                    quietStart: at(12, 15), quietEnd: at(12, 45)))),
        standText(MiMonitoring.standing(MiMonitoring.standing(standNoQuietTimes)!, with: .init(quiet: true))),
        standText(MiMonitoring.standing(MiMonitoring.standing(standOnOnly)!, with: .init(end: at(15, 0)))),
    ],
    "stand_saving": [
        changeText(MiMonitoring.change(MiMonitoring.standing(standFull)!, saving: .init(quiet: true))),
        changeText(MiMonitoring.change(MiMonitoring.standing(standNoQuietTimes)!, saving: .init(quiet: true))),
        changeText(MiMonitoring.change(MiMonitoring.standing(standNoQuietTimes)!, saving: .init(start: at(8, 0)))),
    ],
]) { $1 }

// The band's state. batteryReply and basicState have the shape a Band 10 Pro sent (firmware 3.201.026).
func batteryReply(_ state: UInt64?, level: UInt64 = 82) -> PBMessage {
    let battery = pb { $0.varint(1, level); if let state { $0.varint(2, state) }; $0.message(3, pb { $0.varint(1, 3); $0.varint(2, 1_760_000_000) }) }
    return PBMessage(pb { $0.varint(1, 2); $0.varint(2, 1); $0.message(4, pb { $0.message(2, pb { $0.message(1, battery) }) }) }.data)!
}
let basicState = pb { $0.varint(1, 2); $0.varint(2, 78); $0.message(4, pb { $0.message(48, pb { $0.varint(1, 1); $0.varint(2, 0); $0.varint(3, 0); $0.varint(4, 0) }) }) }.data
let pushedState = pb { $0.varint(1, 2); $0.varint(2, 79); $0.message(4, pb { $0.message(49, pb { $0.varint(1, 2); $0.varint(2, 1); $0.varint(3, 2) }) }) }.data
let pushedCharging = pb { $0.varint(1, 2); $0.varint(2, 79); $0.message(4, pb { $0.message(49, pb { $0.varint(1, 2) }) }) }.data
func stateText(_ s: MiAuth.DeviceStateChange?) -> String {
    func t(_ b: Bool?) -> String { b.map { "\($0)" } ?? "nil" }
    return s.map { "\(t($0.charging))/\(t($0.worn))/\(t($0.asleep))" } ?? "nil"
}
let bandState: [String: Any] = [
    "battery_charging": [batteryReply(2), batteryReply(1), batteryReply(3), batteryReply(nil)].map { MiAuth.batteryCharging($0).map { "\($0)" } ?? "nil" },
    "battery_bounds": [0, 100, 101, 255].map { Int(MiAuth.batteryLevel(batteryReply(2, level: $0)) ?? 999) },
    "battery_level_with_state": MiAuth.batteryLevel(batteryReply(2)) ?? 0,
    "state_basic_not_read": stateText(MiAuth.deviceStateChange(PBMessage(basicState)!)),
    "state_pushed": stateText(MiAuth.deviceStateChange(PBMessage(pushedState)!)),
    "state_pushed_one_field": stateText(MiAuth.deviceStateChange(PBMessage(pushedCharging)!)),
]

// Local bind (docs/BIND.md). The band below is glue with fixed keys: check_vectors.py plays the
// band on its own, so it checks these replies as well as every packet the machine sends.
let bindPhoneKey = try! P256.KeyAgreement.PrivateKey(rawRepresentation: Data(0x01...0x20))
let bindBandKey = try! P256.KeyAgreement.PrivateKey(rawRepresentation: Data(0x21...0x40))
let bindSecret = try! bindBandKey.sharedSecretFromKeyAgreement(with: bindPhoneKey.publicKey).withUnsafeBytes { Data($0) }
let bindAppRandom = Data(0x50...0x5F)
let bindBandRandom = Data(0x60...0x6F)
func bandReply(_ id: UInt64, _ field: Int, _ build: (inout PBWriter) -> Void) -> Data {
    var body = PBWriter(); build(&body)
    var account = PBWriter(); account.message(field, body)
    var command = PBWriter(); command.varint(1, 1); command.varint(2, id); command.message(3, account)
    return command.data
}
func bandError(_ id: UInt64, _ code: UInt64) -> Data {
    var account = PBWriter(); account.varint(3, code)
    var command = PBWriter(); command.varint(1, 1); command.varint(2, id); command.message(3, account)
    return command.data
}
func bandInfo(verify: UInt64, oob: UInt64) -> Data {
    bandReply(17, 12) {
        $0.varint(1, verify); $0.string(2, "SN0000"); $0.string(3, "AA:BB:CC:DD:5E:6F"); $0.string(4, "M0000")
        $0.varint(5, oob); $0.bytes(6, Data(0x70...0x7F)); $0.string(7, "did0")
    }
}
func bandVerify(code: String = "", key: Data = bindBandKey.publicKey.rawRepresentation, flip: Bool = false) -> Data {
    var sign = MiCrypto.hmacSHA256(key: bindSecret, bindBandRandom + Data(code.utf8))
    if flip { sign[5] ^= 1 }
    return bandReply(18, 18) { $0.bytes(1, key); $0.bytes(2, bindBandRandom); $0.bytes(3, sign) }
}
func bandConfirm(_ ok: Bool) -> Data { bandReply(19, 20) { $0.bool(1, ok) } }
func bindStep(_ step: MiBind.Step) -> String {
    switch step {
    case .send(let data, let confirmOnBand): return "send:\(hex(data)):\(confirmOnBand)"
    case .bound(let b):
        return "bound:" + [b.authKey, b.keys.decryptionKey, b.keys.encryptionKey, b.keys.decryptionNonce, b.keys.encryptionNonce].map(hex).joined(separator: ":")
            + ":\(b.appDeviceID):\(b.info.model):\(b.info.oobMode)"
    case .failed(let failure, let tellBand): return "failed:\(failure):" + (tellBand.map(hex) ?? "-")
    case .ignored: return "ignored"
    }
}
/// Starts a bind and feeds it the replies: the start command, then one line per reply.
func bindRun(name: String = "Freeband", code: String = "", _ replies: [Data]) -> [String] {
    let config = MiBind.Config(userID: "freeband-test", appDeviceID: "0123456789abcdef", deviceName: name, dynamicCode: code)
    var machine = MiBind.Machine(config: config, privateKey: bindPhoneKey, appRandom: bindAppRandom)!
    return [hex(machine.start())] + replies.map { bindStep(machine.receive($0)) }
}
let bindAAD = Data("bind-data".utf8)
let bindCCM = MiCrypto.ccmEncrypt(key: key, nonce: ccmNonce, plaintext: long, aad: bindAAD)
var offCurve = bindBandKey.publicKey.rawRepresentation
offCurve[63] ^= 1
let bind: [String: Any] = [
    "ccm_aad": hex(bindCCM),
    "ccm_aad_roundtrip": MiCrypto.ccmDecrypt(key: key, nonce: ccmNonce, ciphertextAndTag: bindCCM, aad: bindAAD) == long,
    "ccm_aad_wrong_rejected": MiCrypto.ccmDecrypt(key: key, nonce: ccmNonce, ciphertextAndTag: bindCCM, aad: Data("bind-datb".utf8)) == nil
        && MiCrypto.ccmDecrypt(key: key, nonce: ccmNonce, ciphertextAndTag: bindCCM) == nil,
    "nonce_cmd_app_id": hex(MiAuth.nonceCommand(phoneNonce: phone, appDeviceID: "0123456789abcdef")),
    "bind_band_replies": [bandInfo(verify: 2, oob: 3), bandVerify(), bandConfirm(true), bandError(25, 0)].map(hex),
    // The whole bind, button mode; a stray reply and a non-bind command in between change nothing.
    "bind_ok": bindRun([bandInfo(verify: 2, oob: 3), bandConfirm(true), resp.data, bandVerify(), bandConfirm(true), bandError(25, 0), bandError(25, 0)]),
    // Dynamic-code mode with a code, no device name, and a last reply that carries no error code.
    "bind_code": bindRun(name: "", code: "123456", [bandInfo(verify: 2, oob: 2), bandVerify(code: "123456"), bandConfirm(true), bandReply(25, 29) { _ in }]),
    "bind_server_psk": bindRun([bandInfo(verify: 1, oob: 0), bandVerify()]),
    "bind_verify_mode_3": bindRun([bandInfo(verify: 3, oob: 0)]),
    "bind_oob_numeric": bindRun([bandInfo(verify: 2, oob: 1)]),
    "bind_already_bound": bindRun([bandError(17, 1)]),
    "bind_wrong_proof": bindRun([bandInfo(verify: 2, oob: 0), bandVerify(flip: true), bandConfirm(true)]),
    "bind_wrong_code": bindRun(code: "123456", [bandInfo(verify: 2, oob: 2), bandVerify(code: "123457")]),
    "bind_off_curve": bindRun([bandInfo(verify: 2, oob: 0), bandVerify(key: offCurve)]),
    "bind_declined": bindRun([bandInfo(verify: 2, oob: 3), bandVerify(), bandConfirm(false)]),
    "bind_cancelled": bindRun([bandInfo(verify: 2, oob: 3), bandVerify(), bandError(19, 6)]),
    "bind_state_error": bindRun([bandInfo(verify: 2, oob: 3), bandError(18, 8)]),
    "bind_result_error": bindRun([bandInfo(verify: 2, oob: 3), bandVerify(), bandConfirm(true), bandError(25, 3)]),
    "bind_unexpected": bindRun([bandReply(17, 4) { $0.string(1, "x") }]),
    "bind_bad_config": [MiBind.Config(userID: "", appDeviceID: "a", deviceName: ""), MiBind.Config(userID: "u", appDeviceID: String(repeating: "a", count: 65), deviceName: ""),
                        MiBind.Config(userID: "u\0", appDeviceID: "a", deviceName: ""), MiBind.Config(userID: "u", appDeviceID: String(repeating: "a", count: 64), deviceName: "")]
        .map { MiBind.Machine(config: $0) == nil },
]

// Watch faces (docs/WATCH-FACES.md): made-up faces 1 (shown, built in), 2 and 3 (can be deleted).
func faceEntry(_ id: String?, _ name: String?, current: Bool?, canDelete: Bool?, more: Bool = false) -> PBWriter {
    var face = PBWriter()
    if let id { face.string(1, id) }
    if let name { face.string(2, name) }
    if let current { face.bool(3, current) }
    if let canDelete { face.bool(4, canDelete) }
    if more { face.varint(5, 65536); face.string(7, "#000"); face.varint(11, 2) }
    return face
}
func faceReply(_ subtype: UInt64, status: UInt64? = nil, _ fill: ((inout PBWriter) -> Void)? = nil) -> Data {
    var command = PBWriter()
    command.varint(1, 4)
    command.varint(2, subtype)
    if let fill {
        var payload = PBWriter()
        fill(&payload)
        command.message(6, payload)
    }
    if let status { command.varint(100, status) }
    return command.data
}
func faceList(_ entries: [PBWriter]) -> Data {
    var list = PBWriter()
    for entry in entries { list.message(1, entry) }
    return faceReply(0) { $0.message(1, list) }
}
/// The faces with this one on show, without those left out.
func threeFaces(showing current: String, without missing: String? = nil) -> Data {
    faceList([("123456789", "Halka", false), ("234567890123", "数字", true), ("345678901", "", true)]
        .filter { $0.0 != missing }
        .map { faceEntry($0.0, $0.1, current: $0.0 == current, canDelete: $0.2, more: $0.0 == "234567890123") })
}
func faceAck(_ subtype: UInt64, _ success: UInt64) -> Data { faceReply(subtype) { $0.varint(4, success) } }
func parsedFaces(_ data: Data) -> String {
    guard let faces = PBMessage(data).flatMap(MiWatchFaces.list) else { return "nil" }
    return faces.map { "\($0.id)/\($0.name)/\($0.isCurrent)/\($0.canDelete)" }.joined(separator: ";")
}
func word(_ answer: BandExchange.Answer?) -> String {
    switch answer {
    case .accepted?: return "accepted"
    case .refused(let code)?: return "refused \(code)"
    case .unclear?: return "unclear"
    case .silent?: return "silent"
    case nil: return "none"
    }
}
func word(_ result: MiWatchFaces.Result) -> String {
    switch result {
    case .done: return "done"
    case .unchanged(let answer): return "unchanged, " + word(answer)
    case .unknown(let answer): return "unknown, " + word(answer)
    case .notSent(let obstacle): return "not sent, \(obstacle)"
    case .failed(.silent): return "failed, silent"
    case .failed(.refused(let code)): return "failed, refused \(code)"
    case .failed(.interrupted): return "failed, interrupted"
    }
}
enum BandEvent { case reply(Data), silence, resume }
/// Every step the exchange asks for, "-" for a message it leaves alone, then whether the connection
/// can be used on. The events run out when the session ends.
func conversation(_ exchange: BandExchange, _ events: [BandEvent]) -> [String] {
    var out: [String] = []
    func add(_ step: BandExchange.Step?) {
        switch step {
        case .send(let command)?: out.append(hex(command))
        case .pause(let seconds)?: out.append("pause \(Int(seconds))")
        case .finish?: out.append("finish")
        case nil: out.append("-")
        }
    }
    add(exchange.start())
    for event in events {
        switch event {
        case .reply(let data): add(exchange.receive(PBMessage(data)!))
        case .silence: add(exchange.timedOut())
        case .resume: add(exchange.resume())
        }
    }
    out.append(exchange.answeredAll ? "keep" : "drop")
    exchange.close()
    exchange.close()
    return out
}
// goals.swift: body details, daily goals and the goal alert (docs/BODY-GOALS.md).
monitoring.merge(goalVectors()) { $1 }
/// The conversation, then the end: the faces it reports and the result.
func faceRun(_ change: MiWatchFaces.Change?, _ events: [BandEvent]) -> [String] {
    var ends: [String] = []
    let exchange = MiWatchFaces.exchange(change) { faces, result in
        ends.append((faces.map { $0.map { $0.id + ($0.isCurrent ? "*" : "") }.joined(separator: " ") } ?? "nil") + ": " + word(result))
    }
    return conversation(exchange, events) + ends
}
let first = threeFaces(showing: "123456789"), second = threeFaces(showing: "234567890123")
let faceTwo = MiWatchFaces.Face(id: "234567890123", name: "数字", isCurrent: false, canDelete: true)
let faceOne = MiWatchFaces.Face(id: "123456789", name: "Halka", isCurrent: false, canDelete: true)
let faceGone = MiWatchFaces.Face(id: "999999999", name: "", isCurrent: false, canDelete: true)
let twins = faceList([faceEntry("123456789", "a", current: true, canDelete: false), faceEntry("123456789", "b", current: false, canDelete: true)])
let ownReport = faceReply(1) { $0.string(2, "345678901") }
let watchFaces: [String: Any] = [
    "face_list_cmd": hex(MiWatchFaces.listCommand),
    "face_show_cmd": hex(MiWatchFaces.showCommand("234567890123")),
    "face_delete_cmd": hex(MiWatchFaces.deleteCommand("345678901")),
    "face_list_in": hex(first),
    "face_list_parsed": parsedFaces(first),
    // no name and no flags: neither shown nor deletable
    "face_list_bare": parsedFaces(faceList([faceEntry("123456789", nil, current: nil, canDelete: nil)])),
    "face_list_empty": parsedFaces(faceList([])),
    "face_list_bad": [parsedFaces(faceReply(0)), parsedFaces(faceReply(0) { $0.varint(4, 1) }), parsedFaces(twins),
                      parsedFaces(faceList([faceEntry(nil, "x", current: true, canDelete: false)])),
                      parsedFaces(faceList([faceEntry("", "x", current: true, canDelete: false)])),
                      parsedFaces(faceReply(0) { $0.bytes(1, Data([0x0A, 0x05, 0x01])) })],
    "face_answers": [faceAck(1, 1), faceAck(1, 0), faceAck(1, 7), faceReply(2, status: 3), faceReply(1, status: 0), faceReply(1), ownReport]
        .map { word(MiWatchFaces.answer(PBMessage($0)!)) },
    "face_summary": MiWatchFaces.summary(PBMessage(first)!) ?? [],
    "face_run_read": faceRun(nil, [.reply(first)]),
    "face_run_show": faceRun(.show(faceTwo), [.reply(first), .reply(faceAck(1, 1)), .resume, .reply(second)]),
    // the band's own report, an answer to something else and a stray list count for nothing
    "face_run_strays": faceRun(.show(faceTwo), [.reply(ownReport), .reply(first), .reply(ownReport), .reply(faceAck(2, 1)), .reply(second),
                                                .reply(faceAck(1, 1)), .reply(second), .resume, .reply(first)]),
    "face_run_show_refused": faceRun(.show(faceTwo), [.reply(first), .reply(faceAck(1, 0)), .resume, .reply(first)]),
    "face_run_show_error": faceRun(.show(faceTwo), [.reply(first), .reply(faceReply(1, status: 4)), .resume, .reply(first)]),
    "face_run_show_silent": faceRun(.show(faceTwo), [.reply(first), .silence, .reply(first)]),
    "face_run_show_silent_done": faceRun(.show(faceTwo), [.reply(first), .silence, .reply(second)]),
    "face_run_show_already": faceRun(.show(faceTwo), [.reply(second)]),
    "face_run_delete": faceRun(.delete(faceTwo), [.reply(first), .reply(faceAck(2, 1)), .resume, .reply(threeFaces(showing: "123456789", without: "234567890123"))]),
    "face_run_delete_kept": faceRun(.delete(faceTwo), [.reply(first), .reply(faceAck(2, 1)), .resume, .reply(first)]),
    // the page's list was old: shown now, built in, no longer there, not to be told apart
    "face_run_delete_shown": faceRun(.delete(faceTwo), [.reply(second)]),
    "face_run_delete_builtin": faceRun(.delete(faceOne), [.reply(second)]),
    "face_run_delete_gone": faceRun(.delete(faceGone), [.reply(first)]),
    "face_run_delete_twins": faceRun(.delete(faceOne), [.reply(twins)]),
    "face_run_read_silent": faceRun(.delete(faceTwo), [.silence]),
    "face_run_read_error": faceRun(.delete(faceTwo), [.reply(faceReply(0, status: 1))]),
    "face_run_lost_before": faceRun(.delete(faceTwo), []),
    "face_run_lost_sent": faceRun(.delete(faceTwo), [.reply(first)]),
    "face_run_lost_answered": faceRun(.delete(faceTwo), [.reply(first), .reply(faceAck(2, 1))]),
    "face_run_reread_silent": faceRun(.delete(faceTwo), [.reply(first), .reply(faceAck(2, 1)), .resume, .silence]),
]

// Alarms (docs/ALARMS.md), all made up. `more` adds what Freeband doesn't know: seconds in the time,
// a label and a field 9 in the details, a field 3 next to them.
func alarmEntry(_ id: UInt64?, _ hour: UInt64?, _ minute: UInt64?, _ mode: UInt64?, days: UInt64? = nil, on: UInt64? = 1,
                smart: UInt64? = 2, more: Bool = false) -> PBWriter {
    var time = PBWriter()
    if let hour { time.varint(1, hour) }
    if let minute { time.varint(2, minute) }
    if more { time.varint(3, 30) }
    var details = PBWriter()
    details.message(2, time)
    if let mode { details.varint(3, mode) }
    if let days { details.varint(4, days) }
    if let on { details.varint(5, on) }
    if more { details.string(6, "Koşu") }
    if let smart { details.varint(7, smart) }
    if more { details.varint(9, 300) }
    var alarm = PBWriter()
    if let id { alarm.varint(1, id) }
    alarm.message(2, details)
    if more { alarm.varint(3, 8) }
    return alarm
}
func alarmReply(_ subtype: UInt64, status: UInt64? = nil, _ fill: ((inout PBWriter) -> Void)? = nil) -> Data {
    var command = PBWriter()
    command.varint(1, 17)
    command.varint(2, subtype)
    if let fill {
        var payload = PBWriter()
        fill(&payload)
        command.message(19, payload)
    }
    if let status { command.varint(100, status) }
    return command.data
}
func alarmList(_ entries: [PBWriter], limit: UInt64? = 10) -> Data {
    var list = PBWriter()
    for entry in entries { list.message(1, entry) }
    if let limit { list.varint(2, limit) }
    list.varint(3, 1)
    list.varint(4, 1)
    return alarmReply(0) { $0.message(1, list) }
}
/// The same message under a type that has nothing to do with alarms.
func otherType(_ message: Data) -> Data { message.prefix(1) + Data([16]) + message.dropFirst(2) }
func alarmAck(_ subtype: UInt64, _ id: UInt64) -> Data { alarmReply(subtype) { $0.varint(4, id) } }
func word(_ settings: MiAlarms.Settings) -> String {
    "\(settings.hour):\(settings.minute) \(settings.repeats) \(settings.isOn ? "on" : "off")" + (settings.isSmart ? " smart" : "")
}
func word(_ list: MiAlarms.List?) -> String {
    guard let list else { return "nil" }
    return "[" + list.alarms.map { "\($0.id)=" + word($0.settings) }.joined(separator: "; ") + "] of " + (list.limit.map { "\($0)" } ?? "?")
}
func parsedAlarms(_ data: Data) -> String { word(PBMessage(data).flatMap(MiAlarms.list)) }
func word(_ result: MiAlarms.Result) -> String {
    switch result {
    case .done: return "done"
    case .unchanged(let answer): return "unchanged, " + word(answer)
    case .different(let missing, let unexpected):
        return "different, missing [" + missing.map(word).joined(separator: "; ") + "], unexpected [" + unexpected.map(word).joined(separator: "; ") + "]"
    case .unknown(let answer): return "unknown, " + word(answer)
    case .notSent(let obstacle): return "not sent, \(obstacle)"
    case .failed(.silent): return "failed, silent"
    case .failed(.refused(let code)): return "failed, refused \(code)"
    case .failed(.interrupted): return "failed, interrupted"
    }
}
func alarmSettings(_ hour: Int, _ minute: Int, _ repeats: MiAlarms.Repeat, on: Bool = true, smart: Bool = false) -> MiAlarms.Settings {
    MiAlarms.Settings(hour: hour, minute: minute, repeats: repeats, isOn: on, isSmart: smart)
}
/// The page showed `seen`. The conversation, then the ids of the list it reports and the result.
func alarmRun(_ change: MiAlarms.Change?, seen: Data, _ events: [BandEvent]) -> [String] {
    var ends: [String] = []
    let exchange = MiAlarms.exchange(change, seen: PBMessage(seen).flatMap(MiAlarms.list)?.alarms ?? []) { list, result in
        ends.append((list.map { $0.alarms.map { "\($0.id)" }.joined(separator: " ") } ?? "nil") + ": " + word(result))
    }
    return conversation(exchange, events) + ends
}
let workAlarm = alarmEntry(0, 7, 30, 5, days: 31, smart: 1)
let nightAlarm = alarmEntry(2, 0, 5, 0, on: 0, more: true)
let lateAlarm = alarmEntry(5, 23, 59, 1)
let threeAlarms = alarmList([nightAlarm, workAlarm, lateAlarm])
let shownAlarms = MiAlarms.list(PBMessage(threeAlarms)!)!.alarms
let night = shownAlarms[0], work = shownAlarms[1], late = shownAlarms[2]
let newAlarm = alarmSettings(6, 45, .days(5), smart: true)
let newEntry = alarmEntry(1, 6, 45, 5, days: 5, smart: 1)
let withNew = alarmList([nightAlarm, newEntry, workAlarm, lateAlarm])
/// The work alarm at 08:00 instead.
let later = alarmSettings(8, 0, .days(31), smart: true)
let workLater = alarmList([nightAlarm, alarmEntry(0, 8, 0, 5, days: 31, smart: 1), lateAlarm])
/// The command an edit of the night alarm, the one with unknown fields, sends.
func nightEdit(_ change: (inout MiAlarms.Settings) -> Void) -> String {
    var settings = night.settings
    change(&settings)
    return alarmRun(.edit(night, settings), seen: threeAlarms, [.reply(threeAlarms)])[1]
}
let englishDays: [String] = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Locale(identifier: "en_US")
    return calendar.weekdaySymbols
}()
let alarmCommands: [String: Any] = [
    "alarm_list_cmd": hex(MiAlarms.listCommand),
    "alarm_add_cmds": [alarmSettings(0, 0, .once, smart: true), alarmSettings(0, 5, .daily), alarmSettings(23, 59, .once, on: false), newAlarm]
        .map { hex(MiAlarms.addCommand($0)) },
    "alarm_add_days": (0..<7).map { hex(MiAlarms.addCommand(alarmSettings(12, 0, .days(1 << $0)))) },
    "alarm_delete_cmds": [0, 300].map { hex(MiAlarms.deleteCommand($0)) },
    "alarm_repeats_on": [0, 1, 64, 96, 126, 127, 128, -1].map { MiAlarms.repeats(on: $0).map { "\($0)" } ?? "nil" },
    "alarm_week": (1...7).map { MiAlarms.week(from: $0).map { "\($0)" }.joined() },
    "alarm_day_names": (0..<7).map { englishDays[MiAlarms.nameIndex($0)] },
    "alarm_edit_time": nightEdit { $0.hour = 6; $0.minute = 0 },
    "alarm_edit_days": nightEdit { $0.repeats = .days(64) },
    "alarm_edit_daily": nightEdit { $0.repeats = .daily },
    "alarm_edit_on": nightEdit { $0.isOn = true },
    "alarm_edit_smart": nightEdit { $0.isSmart = true },
    "alarm_edit_all": nightEdit { $0 = alarmSettings(23, 0, .days(3), smart: true) },
    "alarm_edit_nothing": nightEdit { _ in },
    // days go away with a repeat that has none; smart off is 2, not a missing field
    "alarm_edit_work": alarmRun(.edit(work, alarmSettings(7, 30, .once)), seen: threeAlarms, [.reply(threeAlarms)])[1],
]
func oneAlarm(_ entry: PBWriter) -> String { parsedAlarms(alarmList([entry])) }
var bareTwice = alarmEntry(1, 7, 0, 1); bareTwice.varint(1, 2)
var hoursTwice = PBWriter(); hoursTwice.varint(1, 7); hoursTwice.varint(2, 0); hoursTwice.varint(1, 8)
var twiceDetails = PBWriter(); twiceDetails.message(2, hoursTwice); twiceDetails.varint(3, 1); twiceDetails.varint(5, 1)
var twoHours = PBWriter(); twoHours.varint(1, 1); twoHours.message(2, twiceDetails)
var onTwice = PBWriter(); onTwice.varint(1, 1); onTwice.bytes(2, d("1204080710001801280128003802"))
let bandRepeats: [(UInt64, UInt64?)] = [(0, nil), (0, 64), (1, nil), (2, nil), (3, nil), (4, nil), (5, 1), (5, 64), (5, 127), (5, 0), (5, nil),
                                         (5, 128), (6, 2), (15, nil)]
let bandSmart: [UInt64?] = [1, 2, 0, 3, nil]
let alarmLists: [String: Any] = [
    "alarm_list_in": hex(threeAlarms),
    "alarm_list_parsed": parsedAlarms(threeAlarms),
    "alarm_list_empty": parsedAlarms(alarmList([])),
    "alarm_list_no_limit": parsedAlarms(alarmList([lateAlarm], limit: nil)),
    // the frame a Band 10 sent (GB#6596), with made-up times
    "alarm_list_band10": parsedAlarms(d("081110009a012e0a2c0a100802120c12040806101e1800280038020a120800120e1204080710001805200328013801100a18012001")),
    "alarm_list_repeats": bandRepeats.map { oneAlarm(alarmEntry(1, 7, 0, $0.0, days: $0.1)) },
    "alarm_list_smart": bandSmart.map { oneAlarm(alarmEntry(1, 7, 0, 1, smart: $0)) },
    "alarm_list_bad": [
        alarmReply(0), alarmReply(0) { $0.varint(1, 1) }, alarmReply(0) { $0.varint(4, 1) }, alarmReply(0) { $0.bytes(1, Data([0x0A, 0x05, 0x01])) },
        alarmReply(0) { $0.bytes(1, Data([0x08, 0x01])) }, alarmList([workAlarm, workAlarm]), alarmList([lateAlarm, bareTwice]),
        alarmList([twoHours]), alarmList([onTwice]), threeFaces(showing: "123456789"), otherType(threeAlarms),
    ].map(parsedAlarms) + [
        alarmEntry(nil, 7, 0, 1), alarmEntry(1, nil, 0, 1), alarmEntry(1, 7, nil, 1), alarmEntry(1, 24, 0, 1), alarmEntry(1, 7, 60, 1),
        alarmEntry(1, 7, 0, nil), alarmEntry(1, 7, 0, 1, on: nil), alarmEntry(1, 7, 0, 1, on: 2),
    ].map(oneAlarm),
    // one that isn't understood spoils the list: it can't be left out without a word
    "alarm_list_one_bad": parsedAlarms(alarmList([workAlarm, alarmEntry(1, 7, 0, nil)])),
    "alarm_summary": MiAlarms.summary(PBMessage(threeAlarms)!) ?? [],
    "alarm_summary_none": MiAlarms.summary(PBMessage(alarmList([alarmEntry(1, 7, 0, nil)]))!) == nil,
    "alarm_answers": [alarmAck(1, 1), alarmAck(1, 0), alarmReply(1), alarmReply(1, status: 0), alarmReply(1, status: 4), alarmReply(1) { $0.varint(8, 3) }]
        .map { word(MiAlarms.answer(PBMessage($0)!, to: .add(newAlarm))) },
    "alarm_answers_edit": [alarmAck(2, 0), alarmAck(5, 0), alarmAck(5, 2), alarmReply(5), alarmReply(2, status: 5)]
        .map { word(MiAlarms.answer(PBMessage($0)!, to: .edit(work, later))) },
]
let ask = BandEvent.reply(threeAlarms)
let tenAlarms = alarmList((0..<10).map { alarmEntry($0, 7, $0, 1) })
let nineAlarms = alarmList((0..<9).map { alarmEntry($0, 7, $0, 1) })
let add = MiAlarms.Change.add(newAlarm), edit = MiAlarms.Change.edit(work, later), delete = MiAlarms.Change.delete(work)
let alarmRuns: [String: Any] = [
    "alarm_run_read": alarmRun(nil, seen: alarmList([]), [ask]),
    "alarm_run_read_bad": alarmRun(nil, seen: alarmList([]), [.reply(alarmReply(0))]),
    "alarm_run_read_silent": alarmRun(add, seen: threeAlarms, [.silence]),
    "alarm_run_read_error": alarmRun(add, seen: threeAlarms, [.reply(alarmReply(0, status: 1))]),
    "alarm_run_add": alarmRun(add, seen: threeAlarms, [ask, .reply(alarmAck(1, 1)), .resume, .reply(withNew)]),
    // 17/5 is no answer to an add, nor to the question
    "alarm_run_add_strays": alarmRun(add, seen: threeAlarms, [.reply(alarmAck(5, 0)), ask, .reply(alarmAck(5, 1)), .reply(alarmAck(2, 1)), ask,
                                                             .reply(alarmAck(1, 1)), ask, .resume, .reply(alarmAck(1, 1)), .reply(withNew)]),
    "alarm_run_add_ninth": alarmRun(add, seen: nineAlarms, [.reply(nineAlarms)]),
    "alarm_run_add_kept_out": alarmRun(add, seen: threeAlarms, [ask, .reply(alarmReply(1) { $0.varint(8, 1) }), .resume, ask]),
    "alarm_run_add_yes_only": alarmRun(add, seen: threeAlarms, [ask, .reply(alarmAck(1, 1)), .resume, ask]),
    "alarm_run_add_silent": alarmRun(add, seen: threeAlarms, [ask, .silence, ask]),
    "alarm_run_add_silent_done": alarmRun(add, seen: threeAlarms, [ask, .silence, .reply(withNew)]),
    // the band numbers its alarms anew, saves another time, or loses one on the way
    "alarm_run_add_renumbered": alarmRun(add, seen: threeAlarms, [ask, .reply(alarmAck(1, 0)), .resume, .reply(alarmList([
        alarmEntry(0, 6, 45, 5, days: 5, smart: 1), alarmEntry(1, 0, 5, 0, on: 0), alarmEntry(2, 7, 30, 5, days: 31, smart: 1), alarmEntry(3, 23, 59, 1)]))]),
    "alarm_run_add_other_time": alarmRun(add, seen: threeAlarms, [ask, .reply(alarmAck(1, 1)), .resume, .reply(alarmList([nightAlarm, alarmEntry(1, 6, 30, 0, on: 0), workAlarm, lateAlarm]))]),
    "alarm_run_add_not_smart": alarmRun(add, seen: threeAlarms, [ask, .reply(alarmAck(1, 1)), .resume, .reply(alarmList([nightAlarm, alarmEntry(1, 6, 45, 5, days: 5), workAlarm, lateAlarm]))]),
    "alarm_run_add_loses_one": alarmRun(add, seen: threeAlarms, [ask, .reply(alarmAck(1, 1)), .resume, .reply(alarmList([nightAlarm, newEntry, lateAlarm]))]),
    // nothing may be sent: full, no limit, not understood, or not what the page showed
    "alarm_run_full": alarmRun(add, seen: tenAlarms, [.reply(tenAlarms)]),
    "alarm_run_no_limit": alarmRun(add, seen: alarmList([lateAlarm]), [.reply(alarmList([lateAlarm], limit: nil))]),
    "alarm_run_unreadable": alarmRun(add, seen: threeAlarms, [.reply(alarmList([workAlarm, alarmEntry(1, 7, 0, nil)]))]),
    "alarm_run_changed_gone": alarmRun(delete, seen: threeAlarms, [.reply(alarmList([nightAlarm, lateAlarm]))]),
    "alarm_run_changed_new": alarmRun(edit, seen: threeAlarms, [.reply(withNew)]),
    "alarm_run_changed_off": alarmRun(edit, seen: threeAlarms, [.reply(alarmList([nightAlarm, alarmEntry(0, 7, 30, 5, days: 31, on: 0, smart: 1), lateAlarm]))]),
    // as many alarms as before, but another one than the chosen one is set anew
    "alarm_run_changed_other": [add, edit, delete].map {
        alarmRun($0, seen: threeAlarms, [.reply(alarmList([nightAlarm, workAlarm, alarmEntry(5, 22, 0, 1)]))]).joined(separator: " | ")
    },
    // messages of another type are left alone, whatever they look like
    "alarm_run_other_type": alarmRun(add, seen: threeAlarms, [.reply(otherType(threeAlarms)), ask, .reply(otherType(alarmAck(1, 1))), .reply(alarmAck(1, 1)),
                                                             .resume, .reply(otherType(withNew)), .reply(withNew)]),
    // another alarm under the same number
    "alarm_run_changed_number": alarmRun(delete, seen: threeAlarms, [.reply(alarmList([alarmEntry(0, 0, 5, 0, on: 0), alarmEntry(2, 7, 30, 5, days: 31, smart: 1), lateAlarm]))]),
    "alarm_run_never_seen": alarmRun(delete, seen: alarmList([nightAlarm, lateAlarm]), [.reply(alarmList([nightAlarm, lateAlarm]))]),
    // the order doesn't matter, nor what Freeband doesn't know: the fresh list's own goes back
    "alarm_run_reordered": alarmRun(edit, seen: threeAlarms, [.reply(alarmList([lateAlarm, alarmEntry(0, 7, 30, 5, days: 31, smart: 1, more: true), nightAlarm]))]),
    "alarm_run_edit": alarmRun(edit, seen: threeAlarms, [ask, .reply(alarmAck(2, 0)), .resume, .reply(workLater)]),
    "alarm_run_edit_five": alarmRun(edit, seen: threeAlarms, [ask, .reply(alarmAck(5, 0)), .resume, .reply(workLater)]),
    "alarm_run_edit_strays": alarmRun(edit, seen: threeAlarms, [.reply(alarmAck(5, 0)), ask, .reply(alarmAck(5, 2)), .reply(alarmAck(1, 0)), .reply(alarmAck(4, 0)),
                                                               .reply(alarmReply(2, status: 0)), .reply(alarmAck(5, 0)), .resume, .reply(alarmAck(5, 0)), .reply(workLater)]),
    "alarm_run_edit_refused": alarmRun(edit, seen: threeAlarms, [ask, .reply(alarmReply(2, status: 3)), .resume, ask]),
    "alarm_run_edit_bare": alarmRun(edit, seen: threeAlarms, [ask, .reply(alarmReply(5)), .resume, ask]),
    "alarm_run_edit_nothing": alarmRun(.edit(work, work.settings), seen: threeAlarms, [ask]),
    // the band added the change as another alarm instead
    "alarm_run_edit_added": alarmRun(edit, seen: threeAlarms, [ask, .reply(alarmAck(2, 0)), .resume, .reply(alarmList([nightAlarm, workAlarm, lateAlarm, alarmEntry(1, 8, 0, 5, days: 31, smart: 1)]))]),
    "alarm_run_delete": alarmRun(delete, seen: threeAlarms, [ask, .reply(alarmReply(4, status: 0)), .resume, .reply(alarmList([nightAlarm, lateAlarm]))]),
    "alarm_run_delete_other": alarmRun(delete, seen: threeAlarms, [ask, .reply(alarmReply(4, status: 0)), .resume, .reply(alarmList([nightAlarm, workAlarm]))]),
    "alarm_run_delete_kept": alarmRun(delete, seen: threeAlarms, [ask, .reply(alarmReply(4, status: 0)), .resume, ask]),
    "alarm_run_lost_before": alarmRun(delete, seen: threeAlarms, []),
    "alarm_run_lost_sent": alarmRun(delete, seen: threeAlarms, [ask]),
    "alarm_run_lost_answered": alarmRun(delete, seen: threeAlarms, [ask, .reply(alarmReply(4, status: 0))]),
    "alarm_run_reread_silent": alarmRun(delete, seen: threeAlarms, [ask, .reply(alarmReply(4, status: 0)), .resume, .silence]),
    "alarm_run_reread_bad": alarmRun(delete, seen: threeAlarms, [ask, .reply(alarmReply(4, status: 0)), .resume, .reply(alarmReply(0))]),
]
let alarmVectors = alarmCommands.merging(alarmLists) { $1 }.merging(alarmRuns) { $1 }

// Do Not Disturb (docs/DO-NOT-DISTURB.md), all made up. `more` adds what Freeband doesn't know:
// seconds in a time, and a field 9 and a field 10 in the setting.
func dndTime(_ hour: UInt64?, _ minute: UInt64?, more: Bool = false) -> PBWriter {
    var time = PBWriter()
    if let hour { time.varint(1, hour) }
    if let minute { time.varint(2, minute) }
    if more { time.varint(3, 30) }
    return time
}
func dndBody(_ mode: UInt64?, start: PBWriter? = nil, end: PBWriter? = nil, days: UInt64? = nil, stamp: UInt64? = nil, more: Bool = false) -> PBWriter {
    var setting = PBWriter()
    if let mode { setting.varint(1, mode) }
    if let start { setting.message(2, start) }
    if let end { setting.message(3, end) }
    if let days { setting.varint(4, days) }
    if let stamp { setting.varint(5, stamp) }
    if more {
        setting.varint(9, 300)
        setting.string(10, "Gece")
    }
    return setting
}
func dndCommand(_ subtype: UInt64, status: UInt64? = nil, _ system: ((inout PBWriter) -> Void)? = nil) -> Data {
    var command = PBWriter()
    command.varint(1, 2)
    command.varint(2, subtype)
    if let system {
        var payload = PBWriter()
        system(&payload)
        command.message(4, payload)
    }
    if let status { command.varint(100, status) }
    return command.data
}
func dndReply(_ setting: PBWriter, subtype: UInt64 = 22, status: UInt64? = nil) -> Data {
    dndCommand(subtype, status: status) { $0.message(11, setting) }
}
func dndTimes(_ mode: UInt64, _ from: (UInt64, UInt64), _ to: (UInt64, UInt64), more: Bool = true) -> PBWriter {
    dndBody(mode, start: dndTime(from.0, from.1, more: more), end: dndTime(to.0, to.1, more: more), days: 31, stamp: 1_790_000_000, more: more)
}
func word(_ setting: MiDoNotDisturb.Setting?) -> String {
    guard let setting else { return "nil" }
    var text = "\(setting.schedule.mode)"
    if let start = setting.schedule.start { text += " from \(start.hour):\(start.minute)" }
    if let end = setting.schedule.end { text += " to \(end.hour):\(end.minute)" }
    if let days = setting.repeatDays { text += " days \(days)" }
    return text
}
func parsedDnd(_ data: Data) -> String { word(PBMessage(data).flatMap(MiDoNotDisturb.setting)) }
func word(_ result: MiDoNotDisturb.Result) -> String {
    switch result {
    case .done: return "done"
    case .unchanged(let answer): return "unchanged, " + word(answer)
    case .different: return "different"
    case .unknown(let answer): return "unknown, " + word(answer)
    case .notSent(let obstacle): return "not sent, \(obstacle)"
    case .notShared: return "not shared"
    case .failed(.silent): return "failed, silent"
    case .failed(.refused(let code)): return "failed, refused \(code)"
    case .failed(.interrupted): return "failed, interrupted"
    }
}
/// The page showed the setting in `seen`. The conversation, then what it reports and the result.
func dndRun(_ change: MiDoNotDisturb.Change?, seen: Data?, _ events: [BandEvent]) -> [String] {
    var ends: [String] = []
    let shown = seen.flatMap { PBMessage($0) }.flatMap(MiDoNotDisturb.setting)?.schedule
    let exchange = MiDoNotDisturb.exchange(change, seen: shown) { setting, result in
        ends.append(word(setting) + ": " + word(result))
    }
    return conversation(exchange, events) + ends
}
func dndSent(_ change: MiDoNotDisturb.Change, _ reply: Data) -> String {
    PBMessage(reply).flatMap { MiDoNotDisturb.command(change, for: $0) }.map(hex) ?? "nil"
}
func clock(_ hour: Int, _ minute: Int) -> MiSchedule.Time { MiSchedule.Time(hour: hour, minute: minute) }

let dndNight = dndReply(dndTimes(1, (22, 0), (7, 0)))
let dndOff = dndReply(dndTimes(2, (22, 0), (7, 0)))
let dndAllDay = dndReply(dndTimes(0, (22, 0), (7, 0)))
let dndSmart = dndReply(dndTimes(3, (22, 0), (7, 0)))
let dndLater = dndReply(dndTimes(1, (23, 30), (0, 15)))
let dndBare = dndReply(dndBody(2))
let dndDaysOnly = dndReply(dndBody(2, days: 96))
let toNight = MiDoNotDisturb.Change.schedule(start: clock(22, 0), end: clock(7, 0))
let toLater = MiDoNotDisturb.Change.schedule(start: clock(23, 30), end: clock(0, 15))
var dndTwiceMode = dndBody(1, start: dndTime(22, 0), end: dndTime(7, 0)); dndTwiceMode.varint(1, 2)
var dndTwiceStart = dndBody(1, start: dndTime(22, 0), end: dndTime(7, 0)); dndTwiceStart.message(2, dndTime(21, 0))
var dndTwiceDays = dndBody(2, days: 1); dndTwiceDays.varint(4, 2)
var dndTwiceStamp = dndBody(2, stamp: 1); dndTwiceStamp.varint(5, 2)
var dndTwiceHour = dndTime(22, 0); dndTwiceHour.varint(1, 21)
var dndModeBytes = PBWriter(); dndModeBytes.bytes(1, Data([2]))
var dndStartNumber = dndBody(2); dndStartNumber.varint(2, 22)
var dndDaysBytes = dndBody(2); dndDaysBytes.bytes(4, Data([31]))
var dndStampBytes = dndBody(2); dndStampBytes.bytes(5, Data([1]))
let dndVectors: [String: Any] = [
    "dnd_read_cmd": hex(MiDoNotDisturb.readCommand),
    // from a band that sent only the mode, a schedule and off again
    "dnd_cmd_plain": [dndSent(toNight, dndBare), dndSent(.off, dndReply(dndBody(1, start: dndTime(22, 0), end: dndTime(7, 0))))],
    // the band's own bytes with only the mode replaced
    "dnd_cmd_modes": [dndSent(.off, dndNight), dndSent(.on, dndNight), dndSent(.smart, dndOff)],
    // new times keep the seconds, the days, the stamp and the unknown fields; over midnight, and from midnight
    "dnd_cmd_times": [dndSent(toLater, dndOff), dndSent(.schedule(start: clock(0, 0), end: clock(12, 5)), dndNight)],
    // times the band didn't send go to the end, after what it did send
    "dnd_cmd_added": dndSent(toLater, dndDaysOnly),
    // only one of the two times changes
    "dnd_cmd_end_only": dndSent(.schedule(start: clock(22, 0), end: clock(6, 30)), dndNight),
    "dnd_cmd_unreadable": [dndSent(.off, dndCommand(22)), dndSent(.off, dndReply(dndBody(4))), dndSent(.off, dndReply(dndBody(1), subtype: 23))],
    "dnd_parsed": [dndReply(dndBody(0)), dndBare, dndReply(dndBody(3)), dndNight, dndOff, dndLater, dndDaysOnly,
                   dndReply(dndBody(2, start: dndTime(22, 0))), dndReply(dndBody(1, start: dndTime(0, 0), end: dndTime(23, 59))),
                   // something else in system beside the setting is left aside
                   dndCommand(22, status: 0) { $0.varint(5, 1); $0.message(11, dndBody(0)) }].map(parsedDnd),
    "dnd_bad": [
        dndCommand(22), dndCommand(22) { $0.message(7, dndBody(2)) }, dndCommand(22) { $0.message(11, dndBody(2)); $0.message(11, dndBody(2)) },
        dndBare + dndBare.dropFirst(4), dndCommand(22) { $0.varint(11, 2) }, dndCommand(22) { $0.bytes(11, Data([0x0A, 0x05, 0x01])) },
        dndReply(dndBody(nil, start: dndTime(22, 0), end: dndTime(7, 0))), dndReply(dndBody(4)), dndReply(dndTwiceMode), dndReply(dndModeBytes),
        dndReply(dndBody(1)), dndReply(dndBody(1, start: dndTime(22, 0))), dndReply(dndBody(1, end: dndTime(7, 0))),
        dndReply(dndBody(2, start: dndTime(nil, 0))), dndReply(dndBody(2, start: dndTime(22, nil))), dndReply(dndBody(2, start: dndTime(24, 0))),
        dndReply(dndBody(2, end: dndTime(7, 60))), dndReply(dndBody(2, start: dndTwiceHour)), dndReply(dndStartNumber), dndReply(dndTwiceStart),
        dndReply(dndTwiceDays), dndReply(dndTwiceStamp), dndReply(dndDaysBytes), dndReply(dndStampBytes),
        dndReply(dndBody(2), subtype: 23), otherType(dndBare),
    ].map(parsedDnd),
    "dnd_answers": [dndCommand(23, status: 0), dndCommand(23, status: 3), dndCommand(23), dndReply(dndBody(2), subtype: 23),
                    dndReply(dndBody(2), subtype: 23, status: 0), dndCommand(23) { $0.varint(5, 1) }]
        .map { word(MiDoNotDisturb.answer(PBMessage($0)!)) },
]
let dndYes = BandEvent.reply(dndCommand(23, status: 0))
/// What the band sends when the setting is changed on it.
let dndNews = BandEvent.reply(dndReply(dndBody(2), subtype: 23))
let dndRuns: [String: Any] = [
    "dnd_run_read": dndRun(nil, seen: nil, [.reply(dndNight)]),
    "dnd_run_read_bad": dndRun(nil, seen: nil, [.reply(dndCommand(22))]),
    "dnd_run_read_silent": dndRun(.off, seen: dndNight, [.silence, .silence]),
    // no answer to the question, but one to the check: this band doesn't share the setting
    "dnd_run_not_shared": dndRun(nil, seen: nil, [.silence, dndNews, .reply(dndCommand(1))]),
    "dnd_run_lost_checking": dndRun(nil, seen: nil, [.silence]),
    "dnd_run_read_refused": dndRun(.off, seen: dndNight, [.reply(dndCommand(22, status: 1))]),
    "dnd_run_off": dndRun(.off, seen: dndNight, [.reply(dndNight), dndYes, .resume, .reply(dndOff)]),
    "dnd_run_on": dndRun(.on, seen: dndOff, [.reply(dndOff), dndYes, .resume, .reply(dndAllDay)]),
    "dnd_run_smart": dndRun(.smart, seen: dndOff, [.reply(dndOff), dndYes, .resume, .reply(dndSmart)]),
    "dnd_run_schedule": dndRun(toNight, seen: dndOff, [.reply(dndOff), dndYes, .resume, .reply(dndNight)]),
    "dnd_run_midnight": dndRun(toLater, seen: dndOff, [.reply(dndOff), dndYes, .resume, .reply(dndLater)]),
    "dnd_run_new_times": dndRun(toLater, seen: dndNight, [.reply(dndNight), dndYes, .resume, .reply(dndLater)]),
    // the band's own news of a change is no answer: before the question's answer, and after the change
    "dnd_run_news": dndRun(.off, seen: dndNight, [dndNews, .reply(dndNight), dndNews, dndYes, dndNews, .resume, dndNews, .reply(dndOff)]),
    "dnd_run_news_only": dndRun(.off, seen: dndNight, [.reply(dndNight), dndNews, .silence, .reply(dndOff)]),
    "dnd_run_refused": dndRun(.off, seen: dndNight, [.reply(dndNight), .reply(dndCommand(23, status: 3)), .resume, .reply(dndNight)]),
    "dnd_run_bare": dndRun(.off, seen: dndNight, [.reply(dndNight), .reply(dndCommand(23)), .resume, .reply(dndNight)]),
    // no answer to the change: asked again, and the connection stays
    "dnd_run_silent": dndRun(.off, seen: dndNight, [.reply(dndNight), .silence, .reply(dndNight)]),
    "dnd_run_silent_done": dndRun(.off, seen: dndNight, [.reply(dndNight), .silence, .reply(dndOff)]),
    // the band says yes and does something else
    "dnd_run_other_mode": dndRun(.off, seen: dndNight, [.reply(dndNight), dndYes, .resume, .reply(dndAllDay)]),
    "dnd_run_other_time": dndRun(toLater, seen: dndOff, [.reply(dndOff), dndYes, .resume, .reply(dndReply(dndTimes(1, (23, 30), (1, 15))))]),
    "dnd_run_old_time": dndRun(toLater, seen: dndOff, [.reply(dndOff), dndYes, .resume, .reply(dndNight)]),
    // off may come back without the times
    "dnd_run_times_gone": dndRun(.off, seen: dndNight, [.reply(dndNight), dndYes, .resume, .reply(dndBare)]),
    // nothing may or needs to go out
    "dnd_run_already": dndRun(.off, seen: dndOff, [.reply(dndOff)]),
    "dnd_run_changed_mode": dndRun(.on, seen: dndNight, [.reply(dndOff)]),
    "dnd_run_changed_time": dndRun(.off, seen: dndNight, [.reply(dndLater)]),
    "dnd_run_never_seen": dndRun(.off, seen: nil, [.reply(dndNight)]),
    "dnd_run_unreadable": dndRun(.off, seen: dndNight, [.reply(dndReply(dndBody(4)))]),
    // days and stamp may move without the user's doing
    "dnd_run_other_days": dndRun(.off, seen: dndNight, [.reply(dndReply(dndBody(1, start: dndTime(22, 0), end: dndTime(7, 0), days: 1))), dndYes, .resume, .reply(dndBare)]),
    "dnd_run_other_type": dndRun(.off, seen: dndNight, [.reply(otherType(dndNight)), .reply(dndNight), .reply(otherType(dndCommand(23, status: 0))), dndYes,
                                                       .resume, .reply(otherType(dndOff)), .reply(dndOff)]),
    "dnd_run_lost_before": dndRun(.off, seen: dndNight, []),
    "dnd_run_lost_sent": dndRun(.off, seen: dndNight, [.reply(dndNight)]),
    "dnd_run_lost_answered": dndRun(.off, seen: dndNight, [.reply(dndNight), dndYes]),
    "dnd_run_reread_silent": dndRun(.off, seen: dndNight, [.reply(dndNight), dndYes, .resume, .silence, .silence]),
    "dnd_run_reread_not_shared": dndRun(.off, seen: dndNight, [.reply(dndNight), dndYes, .resume, .silence, .reply(dndCommand(1))]),
    "dnd_run_reread_bad": dndRun(.off, seen: dndNight, [.reply(dndNight), dndYes, .resume, .reply(dndCommand(22))]),
    "dnd_run_reread_refused": dndRun(.off, seen: dndNight, [.reply(dndNight), dndYes, .resume, .reply(dndCommand(22, status: 2))]),
]

// Weather (docs/WEATHER.md): made-up weather for two well-known cities, fetched on 2026-12-25 at 11:07:59 UTC.
let utc = TimeZone(secondsFromGMT: 0)!, istanbul = TimeZone(identifier: "Europe/Istanbul")!
let noon = Date(timeIntervalSince1970: 1_798_196_879)
let tromso = WeatherCity(id: 3_133_895, name: "Tromsø", region: "Troms, Norway", latitude: 69.6489, longitude: 18.95508)
let ankara = WeatherCity(id: 323_786, name: "Ankara", region: "Türkiye", latitude: 39.91987, longitude: 32.85427)
let coldCodes = [0, 71, 1, 2, 45, 63, 95, 99, 3]
func coldHour(_ n: Int) -> WeatherReport.Hour {
    let count = Double(n)
    return WeatherReport.Hour(start: noon.addingTimeInterval(count * 3600), temperature: 1.5 - count, code: n % 2 == 0 ? 3 : 85,
                              windSpeed: count, windDirection: count * 15)
}
func coldDay(_ n: Int) -> WeatherReport.Day {
    let count = Double(n)
    let start: Double = 1_798_156_800 + (count - 1) * 86_400
    let sunrise: Date? = n < 4 ? nil : Date(timeIntervalSince1970: start + 36_000)
    let sunset: Date? = n < 4 ? nil : Date(timeIntervalSince1970: start + 40_000)
    return WeatherReport.Day(date: 20_811 + n, highest: 2.4 - count, lowest: -3.5 - count * 10, code: coldCodes[n], sunrise: sunrise, sunset: sunset)
}
/// Nine days from yesterday on, no sun on the first four, and 24 hours: more than may be sent.
let coldNow = WeatherReport.Now(temperature: -12.5, code: 73, humidity: 80.6, windSpeed: 9.4, windDirection: 359.6, uv: 0)
let cold = WeatherReport(fetchedAt: noon, now: coldNow, hours: (0..<24).map(coldHour), days: (0..<9).map(coldDay))
/// The same with air quality for now, the first hours and the days from today, one of each missing.
let aired = cold.adding(AirQuality(now: 151, hours: Dictionary(uniqueKeysWithValues: [(0, 0), (1, 50), (2, 51), (3, 101), (4, 201), (5, 301)]
                                       .map { (Int(noon.timeIntervalSince1970) + $0.0 * 3600, $0.1) }),
                                   days: [20_812: 100, 20_813: 150, 20_814: 200, 20_815: 300]))
/// The band's answer in the weather's field, or without a payload.
func weatherReply(_ subtype: UInt64, status: UInt64? = nil, _ fill: ((inout PBWriter) -> Void)? = nil) -> Data {
    var weather = PBWriter(), command = PBWriter()
    command.varint(1, 10)
    command.varint(2, subtype)
    if let fill {
        fill(&weather)
        command.message(12, weather)
    }
    if let status { command.varint(100, status) }
    return command.data
}
func placeList(_ places: [(String, String)]) -> PBWriter {
    var list = PBWriter()
    for (code, name) in places {
        var place = PBWriter()
        place.string(1, code)
        place.string(2, name)
        // A field Freeband doesn't know: it has to go back with the place.
        if code == "accu:7" { place.varint(9, 5) }
        list.message(1, place)
    }
    return list
}
func has(_ places: (String, String)...) -> Data { weatherReply(5, status: 0) { $0.message(4, placeList(places)) } }
let itsCity = ("accu:3133895", "Tromsø"), itsOld = ("accu:323786", "Ankara"), theirs = ("accu:7", "Oslo")
func codes(_ data: Data) -> String { MiWeather.places(PBMessage(data)!).map { $0.map(\.code).joined(separator: " ") } ?? "nil" }

enum WeatherEvent { case reply(Data), silence }
var weatherLog: [String] = []
/// Every step ("-" for a message left alone; the four weather messages are "weather"), the log's
/// lines in brackets, then the end.
func weatherRun(old: Set<String> = [], _ events: [WeatherEvent]) -> [String] {
    var out: [String] = [], ends: [String] = []
    let push = WeatherPush(cold, tromso, fahrenheit: false, old: old, zone: utc) { ends.append("\($0) \($0.arrived)") }
    let weather = [MiWeather.settings(fahrenheit: false), MiWeather.current(cold, tromso, zone: utc),
                   MiWeather.daily(cold, tromso, zone: utc), MiWeather.hourly(cold, tromso, zone: utc)]
    func add(_ step: WeatherPush.Step?) {
        let notes = push.takeNotes()
        out += notes.map { "[\($0)]" }
        weatherLog += notes
        switch step {
        case .send(let commands, let wait)?:
            out.append((commands == weather ? "weather" : commands.map(hex).joined(separator: " ")) + " \(Int(wait))")
            weatherLog += commands.map(BandLogText.text)
        case .finish?: out.append("finish")
        case nil: out.append("-")
        }
    }
    add(push.start())
    for event in events {
        switch event {
        case .reply(let data):
            weatherLog.append(BandLogText.text(data))
            add(push.receive(PBMessage(data)!))
        case .silence: add(push.timedOut())
        }
    }
    push.close()
    push.close()
    return out + ends
}
func done(_ subtype: UInt64, _ status: UInt64 = 0) -> WeatherEvent { .reply(weatherReply(subtype, status: status)) }
let taken = [done(10), done(1), done(2), WeatherEvent.silence]

let weatherVectors: [String: Any] = [
    "weather_current": hex(MiWeather.current(cold, tromso, zone: utc)),
    "weather_current_istanbul": hex(MiWeather.current(cold, tromso, zone: istanbul)),
    "weather_daily": hex(MiWeather.daily(cold, tromso, zone: utc)),
    "weather_daily_istanbul": hex(MiWeather.daily(cold, tromso, zone: istanbul)),
    "weather_hourly": hex(MiWeather.hourly(cold, tromso, zone: utc)),
    "weather_air": [MiWeather.current(aired, tromso, zone: utc), MiWeather.daily(aired, tromso, zone: utc),
                    MiWeather.hourly(aired, tromso, zone: utc)].map { hex($0) },
    "weather_settings": [false, true].map { hex(MiWeather.settings(fahrenheit: $0)) },
    "weather_add": hex(MiWeather.add(MiWeather.place(tromso))),
    "weather_conditions": (0...99).map { MiWeather.condition($0) },
    "weather_beaufort": [0, 0.2, 0.3, 1.5, 1.6, 3.3, 3.4, 5.4, 5.5, 7.9, 8, 10.7, 10.8, 13.8, 13.9, 17.1, 17.2, 20.7, 20.8, 24.4, 24.5, 28.4, 28.5, 32.6, 32.7, 90]
        .map { MiWeather.beaufort($0) },
    "weather_time": [utc, istanbul, TimeZone(identifier: "Asia/Kathmandu")!, TimeZone(identifier: "America/St_Johns")!].map { MiWeather.time(noon, $0) },
    // two places; no list; an empty payload; an empty list; then what can't be read
    "weather_places": [has(itsCity, theirs), weatherReply(5, status: 0), weatherReply(5) { _ in }, has(),
                       weatherReply(5) { $0.varint(4, 1) }, weatherReply(5) { $0.varint(3, 1) }, has(("", "x")),
                       weatherReply(5) { $0.bytes(4, Data([0x0A, 0x05, 0x01])) }].map(codes),
    "weather_run_first": weatherRun([.reply(has(itsCity))] + taken),
    "weather_run_new": weatherRun([.reply(has()), done(7), .reply(has(itsCity)), done(0), done(10), done(1), done(2)]),
    "weather_run_behind": weatherRun([.reply(has(theirs)), done(7), .reply(has(theirs, itsCity)), done(6)] + taken),
    "weather_run_other_city": weatherRun(old: ["accu:323786", "accu:3133895"],
                                         [.reply(has(itsOld, theirs)), done(8), done(7), .reply(has(theirs, itsCity)), done(6)] + taken),
    "weather_run_twice": weatherRun([.reply(has(itsCity, theirs, itsCity)), done(8), done(7), .reply(has(theirs, itsCity)), done(6)] + taken),
    "weather_run_no_list": weatherRun([done(5, 1), done(7)] + taken),
    // a request for weather, an answer nobody waits for and another type don't move it
    "weather_run_strays": weatherRun([.reply(weatherReply(3)), done(7), .reply(faceAck(1, 1)), .reply(has(itsCity))] + taken),
    "weather_run_add_there": weatherRun([.reply(has()), done(7, 3), .reply(has(itsCity))] + taken),
    "weather_run_add_silent": weatherRun([.reply(has()), .silence, .reply(has(itsCity))] + taken),
    "weather_run_not_taken": weatherRun([.reply(has(theirs)), done(7, 2), .reply(has(theirs))]),
    "weather_run_silent": weatherRun([.silence]),
    "weather_run_refused": weatherRun([done(5, 4)]),
    "weather_run_unreadable": weatherRun([.reply(weatherReply(5) { $0.varint(4, 1) })]),
    "weather_run_unconfirmed": weatherRun([.reply(has(itsCity)), .silence]),
    "weather_run_no_days": weatherRun([.reply(has(itsCity)), done(10), done(1, 1), done(2, 1), .silence]),
    "weather_run_no_hours": weatherRun([.reply(has(itsCity)), done(10), done(1), done(2, 1), .silence]),
    "weather_run_no_current": weatherRun([.reply(has(itsCity)), done(0, 2), done(10), done(1), done(2)]),
    "weather_run_lost": weatherRun([.reply(has())]),
    "weather_run_lost_sent": weatherRun([.reply(has(itsCity)), done(10)]),
    // what the log says: whole for other types, never the content of a weather message, whole or cut
    "weather_log_text": [has(itsCity, theirs), MiWeather.current(cold, tromso, zone: utc), weatherReply(3), Data(has(itsCity).dropLast(4)),
                         MiWatchFaces.listCommand].map(BandLogText.text),
    "weather_log": weatherLog,
]

// Apps and the file upload (docs/BAND-APPS.md), all made up.
/// A zip without compression, built here from the format (APPNOTE.TXT sections 4.3.7, 4.3.12, 4.3.16).
func storedZip(_ entries: [(String, Data)]) -> Data {
    func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
    func u32(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) + u16(v >> 16 & 0xFFFF) }
    var files = [UInt8](), directory = [UInt8]()
    for (name, body) in entries {
        var crc = CRC32()
        crc.update([UInt8](body))
        let offset = files.count
        let common = u16(20) + u16(0) + u16(0) + u16(0) + u16(0x21) + u32(Int(crc.value)) + u32(body.count) + u32(body.count) + u16(name.utf8.count) + u16(0)
        files += u32(0x0403_4B50) + common + Array(name.utf8) + [UInt8](body)
        directory += u32(0x0201_4B50) + u16(20) + common + u16(0) + u16(0) + u16(0) + u32(0) + u32(offset) + Array(name.utf8)
    }
    let end = u32(0x0605_4B50) + u16(0) + u16(0) + u16(entries.count) + u16(entries.count) + u32(directory.count) + u32(files.count) + u16(0)
    return Data(files + directory + end)
}
let manifestText = #"{"package":"com.example.timer","name":"Tea timer","versionName":"1.2","versionCode":3}"#
let filler = Data((0..<700).map { UInt8($0 % 251) })
func rpk(_ manifest: String, _ more: [(String, Data)] = [("app.js", filler)]) -> Data {
    storedZip([("manifest.json", Data(manifest.utf8))] + more)
}
func readRpk(_ data: Data) -> String {
    do {
        let file = try RpkFile(data)
        return "\(file.package)/\(file.name)/\(file.versionCode)/\(file.data.count)"
    } catch let problem as RpkFile.Problem { return "\(problem)" } catch { return "other" }
}
func withVersion(_ text: String) -> String { readRpk(rpk(#"{"package":"a.b","name":"n","versionCode":"# + text + "}", [])) }
let goodData = rpk(manifestText)
let good = try! RpkFile(goodData)
let packed = d("504b030414000000080000002100037269c8580000007f0000000d0000006d616e69666573742e6a736f6e758a390a80301444ef3275482ba4f502f662f1d15144b3904514f1ee92c2d2f22d37828c9b2c84c1e8ade62936ecd4d5728282135b5bf7f1c19856ef5a3f11a6519829b9442698fefee674a54caba32f99118ffa0bc3f302504b0102140014000000080000002100037269c8580000007f0000000d00000000000000000000008001000000006d616e69666573742e6a736f6e504b050600000000010001003b000000830000000000")
// byte 50 is inside the manifest, past the 30-byte header and the 13-byte name
var wrongCRC = goodData
wrongCRC[wrongCRC.startIndex + 50] ^= 1
var tooLarge = Data(count: RpkFile.sizeLimit + 1)
tooLarge.replaceSubrange(0..<4, with: [0x50, 0x4B, 0x03, 0x04])

func appEntry(_ package: String?, _ name: String?, version: UInt64?, removable: Bool? = true, fingerprint: [UInt8] = [0xAA, 0xBB]) -> PBWriter {
    var entry = PBWriter()
    if let package { entry.string(1, package) }
    entry.bytes(2, Data(fingerprint))
    if let version { entry.varint(3, version) }
    if let removable { entry.bool(4, removable) }
    if let name { entry.string(5, name) }
    return entry
}
func appReply(_ subtype: UInt64, status: UInt64? = nil, _ fill: ((inout PBWriter) -> Void)? = nil) -> Data {
    var command = PBWriter()
    command.varint(1, 20)
    command.varint(2, subtype)
    if let fill {
        var payload = PBWriter()
        fill(&payload)
        command.message(22, payload)
    }
    if let status { command.varint(100, status) }
    return command.data
}
func appList(_ entries: [PBWriter]) -> Data {
    var list = PBWriter()
    for entry in entries { list.message(1, entry) }
    return appReply(0) { $0.message(1, list) }
}
let dice = appEntry("com.example.dice", "Dice", version: 1)
let builtIn = appEntry("com.example.builtin", "Calculator", version: 1, removable: false, fingerprint: [0xCC])
func timer(_ version: UInt64) -> PBWriter { appEntry("com.example.timer", "Tea timer", version: version) }
let listBefore = appList([dice, builtIn]), listAfter = appList([dice, builtIn, timer(3)]), listOld = appList([dice, builtIn, timer(2)])
func parsedApps(_ data: Data) -> String {
    guard let apps = PBMessage(data).flatMap(MiApps.list) else { return "nil" }
    return apps.map { "\($0.package)/\($0.name)/\($0.version)/\($0.canRemove)/\(hex($0.fingerprint))" }.joined(separator: ";")
}
let diceApp = MiApps.App(package: "com.example.dice", fingerprint: Data([0x01]), version: 9, canRemove: true, name: "Dice")
let builtInApp = MiApps.App(package: "com.example.builtin", fingerprint: Data(), version: 1, canRemove: true, name: "Calculator")
let goneApp = MiApps.App(package: "com.example.gone", fingerprint: Data(), version: 1, canRemove: true, name: "Gone")

func word(_ result: MiApps.Result) -> String {
    switch result {
    case .done: return "done"
    case .opened: return "opened"
    case .askedToOpen: return "asked"
    case .openRefused: return "open refused"
    case .stillThere(let answer): return "still there, " + word(answer)
    case .unknown: return "unknown"
    case .notSent(let obstacle): return "not sent, \(obstacle)"
    case .failed(.silent): return "failed, silent"
    case .failed(.refused(let code)): return "failed, refused \(code)"
    case .failed(.interrupted): return "failed, interrupted"
    }
}
func appRun(_ change: MiApps.Change?, _ events: [BandEvent]) -> [String] {
    var ends: [String] = []
    let exchange = MiApps.exchange(change) { apps, result in
        ends.append((apps.map { $0.map(\.package).joined(separator: " ") } ?? "nil") + ": " + word(result))
    }
    var waits: [String] = []
    var out: [String] = []
    // The time allowed for each answer: nil for the usual one.
    func wait() { waits.append(exchange.replyLimit.map { "\(Int($0))" } ?? "-") }
    func add(_ step: BandExchange.Step?) {
        switch step {
        case .send(let command)?: out.append(hex(command)); wait()
        case .pause(let seconds)?: out.append("pause \(Int(seconds))")
        case .finish?: out.append("finish")
        case nil: out.append("-")
        }
    }
    add(exchange.start())
    for event in events {
        switch event {
        case .reply(let data): add(exchange.receive(PBMessage(data)!))
        case .silence: add(exchange.timedOut())
        case .resume: add(exchange.resume())
        }
    }
    out.append(exchange.answeredAll ? "keep" : "drop")
    exchange.close()
    return out + ["waits " + waits.joined(separator: " ")] + ends
}

func massReply(_ md5: Data, status: UInt64? = 0, compress: UInt64? = nil, resume: UInt64? = nil, slice: UInt64? = nil) -> Data {
    var ack = PBWriter()
    ack.bytes(1, md5)
    if let status { ack.varint(2, status) }
    if let compress { ack.varint(3, compress) }
    if let resume { ack.varint(4, resume) }
    if let slice { ack.varint(5, slice) }
    var payload = PBWriter()
    payload.message(2, ack)
    var command = PBWriter()
    command.varint(1, 22)
    command.varint(2, 0)
    command.message(24, payload)
    return command.data
}
func massControl(_ md5: Data, _ op: UInt64) -> Data {
    var control = PBWriter()
    control.varint(1, op)
    control.varint(2, 64)
    control.bytes(3, md5)
    var payload = PBWriter()
    payload.message(3, control)
    var command = PBWriter()
    command.varint(1, 22)
    command.varint(2, 1)
    command.message(24, payload)
    return command.data
}
func startWord(_ data: Data, hint: UInt64 = 0, fallback: UInt64 = 2048, resumes: Bool = false) -> String {
    var upload = FileUpload(type: 64, file: goodData, fallbackSlice: fallback, resumes: resumes)
    let start = upload.begin(PBMessage(data)!, hint: hint)
    return start == .ready ? "ready \(upload.total) of \(upload.slice)" : "\(start)"
}
let goodMD5 = FileUpload(type: 64, file: goodData).md5
/// Every packet's payload, acknowledged a window at a time.
func allParts(type: UInt8, slice: UInt64, resume: UInt64? = nil) -> [String] {
    var upload = FileUpload(type: type, file: goodData, resumes: resume != nil)
    _ = upload.begin(PBMessage(massReply(upload.md5, resume: resume, slice: slice))!, hint: 0)
    var out: [String] = resume == nil ? [] : ["starts at \(upload.percent)"], seq: UInt8 = 254, windows: [Int] = []
    while !upload.complete {
        var sent: [UInt8] = []
        while let payload = upload.next(seq: seq) { out.append(hex(payload)); sent.append(seq); seq &+= 1 }
        windows.append(sent.count)
        guard let last = sent.last, upload.acknowledge(last) else { break }
    }
    return out + ["windows \(windows.map(String.init).joined(separator: " "))", "percent \(upload.percent)"]
}
func windowRun() -> [String] {
    var upload = FileUpload(type: 64, file: goodData)
    _ = upload.begin(PBMessage(massReply(upload.md5, slice: 106))!, hint: 0)
    var out: [String] = []
    func again(_ seqs: [UInt8]?) -> String { seqs.map { $0.map(String.init).joined(separator: " ") } ?? "gave up" }
    for seq: UInt8 in [254, 255, 0, 1, 2] { out.append(upload.next(seq: seq) == nil ? "full" : "part") }
    out.append(again(upload.retry(from: 255)))
    out.append(again(upload.retry(from: 77)))
    out.append("\(upload.acknowledge(0)) \(upload.confirmed)")
    out.append("\(upload.acknowledge(254)) \(upload.confirmed)")
    for _ in 0..<4 { out.append(again(upload.retry())) }
    return out
}

enum InstallEvent { case reply(Data), silence, upload, window, stall, nack(UInt8), ack(UInt8) }
func word(_ stage: BandInstall.Stage) -> String { "\(stage)".components(separatedBy: ".").last! }
func word(_ stop: BandInstall.Stop) -> String {
    switch stop {
    case .silent(let stage): return "silent " + word(stage)
    case .refused(let stage, let code): return "refused \(word(stage)) \(code)"
    case .declined(let code): return "declined \(code)"
    case .unreadable(let stage): return "unreadable " + word(stage)
    case .wrongFile: return "wrong file"
    case .partlyThere: return "partly there"
    case .badSlice: return "bad slice"
    case .cancelled(let op): return "cancelled \(op)"
    case .stalled: return "stalled"
    case .interrupted(let stage): return "interrupted " + word(stage)
    case .notWanted: return "not wanted"
    }
}
func word(_ result: MiApps.InstallResult) -> String {
    switch result {
    case .installed: return "installed"
    case .reportedUnread: return "reported, unread"
    case .reportedMissing: return "reported, missing"
    case .failed(let code): return "failed \(code)"
    case .unknown: return "unknown"
    case .stopped(let stop): return "stopped, " + word(stop)
    }
}
func installRun(_ events: [InstallEvent], progress: Bool = false) -> [String] {
    var ends: [String] = [], steps: [String] = []
    let install = MiApps.install(good, onProgress: { steps.append("\(word($0)) \($1)") }) { apps, result in
        ends.append((apps.map { "\($0.count)" } ?? "nil") + ": " + word(result))
    }
    let out = driven(install, events)
    return out + ends + (progress ? steps : [])
}
/// What goes out after each event ("-" for nothing) and where it ends. Closes the install.
func driven(_ install: BandInstall, _ events: [InstallEvent]) -> [String] {
    var out: [String] = []
    func add(_ command: Data?) { out.append(command.map(hex) ?? "-") }
    func send() -> [UInt8] {
        var sent: [UInt8] = []
        while install.next(seq: seq) != nil { sent.append(seq); seq &+= 1 }
        return sent
    }
    var seq: UInt8 = 0
    // the last packet of a window that hasn't been acknowledged by the run
    var waiting: UInt8?
    add(install.start())
    for event in events {
        switch event {
        case .reply(let data): add(install.accept(PBMessage(data)!))
        case .silence: add(install.timedOut())
        case .upload:
            var count = 0
            if let waiting { install.acknowledge(waiting) }
            while true {
                let sent = send()
                guard let last = sent.last else { break }
                count += sent.count
                install.acknowledge(last)
            }
            out.append("parts \(count)")
        case .window:
            let sent = send()
            waiting = sent.last
            out.append("sent \(sent.count)")
        case .stall: out.append("again \(install.retry(from: nil).count)")
        case .nack(let from): out.append("again \(install.retry(from: from).count)")
        case .ack(let number):
            install.acknowledge(number)
            out.append("confirmed \(install.confirmed)")
        }
    }
    out.append("\(word(install.stage)) \(Int(install.patience))")
    install.close()
    install.close()
    return out
}
func yes(_ status: UInt64 = 0, slice: UInt64? = 106) -> InstallEvent {
    .reply(appReply(1) { payload in
        var reply = PBWriter()
        reply.varint(1, status)
        if let slice { reply.varint(2, slice) }
        payload.message(3, reply)
    })
}
func verdict(_ code: UInt64?, _ package: String = "com.example.timer", asItem: Bool = false) -> InstallEvent {
    .reply(appReply(2) { payload in
        var result = PBWriter()
        if let code { result.varint(1, code) }
        if asItem { result.message(3, appEntry(package, "x", version: 3)) } else { result.string(2, package) }
        payload.message(4, result)
    })
}
let ready = InstallEvent.reply(massReply(goodMD5, slice: 106))
let asked: [InstallEvent] = [.reply(listBefore), yes(), ready]
let uploaded = asked + [.upload]
let launched = appReply(6) { payload in payload.message(5, appEntry("com.example.dice", nil, version: nil, removable: nil)) }
let otherLaunched = appReply(6) { payload in payload.message(5, appEntry("com.example.timer", nil, version: nil, removable: nil)) }
func installAfter(_ before: Data, _ after: Data) -> [String] {
    installRun([.reply(before), yes(), ready, .upload, .silence, .reply(after)])
}

let declinedEach = [1, 2, 3, 4, 5, 6, 7, 255].map { (status: UInt64) -> String in installRun([.reply(listBefore), yes(status)]).last! }
let appBytes: [String: Any] = [
    "rpk_read": [readRpk(goodData), readRpk(packed), readRpk(rpk(#"{"package":"a.b-c_d","name":" x "}"#, [])),
                 readRpk(rpk("\u{FEFF}" + #"{"package":"a","name":"n","versionCode":0}"#, [])), withVersion("4294967295")],
    "rpk_refused": [readRpk(Data("hello".utf8)), readRpk(Data()), readRpk(storedZip([("app.js", filler)])),
                    readRpk(storedZip([("sub/manifest.json", Data(manifestText.utf8))])),
                    readRpk(rpk("not json")), readRpk(rpk("[1]")), readRpk(rpk(#"{"name":"n"}"#)), readRpk(rpk(#"{"package":"a.b"}"#)),
                    readRpk(rpk(#"{"package":"a/b","name":"n"}"#)), readRpk(rpk(#"{"package":"","name":"n"}"#)),
                    readRpk(rpk(#"{"package":"a.b","name":"  "}"#)), readRpk(rpk("{\"package\":\"" + String(repeating: "a", count: 129) + "\",\"name\":\"n\"}")),
                    withVersion("\"3\""), withVersion("1.5"), withVersion("true"), withVersion("-1"), withVersion("4294967296"),
                    readRpk(rpk(String(repeating: " ", count: RpkFile.manifestLimit) + manifestText, [])),
                    readRpk(Data(goodData.prefix(goodData.count - 10))), readRpk(wrongCRC), readRpk(tooLarge)],
    "app_list_cmd": hex(MiApps.listCommand),
    "app_install_cmd": hex(MiApps.installCommand(good)),
    "app_remove_cmd": hex(MiApps.removeCommand(diceApp)),
    "app_open_cmd": hex(MiApps.openCommand(diceApp)),
    "app_list_parsed": parsedApps(appList([dice, builtIn, appEntry("x", nil, version: nil, removable: nil, fingerprint: [])])),
    "app_list_empty": [parsedApps(appReply(0) { _ in }), parsedApps(appList([]))],
    "app_list_bad": [parsedApps(appReply(0)), parsedApps(appReply(0) { $0.varint(2, 1) }), parsedApps(appList([dice, dice])),
                     parsedApps(appList([appEntry(nil, "n", version: 1)])), parsedApps(appList([appEntry("", "n", version: 1)]))],
    "app_summary": MiApps.summary(PBMessage(appList([dice, builtIn]))!) ?? [],
    "app_summary_other": MiApps.summary(PBMessage(appReply(1))!) == nil,

    "upload_request": [hex(FileUpload(type: 64, file: goodData).request), hex(FileUpload(type: 16, file: goodData).request)],
    "upload_start": [startWord(massReply(goodMD5, slice: 106)), startWord(massReply(goodMD5), hint: 206), startWord(massReply(goodMD5)),
                     startWord(massReply(goodMD5), fallback: 4096), startWord(massReply(goodMD5, slice: 506), hint: 206),
                     startWord(massReply(goodMD5, slice: 32)), startWord(massReply(goodMD5, slice: 64512)),
                     startWord(massReply(goodMD5, slice: 31)), startWord(massReply(goodMD5, slice: 64513)),
                     startWord(massReply(goodMD5, status: 3)), startWord(massReply(goodMD5, status: nil)), startWord(listBefore),
                     startWord(massReply(Data(count: 16))), startWord(massReply(goodMD5, compress: 1)), startWord(massReply(goodMD5, resume: 7))],
    "upload_parts": allParts(type: 64, slice: 106),
    "upload_parts_face": allParts(type: 16, slice: 4096),
    "upload_window": windowRun(),
    "upload_resume": [UInt64(378), 1, UInt64(goodData.count - 1)].map { allParts(type: 16, slice: 106, resume: $0) },
    "upload_resume_start": [startWord(massReply(goodMD5, resume: 0, slice: 106), resumes: true),
                            startWord(massReply(goodMD5, resume: 378, slice: 106), resumes: true),
                            startWord(massReply(goodMD5, resume: UInt64(goodData.count), slice: 106), resumes: true),
                            startWord(massReply(goodMD5, resume: .max, slice: 106), resumes: true),
                            startWord(massReply(Data(count: 16), resume: 378, slice: 106), resumes: true)],
]
let appRuns: [String: Any] = [
    "app_run_read": appRun(nil, [.reply(listBefore)]),
    "app_run_silent": appRun(nil, [.silence]),
    "app_run_remove": appRun(.remove(diceApp), [.reply(listBefore), .silence, .reply(appList([builtIn]))]),
    "app_run_remove_answered": appRun(.remove(diceApp), [.reply(listBefore), .reply(appReply(3)), .resume, .reply(appList([builtIn]))]),
    "app_run_remove_kept": appRun(.remove(diceApp), [.reply(listBefore), .silence, .reply(listBefore)]),
    "app_run_remove_refused": appRun(.remove(diceApp), [.reply(listBefore), .reply(appReply(3, status: 2)), .resume, .reply(listBefore)]),
    "app_run_remove_builtin": appRun(.remove(builtInApp), [.reply(listBefore)]),
    "app_run_remove_gone": appRun(.remove(goneApp), [.reply(listBefore)]),
    "app_run_remove_lost": appRun(.remove(diceApp), [.reply(listBefore)]),
    "app_run_remove_unread": appRun(.remove(diceApp), [.reply(listBefore), .silence, .silence]),
    "app_run_open": appRun(.open(diceApp), [.reply(listBefore), .reply(otherLaunched), .reply(launched), .resume, .reply(listBefore)]),
    "app_run_open_silent": appRun(.open(diceApp), [.reply(listBefore), .silence, .reply(listBefore)]),
    "app_run_open_refused": appRun(.open(diceApp), [.reply(listBefore), .reply(appReply(4, status: 1)), .resume, .reply(listBefore)]),
    "app_run_open_builtin": appRun(.open(builtInApp), [.reply(listBefore), .silence, .reply(listBefore)]),
]
let installRuns: [String: Any] = [
    "install_ok": installRun(uploaded + [verdict(0), .reply(listAfter)], progress: true),
    "install_item_verdict": installRun(uploaded + [verdict(0, asItem: true), .reply(listAfter)]),
    "install_no_hint": installRun([.reply(listBefore), yes(slice: nil), .reply(massReply(goodMD5)), .upload, verdict(0), .reply(listAfter)]),
    "install_hint_only": installRun([.reply(listBefore), yes(), .reply(massReply(goodMD5)), .upload, verdict(0), .reply(listAfter)]),
    "install_missing": installRun(uploaded + [verdict(0), .reply(listBefore)]),
    "install_unread": installRun(uploaded + [verdict(0), .silence]),
    "install_unread_refused": installRun(uploaded + [verdict(0), .reply(appReply(0, status: 1))]),
    // another app's verdict, one without a code and a stray message count for nothing
    "install_strays": installRun(uploaded + [verdict(0, "com.example.other"), verdict(nil), .reply(launched), verdict(1), .reply(launched), .reply(listBefore)]),
    "install_early_success": installRun(asked + [.window, verdict(0), .upload, verdict(0), .reply(listAfter)]),
    "install_early_failure": installRun(asked + [.window, verdict(2), .reply(listBefore)]),
    "install_verdict_before_last_ack": installRun(asked + [.window, .ack(3), .window, .ack(7), .window, verdict(0), .reply(listAfter)]),
    "install_failed": installRun(uploaded + [verdict(2), .reply(listOld)]),
    "install_quiet_new": installAfter(listBefore, listAfter),
    "install_quiet_newer": installAfter(listOld, listAfter),
    "install_quiet_same": installAfter(listAfter, listAfter),
    "install_quiet_absent": installAfter(listBefore, listBefore),
    "install_quiet_unread": installRun(uploaded + [.silence, .silence]),
    "install_declined": declinedEach,
    "install_declined_run": installRun([.reply(listBefore), yes(3)]),
    "install_declined_upload": installRun([.reply(listBefore), yes(), .reply(massReply(goodMD5, status: 4, slice: 106))]),
    "install_refused_prepare": installRun([.reply(listBefore), .reply(appReply(1, status: 5))]),
    "install_refused_upload": // field 100 = 5 on the upload answer
                                       installRun([.reply(listBefore), yes(), .reply(massControl(Data(count: 16), 2)), .reply(d("08161000a00605"))]),
    "install_unreadable_prepare": installRun([.reply(listBefore), .reply(appReply(1))]),
    "install_unreadable_list": installRun([.reply(appReply(0))]),
    "install_no_list": installRun([.silence]),
    "install_no_prepare": installRun([.reply(listBefore), .silence]),
    "install_no_upload_answer": installRun([.reply(listBefore), yes(), .silence]),
    "install_wrong_file": installRun([.reply(listBefore), yes(), .reply(massReply(Data(count: 16)))]),
    "install_partly_there": installRun([.reply(listBefore), yes(), .reply(massReply(goodMD5, resume: UInt64(goodData.count)))]),
    "install_resumed": installRun([.reply(listBefore), yes(), .reply(massReply(goodMD5, resume: 378, slice: 106)), .upload, verdict(0), .reply(listAfter)], progress: true),
    "install_bad_slice": installRun([.reply(listBefore), yes(), .reply(massReply(goodMD5, slice: 5))]),
    "install_cancelled": installRun(asked + [.window, .reply(massControl(goodMD5, 2))]),
    "install_cancelled_late": installRun(uploaded + [.reply(massControl(goodMD5, 3))]),
    "install_cancel_other": installRun(asked + [.reply(massControl(Data(count: 16), 2)), .upload, verdict(0), .reply(listAfter)]),
    "install_stalled": installRun(asked + [.window, .stall, .nack(2), .nack(99), .stall, .stall]),
    "install_recovered": installRun(asked + [.window, .stall, .stall, .stall, .ack(3), .stall, .upload, verdict(0), .reply(listAfter)]),
    "install_lost_listing": installRun([]),
    "install_lost_preparing": installRun([.reply(listBefore)]),
    "install_lost_uploading": installRun(asked + [.window, .ack(3)]),
    "install_lost_all_sent": installRun(asked + [.window, .ack(3), .window, .ack(7), .window]),
    "install_lost_confirming": installRun(uploaded),
    "install_lost_listing_again": installRun(uploaded + [verdict(0)]),
    "install_after_end": installRun([.reply(listBefore), yes(3), .reply(listAfter), .silence]),
]

// Installing a watch face (docs/WATCH-FACES.md section 7), with a made-up file built here from the
// header the notes describe.
let faceID = "987654321"
func le(_ value: Int, _ length: Int) -> [UInt8] { (0 ..< length).map { UInt8(value >> (8 * $0) & 0xFF) } }
func faceFile(id: String = faceID, name: [UInt8] = Array("Made-up face".utf8), preview: (Int, Int)? = (134, 342),
              version: Int = 0x0002_0001, magic: [UInt8] = [0x5A, 0xA5, 0x34, 0x12], previewAt: Int = 0x100,
              table: [(Int, String)]? = nil) -> Data {
    var file = [UInt8](repeating: 0, count: 0x100)
    func put(_ bytes: [UInt8], _ offset: Int) { file.replaceSubrange(offset ..< offset + bytes.count, with: bytes) }
    put(magic, 0)
    put(le(version, 4), 4)
    put(Array(id.utf8), 0x28)
    put(name, 0x68)
    if let preview {
        put(le(previewAt, 4), 0x20)
        file += [0, 0, 0, 0] + le(preview.0, 2) + le(preview.1, 2) + le(900, 4)
    }
    file += (0 ..< 900).map { UInt8($0 % 251) }
    if let table {
        // one length and one name per language, lowest bit first
        let table = table.sorted { $0.0 < $1.0 }
        put([0xFF, 0xFF, 0xFF, 0xFF], 0x68)
        var block = le(table.reduce(0) { $0 | 1 << $1.0 }, 8)
        for (_, text) in table { block += le(text.utf8.count, 4) }
        for (_, text) in table { block += Array(text.utf8) }
        put(le(file.count, 4), 0x74)
        put(le(block.count, 4), 0x78)
        file += block
    }
    return Data(file)
}
let band9Screen = WatchFaceFile.screen(ofBandNamed: "Xiaomi Smart Band 9 C3D4")
func readFace(_ data: Data, screen: WatchFaceFile.Size? = band9Screen, language: String = "en") -> String {
    do {
        let file = try WatchFaceFile(data, screen: screen, language: language)
        let preview = file.preview.map { "\($0.width)x\($0.height)" } ?? "none"
        return "\(file.id)/\(file.name)/\(file.version)/\(preview)/\(file.data.count)"
    } catch let problem as WatchFaceFile.Problem { return "\(problem)" } catch { return "other" }
}
let goodFace = faceFile()
let face = try! WatchFaceFile(goodFace, screen: band9Screen)
func faceShape(_ width: Int, _ height: Int, screen: WatchFaceFile.Size? = band9Screen) -> String {
    (try? WatchFaceFile(faceFile(preview: (width, height)), screen: screen)) != nil ? "taken" : "refused"
}
func package(_ entries: [(String, Data)]) -> Data { storedZip(entries) }
let description = Data("<watch><_id>987654321</_id></watch>".utf8)
var badCRC = package([("987654321.bin", goodFace)])
badCRC[badCRC.startIndex + 30 + "987654321.bin".utf8.count + 0x200] ^= 1
/// A zip whose directory names a larger face than Freeband takes.
var hugeEntry = package([("987654321.bin", goodFace)])
let central = hugeEntry.range(of: Data([0x50, 0x4B, 0x01, 0x02]))!.lowerBound
hugeEntry.replaceSubrange(central + 24 ..< central + 28, with: le(WatchFaceFile.sizeLimit + 1, 4))
func padded(to count: Int) -> Data { goodFace + Data(count: count - goodFace.count) }

func faceVerdict(_ code: UInt64?, _ id: String = faceID) -> InstallEvent {
    .reply(faceReply(5) { payload in
        var result = PBWriter()
        result.string(1, id)
        if let code { result.varint(2, code) }
        payload.message(7, result)
    })
}
func faceMay(_ status: UInt64 = 0, id: String = faceID, compress: UInt64? = nil, slice: UInt64? = 106) -> Data {
    faceReply(4) { payload in
        var reply = PBWriter()
        reply.string(1, id)
        reply.varint(2, status)
        if let compress { reply.varint(3, compress) }
        if let slice { reply.varint(4, slice) }
        payload.message(9, reply)
    }
}
func faceMayBare(_ status: UInt64) -> Data { faceReply(4) { $0.varint(5, status) } }
func mayWord(_ data: Data) -> String {
    MiWatchFaces.prepareReply(PBMessage(data)!, for: faceID).map { "\($0.status)/\($0.slice)" } ?? "nil"
}
func verdictWord(_ event: InstallEvent) -> String {
    guard case .reply(let data) = event else { return "?" }
    return MiWatchFaces.verdict(PBMessage(data)!, for: faceID).map { "\($0)" } ?? "nil"
}
let halka = faceEntry("123456789", "Halka", current: true, canDelete: false)
let otherFace = faceEntry("345678901", "Saat", current: false, canDelete: true)
let added = faceEntry(faceID, "Made-up face", current: false, canDelete: true)
let facesBefore = faceList([halka, otherFace])
let facesAfter = faceList([halka, otherFace, added])
func faceInstallRun(_ events: [InstallEvent]) -> [String] {
    var ends: [String] = []
    let install = MiWatchFaces.install(face) { faces, result in
        ends.append((faces.map { $0.map(\.id).joined(separator: " ") } ?? "nil") + ": " + word(result))
    }
    return driven(install, events) + ends
}
let faceReady = InstallEvent.reply(massReply(FileUpload(type: 16, file: goodFace).md5, slice: 106))
let faceAsked: [InstallEvent] = [.reply(facesBefore), .reply(faceMay()), faceReady]
let faceSent = faceAsked + [.upload]
let faceStops: [UInt64] = [1, 2, 3, 4, 5, 6, 7, 255]
let faceRuns: [String: Any] = [
    "face_file": [readFace(goodFace), readFace(faceFile(preview: nil)), readFace(faceFile(preview: (192, 490), previewAt: 0x100)),
                  readFace(faceFile(name: [], preview: (122, 310), version: 0)), readFace(faceFile(name: Array("  a\u{7}b ".utf8))),
                  readFace(faceFile(preview: (0, 490))), readFace(faceFile(previewAt: 100_000))],
    "face_file_refused": [readFace(Data()), readFace(Data("hello".utf8)), readFace(goodFace.prefix(0x7B)),
                          readFace(faceFile(magic: [0x5A, 0xA5, 0, 0])), readFace(faceFile(magic: [0xA5, 0x5A, 0x34, 0x12])),
                          readFace(Data([0x00, 0x00, 0x06, 0x07, 0x00, 0x02, 0x00, 0x01]) + Data(count: 200)),
                          readFace(faceFile(id: "")), readFace(faceFile(id: "12a4")), readFace(faceFile(id: String(repeating: "1", count: 25))),
                          readFace(faceFile(preview: (336, 480))), readFace(padded(to: WatchFaceFile.sizeLimit + 1))],
    "face_file_largest": readFace(padded(to: WatchFaceFile.sizeLimit)).hasPrefix(faceID),
    "face_shapes": [faceShape(192, 490), faceShape(96, 245), faceShape(122, 310), faceShape(192, 481), faceShape(192, 480),
                    faceShape(192, 491), faceShape(193, 490), faceShape(212, 520), faceShape(106, 260), faceShape(172, 320),
                    faceShape(230, 328), faceShape(336, 480), faceShape(490, 192)],
    "face_screens": ["Xiaomi Smart Band 10 Pro C3D4", "Xiaomi Smart Band 9 Pro C3D4", "Xiaomi Smart Band 8 Pro C3D4",
                     "Xiaomi Smart Band 9 Active C3D4", "Xiaomi Band 8 Active C3D4", "Xiaomi Smart Band 10 C3D4",
                     "Xiaomi Smart Band 9 C3D4", "Xiaomi Smart Band 8 C3D4", "Redmi Watch 5 Active C3D4",
                     "XiaomiWatchS1Active C3D4", "Xiaomi Watch S1 Active", "Some other band"].map { name -> String in
        WatchFaceFile.screen(ofBandNamed: name).map { "\($0.width)x\($0.height)" } ?? "unknown"
    },
    "face_shapes_band10": [(212, 520), (106, 260), (192, 490), (336, 480)].map { faceShape($0.0, $0.1, screen: .init(width: 212, height: 520)) },
    "face_shapes_band10pro": [(336, 480), (230, 328), (212, 520), (192, 490)].map { faceShape($0.0, $0.1, screen: .init(width: 336, height: 480)) },
    "face_shapes_unknown": [(336, 480), (192, 490), (490, 192)].map { faceShape($0.0, $0.1, screen: nil) },
    "face_names": [readFace(faceFile(table: [(0, "Rings"), (12, "Halkalar"), (6, "Ringe")]), language: "tr-TR"),
                   readFace(faceFile(table: [(0, "Rings"), (12, "Halkalar")]), language: "de-DE"),
                   readFace(faceFile(table: [(6, "Ringe"), (5, "Anneaux")]), language: "tr"),
                   readFace(faceFile(table: []))],
    "face_package": [readFace(package([("description.xml", description), ("987654321.bin", goodFace)])),
                     readFace(package([("a/other.bin", faceFile(id: "111")), ("987654321.BIN", goodFace)])),
                     readFace(package([("resources/987654321.bin", goodFace)])),
                     readFace(package([("a.bin", goodFace), ("b.bin", goodFace)])),
                     readFace(package([("a/a.bin", goodFace), ("b/b.bin", goodFace)])),
                     readFace(package([("description.xml", description)])),
                     readFace(package([("a.bin", Data("hello".utf8))])),
                     readFace(package([("a.bin", faceFile(preview: (336, 480)))])),
                     readFace(badCRC), readFace(package([("a.bin", goodFace)]).prefix(100)), readFace(hugeEntry)],
    "face_package_data": (try? WatchFaceFile(package([("987654321.bin", goodFace)]), screen: band9Screen).data) == goodFace,

    "face_install_cmd": hex(MiWatchFaces.installCommand(face)),
    "face_may": [mayWord(faceMay()), mayWord(faceMay(slice: nil)), mayWord(faceMay(2, slice: nil)), mayWord(faceMayBare(0)),
                 mayWord(faceMayBare(3)), mayWord(faceMay(id: "111")), mayWord(faceMay(compress: 1)), mayWord(faceReply(4) { _ in }),
                 mayWord(faceReply(4))],
    "face_verdicts": [verdictWord(faceVerdict(0)), verdictWord(faceVerdict(1)), verdictWord(faceVerdict(2)), verdictWord(faceVerdict(3)),
                      verdictWord(faceVerdict(4)), verdictWord(faceVerdict(nil)), verdictWord(faceVerdict(2, "111")),
                      verdictWord(.reply(faceAck(1, 1)))],

    "face_install_ok": faceInstallRun(faceSent + [faceVerdict(2), .reply(facesAfter)]),
    "face_install_in_use": faceInstallRun(faceSent + [faceVerdict(3), .reply(facesAfter)]),
    "face_install_bare": faceInstallRun([.reply(facesBefore), .reply(faceMayBare(0)), faceReady, .upload, faceVerdict(2), .reply(facesAfter)]),
    "face_install_verify_failed": faceInstallRun(faceSent + [faceVerdict(0), .reply(facesBefore)]),
    "face_install_failed": faceInstallRun(faceSent + [faceVerdict(1), .reply(facesBefore)]),
    // another face's verdict and a 4/1 the band sends on its own count for nothing
    "face_install_strays": faceInstallRun(faceSent + [faceVerdict(0, "111"), .reply(faceReply(1) { $0.string(2, faceID) }), .silence, .reply(facesAfter)]),
    "face_install_missing": faceInstallRun(faceSent + [faceVerdict(2), .reply(facesBefore)]),
    "face_install_unread": faceInstallRun(faceSent + [faceVerdict(2), .silence]),
    "face_install_quiet_absent": faceInstallRun(faceSent + [.silence, .reply(facesBefore)]),
    "face_install_quiet_there_before": faceInstallRun([.reply(facesAfter), .reply(faceMay()), faceReady, .upload, .silence, .reply(facesAfter)]),
    "face_install_declined": faceStops.map { faceInstallRun([.reply(facesBefore), .reply(faceMay($0, slice: nil))]).last! },
    "face_install_declined_bare": faceInstallRun([.reply(facesBefore), .reply(faceMayBare(2))]),
    "face_install_refused": faceInstallRun([.reply(facesBefore), .reply(faceReply(4, status: 7))]),
    "face_install_other_face": faceInstallRun([.reply(facesBefore), .reply(faceMay(id: "111"))]),
    "face_install_no_list": faceInstallRun([.reply(faceReply(0))]),
    "face_install_lost_uploading": faceInstallRun(faceAsked + [.window, .ack(3)]),
    "face_install_lost_confirming": faceInstallRun(faceSent),
]

let out: [String: Any] = [
    "crc_123456789": String(format: "%04x", MiFrame.crc16arc(Data("123456789".utf8))),
    "okm": hex(okm),
    "ccm_short": hex(MiCrypto.ccmEncrypt(key: key, nonce: ccmNonce, plaintext: short)),
    "ccm_long": hex(MiCrypto.ccmEncrypt(key: key, nonce: ccmNonce, plaintext: long)),
    "ctr": hex(MiCrypto.ctr(key: key, ctrIn)),
    "nonce_cmd": hex(MiAuth.nonceCommand(phoneNonce: phone)),
    "confirm_cmd": hex(confirm.command),
    "wrong_key_rejected": wrong == nil,
    "session_frame": hex(MiFrame.encode(kind: 2, seq: 0, payload: MiFrame.startSessionPayload)),
    "drained": drained.map { "\($0.kind):\($0.seq):\(hex($0.payload))" },
    "leftover": hex(Data(buf)),
    "battery_parsed": MiAuth.batteryLevel(PBMessage(resp.data)!) ?? 0,
    "battery_cmd": hex(MiAuth.batteryCommand()),
    "realtime_start": hex(MiAuth.realtimeCommand(start: true)),
    "realtime_stop": hex(MiAuth.realtimeCommand(start: false)),
    "notify_cmd": hex(MiAuth.notificationCommand(id: 42, appName: "Freeband", title: "Başlık", body: "Merhaba", date: Date(timeIntervalSince1970: 1_760_000_000))),
    "find_start": hex(MiAuth.findBandCommand(start: true)),
    "find_stop": hex(MiAuth.findBandCommand(start: false)),
    "find_phone_stop": hex(MiAuth.findPhoneStopCommand()),
    "find_phone_parsed": findPhoneParsed,
    "activity_today": hex(MiAuth.activityListCommand(today: true)),
    "activity_past": hex(MiAuth.activityListCommand(today: false)),
    "activity_ack": hex(MiAuth.activityAckCommand(Data([0x00, 0xF1, 0x53, 0x65, 0x04, 0x00, 0x01]))),
    "activity_fetch": hex(MiAuth.activityFetchCommand(Data([0x00, 0xF1, 0x53, 0x65, 0x04, 0x00, 0x01]))),
    "sleep_result": hex(MiAuth.sleepResultCommand([
        SleepResultSection(bedTime: Date(timeIntervalSince1970: 1_794_090_600), wakeTime: Date(timeIntervalSince1970: 1_794_117_600),
                           tzQuarterHours: 12, minutesAsleep: 437, averageHeartRate: 56, averageSpO2: 96, extra: nil),
    ])),
    // given newest first: goes out oldest first; no averages on the nap; a negative offset; ExtraData on one
    "sleep_result_two": hex(MiAuth.sleepResultCommand([
        SleepResultSection(bedTime: Date(timeIntervalSince1970: 1_794_140_000), wakeTime: Date(timeIntervalSince1970: 1_794_143_000),
                           tzQuarterHours: -16, minutesAsleep: 45, averageHeartRate: nil, averageSpO2: nil, extra: nil),
        SleepResultSection(bedTime: Date(timeIntervalSince1970: 1_794_090_600), wakeTime: Date(timeIntervalSince1970: 1_794_117_600),
                           tzQuarterHours: -16, minutesAsleep: 437, averageHeartRate: 56, averageSpO2: 96,
                           extra: .init(bedtime: 1_794_089_700, sleepTime: 26_220, quality: 82, efficiency: 91, breathing: 15)),
    ])),
    "sleep_result_empty": hex(MiAuth.sleepResultCommand([])),
    "clock_istanbul": hex(MiAuth.clockCommand(now: Date(timeIntervalSince1970: 1_760_000_000), timeZone: TimeZone(identifier: "Europe/Istanbul")!, is24Hour: true)),
    "clock_newyork_12h": hex(MiAuth.clockCommand(now: Date(timeIntervalSince1970: 1_760_000_000), timeZone: TimeZone(identifier: "America/New_York")!, is24Hour: false)),
    "live_parsed": "\(live.steps)/\(live.calories)/\(live.heartRate)/\(live.standingHours)",
    "gps_info": hex(MiAuth.gpsInfoCommand(at: Date(timeIntervalSince1970: 1_760_000_000), latitude: 41.0082, longitude: 28.9784, altitude: 35.5)),
    "gps_info_no_altitude": hex(MiAuth.gpsInfoCommand(at: Date(timeIntervalSince1970: 1_760_000_000), latitude: -33.8688, longitude: 151.2093, altitude: nil)),
    "resend_seqs": [(10, 10), (10, 7), (3, 250), (40, 8), (40, 7), (10, 11)].map { MiFrame.resendSeqs(next: $0.0, nack: $0.1) },
]
print(String(data: try! JSONSerialization.data(withJSONObject: out.merging(v1) { $1 }.merging(monitoring) { $1 }.merging(bandState) { $1 }.merging(bind) { $1 }.merging(watchFaces) { $1 }.merging(weatherVectors) { $1 }.merging(alarmVectors) { $1 }.merging(dndVectors) { $1 }.merging(dndRuns) { $1 }.merging(appBytes) { $1 }.merging(appRuns) { $1 }.merging(installRuns) { $1 }.merging(faceRuns) { $1 }, options: [.sortedKeys, .prettyPrinted]), encoding: .utf8)!)
