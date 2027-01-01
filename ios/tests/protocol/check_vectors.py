"""Independent recomputation of the MiProtocol test vectors (stdlib + cryptography)."""
import struct
import hashlib, hmac, json, sys
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.ciphers.aead import AESCCM

got = json.load(sys.stdin)
key, phone, watch, ccm_nonce = bytes(range(16)), bytes(range(16, 32)), bytes(range(32, 48)), bytes(range(48, 60))

def varint(v):
    out = b""
    while v >= 0x80:
        out += bytes([v & 0x7F | 0x80]); v >>= 7
    return out + bytes([v])
def f_varint(n, v): return varint(n << 3) + varint(v)
def f_bytes(n, b): return varint(n << 3 | 2) + varint(len(b)) + b

# Gadgetbridge computeAuthStep3Hmac, written as its loop (not via an HKDF library)
prk = hmac.new(phone + watch, key, hashlib.sha256).digest()
okm, t, i = b"", b"", 1
while len(okm) < 64:
    t = hmac.new(prk, t + b"miwear-auth" + bytes([i]), hashlib.sha256).digest(); okm += t; i += 1
okm = okm[:64]
dec_key, enc_key, enc_nonce = okm[:16], okm[16:32], okm[36:40]

companion = f_varint(1, 1) + f_bytes(3, b"BandProbe") + f_varint(4, 0xFFFFFFFF)
confirm = f_bytes(1, hmac.new(enc_key, phone + watch, hashlib.sha256).digest()) \
        + f_bytes(2, AESCCM(enc_key, tag_length=4).encrypt(enc_nonce + bytes(8), companion, None))
confirm_cmd = f_varint(1, 1) + f_varint(2, 27) + f_bytes(3, f_bytes(32, confirm))

def f_sint(n, v): return f_varint(n, ((v << 1) ^ (v >> 63)) & ((1 << 64) - 1))

def clock(ts, tzname, h24):
    from datetime import datetime, timezone
    from zoneinfo import ZoneInfo
    d = datetime.fromtimestamp(ts, ZoneInfo(tzname))
    dst = int(d.dst().total_seconds()); std = int(d.utcoffset().total_seconds()) - dst
    date = f_varint(1, d.year) + f_varint(2, d.month) + f_varint(3, d.day)
    time = f_varint(1, d.hour) + f_varint(2, d.minute) + f_varint(3, d.second) + f_varint(4, d.microsecond // 1000)
    zone = f_sint(1, std // 900) + f_sint(2, dst // 900) + f_bytes(3, tzname.encode())
    clk = f_bytes(1, date) + f_bytes(2, time) + f_bytes(3, zone) + f_varint(4, 0 if h24 else 1)
    return (f_varint(1, 2) + f_varint(2, 3) + f_bytes(4, f_bytes(4, clk))).hex()

# SleepResult.Section: timezone 1{offset 1, zigzag}, valid_sleep_time 2 (seconds), sleep_timestamp 3,
# wakeup_timestamp 4, average_heart_rate 5, average_blood_oxygen 6, extra_data 7 (five varints, optional)
def sleep_section(tz, seconds, bed, wake, hr, spo2, extra=None):
    s = f_bytes(1, f_sint(1, tz)) + f_varint(2, seconds) + f_varint(3, bed) + f_varint(4, wake) + f_varint(5, hr) + f_varint(6, spo2)
    if extra: s += f_bytes(7, b"".join(f_varint(n + 1, v) for n, v in enumerate(extra)))
    return s

def sleep_result(*sections):
    return (f_varint(1, 8) + f_varint(2, 41) + f_bytes(10, f_bytes(37, b"".join(f_bytes(1, s) for s in sections)))).hex()

def crc16arc(data):
    crc = 0
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc
def frame(kind, seq, payload):
    return bytes([0xA5, 0xA5, kind, seq]) + len(payload).to_bytes(2, "little") + crc16arc(payload).to_bytes(2, "little") + payload

ctr_in = bytes((i * 7) & 0xFF for i in range(40))
enc = Cipher(algorithms.AES(key), modes.CTR(key)).encryptor()
start = bytes([1, 1, 3, 0, 1, 0, 0, 2, 2, 0, 0, 0xFC, 3, 2, 0, 0x20, 0, 4, 2, 0, 0x10, 0x27])

# BLE V1 (docs/BLE-V1.md): AES-CCM, nonce = nonce4 | 0 u32 | counter u32 LE; the phone counts from 1,
# the watch always uses 0. Every value starts with a u16 chunk field; 0 means a control message.
dec_nonce = okm[32:36]
def v1_nonce(base, ctr): return base + bytes(4) + ctr.to_bytes(4, "little")
def to_watch(pt, ctr): return AESCCM(enc_key, tag_length=4).encrypt(v1_nonce(enc_nonce, ctr), pt, None)
def from_watch(pt): return AESCCM(dec_key, tag_length=4).encrypt(v1_nonce(dec_nonce, 0), pt, None)
def u16(v): return v.to_bytes(2, "little")
def w(b): return "w:" + b.hex()
def slices(body, size): return [w(u16(i // size + 1) + body[i:i + size]) for i in range(0, len(body), size)]
nonce_cmd = f_varint(1, 1) + f_varint(2, 26) + f_bytes(3, f_bytes(30, f_bytes(1, phone)))
battery_cmd = f_varint(1, 2) + f_varint(2, 1)
big, plain30, in_plain = bytes(range(40)), bytes(range(0x80, 0x9E)), b"watch says hi"
in_big = bytes(255 - i for i in range(41))
enc_big = u16(1) + to_watch(big, 1)  # chunked and encrypted: the counter goes in front
in_ct = from_watch(in_big)
in_slices = [u16(1) + in_ct[:18], u16(2) + in_ct[18:36], u16(3) + in_ct[36:]]
PLAIN, ENC = b"\0\0\x02\x02", b"\0\0\x02\x01"
ACK, READY, DONE = w(b"\0\0\x03\0"), w(b"\0\0\x01\x01"), w(b"\0\0\x01\0")

# Local bind (docs/BIND.md): the phone and the band, each from its own fixed key, with cryptography's
# P-256. The band is played here; main.swift's band replies are checked against it too.
from cryptography.hazmat.primitives.asymmetric import ec
def p256(scalar): return ec.derive_private_key(int.from_bytes(scalar, "big"), ec.SECP256R1())
def xy(k): n = k.public_key().public_numbers(); return n.x.to_bytes(32, "big") + n.y.to_bytes(32, "big")
phone_key, band_key = p256(bytes(range(0x01, 0x21))), p256(bytes(range(0x21, 0x41)))
app_random, band_random = bytes(range(0x50, 0x60)), bytes(range(0x60, 0x70))
secret = band_key.exchange(ec.ECDH(), phone_key.public_key())
assert secret == phone_key.exchange(ec.ECDH(), band_key.public_key())
def sha_hmac(k, m): return hmac.new(k, m, hashlib.sha256).digest()
def hkdf(salt, ikm, info, n):
    prk, out, t, i = sha_hmac(salt, ikm), b"", b"", 1
    while len(out) < n:
        t = sha_hmac(prk, t + info + bytes([i])); out += t; i += 1
    return out[:n]
block = hkdf(app_random + band_random, secret, b"miwear-bind", 64)
def acct(i, body): return f_varint(1, 1) + f_varint(2, i) + f_bytes(3, body)
def b_err(i, code): return acct(i, f_varint(3, code)).hex()
def b_info(verify, oob):
    return acct(17, f_bytes(12, f_varint(1, verify) + f_bytes(2, b"SN0000") + f_bytes(3, b"AA:BB:CC:DD:5E:6F") + f_bytes(4, b"M0000")
                            + f_varint(5, oob) + f_bytes(6, bytes(range(0x70, 0x80))) + f_bytes(7, b"did0"))).hex()
def b_verify(code=b""):
    return acct(18, f_bytes(18, f_bytes(1, xy(band_key)) + f_bytes(2, band_random) + f_bytes(3, sha_hmac(secret, band_random + code)))).hex()
def b_confirm(ok): return acct(19, f_bytes(20, f_varint(1, int(ok)))).hex()
def p_start(name=b"Freeband"):
    return acct(17, f_bytes(11, f_varint(1, 0) + f_bytes(2, hashlib.md5(b"freeband-test").digest()) + (f_bytes(3, name) if name else b""))).hex()
def send(b, wait): return "send:" + b.hex() + (":true" if wait else ":false")
def p_verify(wait): return send(acct(18, f_bytes(17, f_bytes(1, b"0123456789abcdef") + f_bytes(2, xy(phone_key)))), wait)
def p_confirm(wait, code=b""): return send(acct(19, f_bytes(19, f_bytes(1, app_random) + f_bytes(2, sha_hmac(secret, app_random + code)))), wait)
def p_result(name=b"Freeband"):
    info = f_bytes(1, b"freeband-test") + f_bytes(2, f_varint(1, 1) + f_bytes(3, name) + f_varint(4, 0xFFFFFFFF))
    sealed = AESCCM(block[16:32], tag_length=4).encrypt(bytes(range(0x10, 0x1C)), info, b"bind-data")
    return send(acct(25, f_bytes(29, f_bytes(1, sealed))), False)
def p_bound(oob): return "bound:" + ":".join(x.hex() for x in (block[40:56], block[:16], block[16:32], block[32:36], block[36:40])) + f":0123456789abcdef:M0000:{oob}"
def failed(what, tell=None): return f"failed:{what}:" + (tell or "-")
tell_verify = b_err(19, 7)
bind_want = {
    "ccm_aad": AESCCM(key, tag_length=4).encrypt(ccm_nonce, b"BandProbe companion device test vector!", b"bind-data").hex(),
    "ccm_aad_roundtrip": True,
    "ccm_aad_wrong_rejected": True,
    "nonce_cmd_app_id": (f_varint(1, 1) + f_varint(2, 26) + f_bytes(3, f_bytes(30, f_bytes(1, phone) + f_bytes(2, b"0123456789abcdef")))).hex(),
    "bind_band_replies": [b_info(2, 3), b_verify(), b_confirm(True), b_err(25, 0)],
    "bind_ok": [p_start(), p_verify(True), "ignored", "ignored", p_confirm(True), p_result(), p_bound(3), "ignored"],
    "bind_code": [p_start(b""), p_verify(False), p_confirm(False, b"123456"), p_result(b""), p_bound(2)],
    "bind_server_psk": [p_start(), failed("serverBindRequired"), "ignored"],
    "bind_verify_mode_3": [p_start(), failed("unsupportedVerifyMode(3)")],
    "bind_oob_numeric": [p_start(), failed("unsupportedOOB(1)")],
    "bind_already_bound": [p_start(), failed("alreadyBound")],
    "bind_wrong_proof": [p_start(), p_verify(False), failed("bandProofMismatch", tell_verify), "ignored"],
    "bind_wrong_code": [p_start(), p_verify(False), failed("bandProofMismatch", tell_verify)],
    "bind_off_curve": [p_start(), p_verify(False), failed("bandProofMismatch", tell_verify)],
    "bind_declined": [p_start(), p_verify(True), p_confirm(True), failed("rejectedOnBand")],
    "bind_cancelled": [p_start(), p_verify(True), p_confirm(True), failed("rejectedOnBand")],
    "bind_state_error": [p_start(), p_verify(True), failed("band(code: 8, step: 18)")],
    "bind_result_error": [p_start(), p_verify(True), p_confirm(True), p_result(), failed("band(code: 3, step: 25)")],
    "bind_unexpected": [p_start(), failed("unexpectedReply(step: 17)")],
    "bind_bad_config": [True, True, True, False],
}

want = {
    "ccm_decrypt": b"BandProbe companion device test vector!".hex(),
    "ccm_decrypt_empty": "",
    "ccm_decrypt_rejects": [True, True],
    "v1_nonce": "01020304" + "00000000" + "0d0c0b0a",
    "v1_plain_queue": [[w(PLAIN + nonce_cmd)], [], [w(PLAIN + battery_cmd), "ack:true"]],
    "v1_enc_single": [[w(ENC + u16(1) + to_watch(battery_cmd, 1))], ["ack:true"],
                      [w(ENC + u16(2) + to_watch(battery_cmd, 2))]],
    "v1_enc_chunked": [[w(b"\0\0\0\x01" + u16(3))], slices(enc_big, 18), [slices(enc_big, 18)[1]], ["ack:true"]],
    "v1_plain_chunked": [[w(b"\0\0\0\0" + u16(2))], slices(plain30, 18), ["ack:false"]],
    "v1_in_single": [[ACK, "msg:" + in_plain.hex()], [ACK, "msg:" + in_plain.hex()], [ACK, "bad:8"]],
    "v1_in_enc_frame": (ENC + from_watch(in_plain)).hex(),
    "v1_in_slices": [s.hex() for s in in_slices],
    "v1_in_chunked": [[READY], [], ["receiving:true"], [w(b"\0\0\x01\x05" + u16(1) + u16(3))], [],
                      [DONE, "msg:" + in_big.hex()], ["receiving:false"], []],
    "v1_unexpected": [["?"], ["?"], ["?"], ["?"]],
    "v1_auth_reset": [[w(PLAIN + nonce_cmd)], [w(ENC + u16(1) + to_watch(battery_cmd, 1))]],
    "crc_123456789": "bb3d",
    "okm": okm.hex(),
    "ccm_short": AESCCM(key, tag_length=4).encrypt(ccm_nonce, b"hello", None).hex(),
    "ccm_long": AESCCM(key, tag_length=4).encrypt(ccm_nonce, b"BandProbe companion device test vector!", None).hex(),
    "ctr": (enc.update(ctr_in) + enc.finalize()).hex(),
    "nonce_cmd": (f_varint(1, 1) + f_varint(2, 26) + f_bytes(3, f_bytes(30, f_bytes(1, phone)))).hex(),
    "confirm_cmd": confirm_cmd.hex(),
    "wrong_key_rejected": True,
    "session_frame": frame(2, 0, start).hex(),
    "drained": ["3:7:0102aa", "1:9:"],
    "leftover": "a5a503",
    "battery_parsed": 87,
    "battery_cmd": (f_varint(1, 2) + f_varint(2, 1)).hex(),
    "realtime_start": (f_varint(1, 8) + f_varint(2, 45)).hex(),
    "realtime_stop": (f_varint(1, 8) + f_varint(2, 46)).hex(),
    "live_parsed": "8421/312/74/9",
    # gnss(18).gps_info(3){timestamp 1, longitude 2, latitude 3, altitude 4}; doubles are wire type 1, little-endian
    "gps_info": (f_varint(1, 16) + f_varint(2, 2) + f_bytes(18, f_bytes(3, f_varint(1, 1760000000)
                 + varint(2 << 3 | 1) + struct.pack("<d", 28.9784) + varint(3 << 3 | 1) + struct.pack("<d", 41.0082)
                 + varint(4 << 3 | 1) + struct.pack("<d", 35.5)))).hex(),
    "gps_info_no_altitude": (f_varint(1, 16) + f_varint(2, 2) + f_bytes(18, f_bytes(3, f_varint(1, 1760000000)
                 + varint(2 << 3 | 1) + struct.pack("<d", 151.2093) + varint(3 << 3 | 1) + struct.pack("<d", -33.8688)))).hex(),
    # Gadgetbridge setCurrentTime: local date/time, sint32 (zigzag) 15-min offsets, name, isNot24hour
    "clock_istanbul": clock(1760000000, "Europe/Istanbul", True),
    "clock_newyork_12h": clock(1760000000, "America/New_York", False),
    # docs/SLEEP-WRITEBACK.md: Command{8,41}, fitness(10).sleepResult(37), one section(1) per sleep
    "sleep_result": sleep_result(sleep_section(12, 437 * 60, 1794090600, 1794117600, 56, 96)),
    "sleep_result_two": sleep_result(
        sleep_section(-16, 437 * 60, 1794090600, 1794117600, 56, 96, extra=(1794089700, 26220, 82, 91, 15)),
        sleep_section(-16, 45 * 60, 1794140000, 1794143000, 0, 0)),
    "sleep_result_empty": sleep_result(),
    # docs/ACTIVITY.md section 2.2
    "activity_today": "0808100152042a020800",
    "activity_past": "08081002",
    "activity_fetch": "080810035209120700f15365040001",
    "activity_ack": (f_varint(1, 8) + f_varint(2, 5) + f_bytes(10, f_bytes(3, bytes.fromhex("00f15365040001")))).hex(),
    "notify_cmd": (f_varint(1, 7) + f_varint(2, 0) + f_bytes(9, f_bytes(3, f_bytes(1,
        f_bytes(1, b"dev.cobanov.freeband") + f_bytes(2, b"Freeband") + f_bytes(3, "Başlık".encode()) + f_bytes(4, b"")
        + f_bytes(5, b"Merhaba") + f_bytes(6, __import__("datetime").datetime.fromtimestamp(1760000000, __import__("datetime").timezone.utc).strftime("%Y%m%dT%H%M%S").encode())
        + f_varint(7, 42))))).hex(),
    "find_start": (f_varint(1, 2) + f_varint(2, 18) + f_bytes(4, f_varint(5, 0))).hex(),
    "find_stop": (f_varint(1, 2) + f_varint(2, 18) + f_bytes(4, f_varint(5, 1))).hex(),
    # docs/STAY-CONNECTED.md section 1: the phone's stop; the band's 0 or missing value starts, others stop
    "find_phone_stop": "0802101122022801",
    "find_phone_parsed": ["true", "false", "true", "nil", "nil"],
    # (next, nack): resend nack..next-1 mod 256 when 0 < next-nack <= 32 (the TX window)
    "resend_seqs": [[(nack + i) % 256 for i in range((next - nack) % 256)] if 0 < (next - nack) % 256 <= 32 else []
                    for next, nack in [(10, 10), (10, 7), (3, 250), (40, 8), (40, 7), (10, 11)]],
}
# Health monitoring settings: the expected bytes are built here field by field, in the order the
# band sent them; a changed field keeps its place, a new one goes to the end.
def hr_body(disabled, interval, sleep, tail9_11=True):
    return (f_varint(1, disabled) + f_varint(2, interval) + f_varint(3, 1) + f_varint(4, 120)
            + f_bytes(5, f_varint(1, sleep)) + f_varint(7, 1) + f_bytes(8, f_varint(1, 0) + f_varint(2, 40))
            + f_varint(9, 2) + (f_varint(10, 0) if tail9_11 else b"") + f_varint(11, 1)
            + f_varint(20, 300) + f_bytes(21, b"ab") + bytes([0xB5, 0x01, 1, 2, 3, 4]))
def mon_set(sub, field, body): return (f_varint(1, 8) + f_varint(2, sub) + f_bytes(10, f_bytes(field, body))).hex()
want.update({
    # the stand-up reminder is asked last: the three before it go out as they did without it
    "mon_get": [(f_varint(1, 8) + f_varint(2, s)).hex() for s in (8, 10, 14, 12)],
    "mon_reply": hr_body(0, 30, 1).hex(),
    "mon_reply_other": True,
    "mon_hr_parsed": "every(30)/true",
    # field 10 came back as 0 (the band doesn't have it), so it is not sent
    "mon_hr_1min": mon_set(11, 8, hr_body(0, 1, 1, tail9_11=False)),
    "mon_hr_off": mon_set(11, 8, hr_body(1, 30, 1, tail9_11=False)),
    "mon_hr_smart_nosleep": mon_set(11, 8, hr_body(0, 0, 0, tail9_11=False)),
    "mon_hr_empty_smart": mon_set(11, 8, f_varint(1, 0) + f_varint(2, 0) + f_bytes(5, f_varint(1, 0)) + f_varint(7, 1)),
    "mon_hr_garbage": "nil",
    "mon_spo2_parsed": 0,
    "mon_spo2_allday": mon_set(9, 7, f_varint(1, 1) + f_varint(2, 2) + f_bytes(4, f_varint(1, 1) + f_varint(2, 90))),
    "mon_stress_parsed": False,
    "mon_stress_on": mon_set(15, 10, f_varint(1, 1) + f_bytes(2, f_varint(1, 1) + f_varint(2, 0))),
})
# Heart rate and blood oxygen alerts, field by field again: an alert that is turned off keeps its
# limit; 9, 10 and 11 go back only when the band sent something other than 0.
def hr_alerts(high, low, breathing=None, rhythm=None, rate=None):
    out = (f_varint(1, 0) + f_varint(2, 10) + f_varint(3, high[0]) + f_varint(4, high[1])
           + f_bytes(5, f_varint(1, 1) + f_varint(2, 9)) + f_bytes(6, f_varint(1, 0) + f_varint(2, 180))
           + f_varint(7, 1) + f_bytes(8, f_varint(1, low[0]) + f_varint(2, low[1]) + f_varint(3, 7)))
    for number, value in ((9, breathing), (10, rhythm), (11, rate)):
        if value is not None:
            out += f_varint(number, value)
    return out + f_varint(20, 300)
def spo2_alerts(enabled, limit, mode=2):
    return (f_varint(1, 1) + f_varint(2, mode) + f_varint(3, 0)
            + f_bytes(4, f_varint(1, enabled) + f_varint(2, limit) + f_varint(3, 5)) + f_bytes(21, b"ab"))
def hr_cmd(body): return mon_set(11, 8, body)
def spo2_cmd(body): return mon_set(9, 7, body)
loud = dict(breathing=2, rhythm=2, rate=2)
ones = dict(breathing=1, rhythm=1, rate=1)
plain_head = f_varint(1, 0) + f_varint(2, 10) + f_bytes(5, f_varint(1, 1)) + f_varint(7, 1)
want.update({
    "alert_limits": [[100, 110, 120, 130, 140, 150], [40, 45, 50], [80, 85, 90]],
    "alert_parsed": ["off, off", "on 120, on 40", "on 125, on 0", "none, none", "off", "on 90", "none"],
    "alert_high_on": hr_cmd(hr_alerts((1, 130), (0, 45), rate=1)),
    "alert_high_changed": hr_cmd(hr_alerts((1, 150), (1, 40), **loud)),
    "alert_high_off": hr_cmd(hr_alerts((0, 120), (1, 40), **loud)),
    "alert_low_on": hr_cmd(hr_alerts((0, 100), (1, 50), rate=1)),
    "alert_low_changed": hr_cmd(hr_alerts((1, 120), (1, 45), **loud)),
    "alert_low_off": hr_cmd(hr_alerts((1, 120), (0, 40), **loud)),
    "alert_spo2_on": spo2_cmd(spo2_alerts(1, 85)),
    "alert_spo2_changed": spo2_cmd(spo2_alerts(1, 80, mode=0)),
    "alert_spo2_off": spo2_cmd(spo2_alerts(0, 90, mode=0)),
    "alert_odd_low_on": hr_cmd(hr_alerts((1, 125), (1, 0), rhythm=3)),
    "alert_odd_high_off": hr_cmd(hr_alerts((0, 125), (1, 0), rhythm=3)),
    "alert_zeros_high": hr_cmd(hr_alerts((1, 100), (0, 45))),
    "alert_plain_high": hr_cmd(plain_head + f_varint(3, 1) + f_varint(4, 110)),
    "alert_plain_low": hr_cmd(plain_head + f_bytes(8, f_varint(1, 0))),
    "alert_plain_spo2": spo2_cmd(f_varint(2, 2) + f_varint(1, 1) + f_bytes(4, f_varint(1, 1) + f_varint(2, 90))),
    "alert_broken": ["nil", "nil", "nil"],
    "switch_parsed": ["none none", "true true", "false false", "none none", "none none"],
    "switch_rhythm_off": hr_cmd(hr_alerts((0, 100), (0, 45), breathing=1, rhythm=2, rate=1)),
    "switch_rhythm_on": hr_cmd(hr_alerts((1, 120), (1, 40), breathing=2, rhythm=1, rate=2)),
    "switch_rate_off": hr_cmd(hr_alerts((0, 100), (0, 45), breathing=1, rhythm=1, rate=2)),
    "switch_rate_on": hr_cmd(hr_alerts((1, 120), (1, 40), breathing=2, rhythm=2, rate=1)),
    "switch_absent": ["nil", "nil", "nil", "nil"],
})
# Body details, goals and the goal alert (docs/BODY-GOALS.md): 8/0 with health(10).userInfo(1), whose
# weight is a float; the alert 8/21 and 8/22 with field 13; the goals 8/42 and 8/43 with field 38.
def userinfo(cm, kg, born, sex, rate, kcal, steps, hours, minutes):
    return (f_varint(1, cm) + bytes([2 << 3 | 5]) + struct.pack("<f", kg) + f_varint(3, born) + f_varint(4, sex)
            + f_varint(5, rate) + f_varint(6, kcal) + f_varint(7, steps) + f_varint(9, hours) + f_varint(11, minutes))
def gmsg(sub, status=0, field=None, body=b""):
    out = f_varint(1, 8) + f_varint(2, sub)
    if field is not None: out += f_bytes(10, f_bytes(field, body))
    if status is not None: out += f_varint(100, status)
    return out.hex()
def gbody(*values): return (f_varint(1, 8) + f_varint(2, 0) + f_bytes(10, f_bytes(1, userinfo(*values)))).hex()
def gset(sub, field, body): return (f_varint(1, 8) + f_varint(2, sub) + f_bytes(10, f_bytes(field, body))).hex()
def galert(enabled, second): return f_varint(1, enabled) + f_varint(2, second) + f_bytes(7, b"abc")
def goals(current, supported=(1, 2, 3, 4)):
    return (b"".join(f_bytes(1, f_varint(1, i) + (f_varint(2, 300) if n == 0 else b"")) for n, i in enumerate(current))
            + b"".join(f_bytes(2, f_varint(1, i)) for i in supported)
            + bytes([0x2D, 1, 2, 3, 4]) + bytes([0x31, 1, 2, 3, 4, 5, 6, 7, 8]))
# 208 - 0.7 x the completed age: 36 the day before the birthday (182.8), 37 on it (182.1)
MAN_BEFORE, MAN_AFTER = (181, 72.5, 19890615, 1, 183, 450, 8500, 11, 35), (181, 72.5, 19890615, 1, 182, 450, 8500, 11, 35)
WOMAN = (164, 58.4, 20000229, 2, 191, 2000, 30000, 6, 240)
MAN_CMD = gbody(*MAN_BEFORE)
def logged(name, data, status=None): return f"{name}, {len(bytes.fromhex(data))} bytes" + ("" if status is None else f", status {status}")
def gsent(*end): return [MAN_CMD, *end]
ALERT_ASK, ALERT_OFF = "08081015", gset(22, 13, galert(0, 0))
def written(end): return [ALERT_ASK, ALERT_OFF, "pause 1", ALERT_ASK, "finish", "keep", end]
want.update({
    "goal_cmds": [MAN_CMD, gbody(*MAN_AFTER), gbody(*WOMAN), gbody(*WOMAN)],
    "goal_max_hr": ["183", "182", "191", "182", "-"],
    "goal_missing": ["sex birthDate height weight steps calories standing moving", " but sends", "sex", "birthDate",
                     "birthDate", "birthDate", "height", "weight", "steps", "calories", "standing", "moving"],
    "goal_log": [logged("8/0", MAN_CMD), logged("8/0", gmsg(0), 0), logged("8/0", gmsg(0, field=1, body=f_varint(1, 181)), 0),
                 "not a command, 5 bytes", "8/21 08081015", "8/42 0808102a"],
    "goal_summary": ["8/0, status 0", "8/0, no status"],
    "goal_send": [gsent("finish", "keep", "accepted"), gsent("finish", "keep", "unclear"), gsent("finish", "keep", "refused(2)"),
                  gsent("08021001", "finish", "drop", "silent"),
                  gsent("08021001", "-", "finish", "keep", "unconfirmed"), gsent("drop", "interrupted"), gsent("-", "-", "finish", "keep", "accepted")],
    "goal_alert_values": ["1", "0", "nil", "nil", "nil", "nil", "nil", "nil"],
    "goal_alert_changed": [ALERT_OFF, gset(22, 13, galert(1, 1)), "nil"],
    "goal_third_values": ["3", "4", "nil", "nil", "nil", "nil", "nil", "nil", "nil"],
    "goal_third_changed": [gset(43, 38, goals([2, 1, 4])), gset(43, 38, goals([3, 2, 1])), "nil"],
    "goal_runs": [
        [ALERT_ASK, "finish", "keep", "1: done"],
        written("0: done"),
        written("1: unchanged refused(1)"),
        written("1: unchanged unclear"),
        [ALERT_ASK, ALERT_OFF, ALERT_ASK, "finish", "drop", "1: unchanged silent"],
        [ALERT_ASK, ALERT_OFF, ALERT_ASK, "finish", "drop", "0: done"],
        [ALERT_ASK, ALERT_OFF, "pause 1", ALERT_ASK, "finish", "drop", "nil: unknown"],
        [ALERT_ASK, ALERT_OFF, "pause 1", "drop", "nil: unknown"],
        [ALERT_ASK, "finish", "keep", "1: done"],
        [ALERT_ASK, "finish", "keep", "nil: not sent"],
        [ALERT_ASK, "finish", "keep", "nil: failed refused(1)"],
        [ALERT_ASK, "finish", "drop", "nil: failed silent"],
        [ALERT_ASK, "drop", "nil: failed interrupted"],
        ["0808102a", "finish", "keep", "3: done"],
        ["0808102a", gset(43, 38, goals([2, 1, 4])), "pause 1", "0808102a", "finish", "keep", "4: done"],
    ],
    "goal_profile_old": "40/-/female/170/-,-,-,-",
    "goal_profile_round": True,
    "goal_profile_days": [28, 29, 28, 29, 29, 30, 31, 31],
    # from an age alone to a date, a February too short, a leap year, then a part missing
    "goal_profile_births": ["1990", "36/19900615/unknown/-/-,-,-,-", "36/-/unknown/-/-,-,-,-", "34/19920229/unknown/-/-,-,-,-",
                            "36/-/unknown/-/-,-,-,-", "36/-/unknown/-/-,-,-,-", "36/-/unknown/-/-,-,-,-",
                            "36/-/unknown/-/-,-,-,-", "-/-/unknown/-/-,-,-,-"],
    "goal_profile_years": ["37/19890615/male/181/8500,450,11,35", "35/-/male/181/8500,450,11,35", "-/-/male/181/8500,450,11,35"],
    "goal_profile_year_shown": ["1989", "1996", "-", "1996"],
    "goal_profile_ages": ["36", "37", "-", "-"],
    "goal_profile_merge": ["37/19890615/female/150/8500,450,11,35", "50/-/female/150/8500,450,11,35"],
})
# The stand-up reminder, field by field again: field 3 inside the start time and fields 5, 20 and 21
# are never changed; a changed field keeps its place, a new one goes to the end.
def hm(hour, minute): return f_varint(1, hour) + f_varint(2, minute)
def stand(on=1, start=(9, 0), end=(18, 30), quiet=0, quiet_start=(12, 0), quiet_end=(13, 15)):
    return (f_varint(1, on) + f_bytes(2, hm(*start) + f_varint(3, 7)) + f_bytes(3, hm(*end)) + f_varint(4, quiet)
            + f_varint(5, 2) + f_bytes(6, hm(*quiet_start)) + f_bytes(7, hm(*quiet_end)) + f_varint(20, 300) + f_bytes(21, b"ab"))
def stand_cmd(body): return mon_set(13, 9, body)
night = dict(start=(22, 0), end=(6, 0))
times_only = f_bytes(2, hm(9, 0)) + f_bytes(3, hm(18, 30))
def lunch(start=(12, 0), end=(14, 0)): return f_bytes(6, hm(*start)) + f_bytes(7, hm(*end))
want.update({
    "stand_reply": stand().hex(),
    "stand_reply_none": [True] * 5,
    "stand_parsed": [
        "on 9:0-18:30 quiet off 12:0-13:15",
        "on 22:0-6:0 quiet on 12:0-13:15",
        "on --- quiet - ---",
        "on 9:0-18:30 quiet off ---",
        "on 8:0-17:0 quiet - ---",
        "none", "none", "none",
        "on --- quiet off 12:0-13:15",
        "on --18:30 quiet - ---",
    ],
    "stand_off": stand_cmd(stand(on=0, quiet=1)),
    "stand_on": stand_cmd(stand(on=1)),
    "stand_start": stand_cmd(stand(start=(7, 45))),
    "stand_end": stand_cmd(stand(end=(21, 0))),
    "stand_quiet_on": stand_cmd(stand(quiet=1)),
    "stand_quiet_off": stand_cmd(stand(quiet=0)),
    "stand_quiet_start": stand_cmd(stand(quiet=1, quiet_start=(11, 30))),
    "stand_quiet_end": stand_cmd(stand(quiet=1, quiet_end=(14, 0))),
    "stand_all": stand_cmd(stand(on=0, start=(0, 0), end=(23, 59), quiet=1, quiet_start=(0, 0), quiet_end=(23, 59))),
    "stand_nothing": stand_cmd(stand()),
    "stand_no_minute": stand_cmd(f_varint(1, 1) + f_bytes(2, hm(8, 30)) + f_bytes(3, hm(17, 0))),
    "stand_plain_off": stand_cmd(f_varint(1, 0)),
    "stand_plain_quiet": stand_cmd(f_varint(1, 1) + f_varint(4, 1) + lunch()),
    "stand_plain_hours": stand_cmd(f_varint(1, 1) + f_bytes(2, hm(10, 0)) + f_bytes(3, hm(16, 0))),
    "stand_default_quiet": stand_cmd(f_varint(1, 1) + times_only + f_varint(4, 1) + lunch()),
    "stand_own_quiet": stand_cmd(f_varint(1, 1) + times_only + f_varint(4, 1) + lunch(start=(12, 30))),
    "stand_odd_allowed": [stand_cmd(stand(on=0, quiet=1, **night)), stand_cmd(stand(on=1, quiet=1, **night)),
                          stand_cmd(stand(quiet=0, **night))],
    "stand_hours_past_quiet": stand_cmd(stand(start=(14, 0))),
    "stand_refused": ["nil"] * 19,
    "stand_problems": ["fine", "fine", "endNotAfterStart", "endNotAfterStart", "quietEndNotAfterStart",
                       "quietOutsideHours", "quietOutsideHours", "fine", "fine", "fine"],
    "stand_shown": [
        "on 9:0-18:30 quiet off 12:0-13:15",
        "off 8:0-20:0 quiet on 12:15-12:45",
        "on 9:0-18:30 quiet on 12:0-14:0",
        "on --15:0 quiet - ---",
    ],
    "stand_saving": [
        "- --- quiet on ---",
        "- --- quiet on 12:0-14:0",
        "- 8:0-- quiet - ---",
    ],
})
# The band's state: charging is battery state 1 (2 and 3 are not); the 2/78 reply is not read;
# the 2/79 push is {charging 1: 1 yes / 2 no, wearing 2, sleep 3}.
want.update({
    "battery_charging": ["false", "true", "false", "nil"],
    "battery_bounds": [0, 100, 999, 999],
    "battery_level_with_state": 82,
    "state_basic_not_read": "nil",
    "state_pushed": "false/true/false",
    # a push with only charging (2 = no): the other parts are not in it
    "state_pushed_one_field": "false/nil/nil",
})
want.update(bind_want)

# Watch faces (docs/WATCH-FACES.md): list 4/0, show 4/1, delete 4/2, payload in field 6. A run is what
# the phone sends or does after each event, whether it keeps the connection, then the end.
ONE, TWO, THREE = "123456789", "234567890123", "345678901"
def face(id, name, current, deletable, more=b""):
    return f_bytes(1, f_bytes(1, id.encode()) + f_bytes(2, name.encode()) + f_varint(3, current) + f_varint(4, deletable) + more)
def face_write(sub, id): return (f_varint(1, 4) + f_varint(2, sub) + f_bytes(6, f_bytes(2, id.encode()))).hex()
ASK, SHOW, DELETE = "08041000", face_write(1, TWO), face_write(2, TWO)
ON_ONE, ON_TWO = f"{ONE}* {TWO} {THREE}: ", f"{ONE} {TWO}* {THREE}: "
want.update({
    "face_list_cmd": ASK,
    "face_show_cmd": "08041001320e120c323334353637383930313233",
    "face_delete_cmd": "08041002320b1209333435363738393031",
    "face_list_in": (f_varint(1, 4) + f_varint(2, 0) + f_bytes(6, f_bytes(1, face(ONE, "Halka", 1, 0)
        + face(TWO, "数字", 0, 1, f_varint(5, 65536) + f_bytes(7, b"#000") + f_varint(11, 2)) + face(THREE, "", 0, 1)))).hex(),
    "face_list_parsed": f"{ONE}/Halka/true/false;{TWO}/数字/false/true;{THREE}//false/true",
    "face_list_bare": f"{ONE}//false/false",
    "face_list_empty": "",
    "face_list_bad": ["nil"] * 6,
    "face_answers": ["accepted", "refused 0", "unclear", "refused 3", "unclear", "unclear", "none"],
    "face_summary": ["3 watch face(s)", f'  {ONE} "Halka" 3=1 4=0', f'  {TWO} "数字" 3=0 4=1 5=65536 7=4 bytes 11=2', f'  {THREE} "" 3=0 4=1'],
    "face_run_read": [ASK, "finish", "keep", ON_ONE + "done"],
    "face_run_show": [ASK, SHOW, "pause 1", ASK, "finish", "keep", ON_TWO + "done"],
    "face_run_strays": [ASK, "-", SHOW, "-", "-", "-", "pause 1", "-", ASK, "finish", "keep", ON_ONE + "unchanged, accepted"],
    "face_run_show_refused": [ASK, SHOW, "pause 1", ASK, "finish", "keep", ON_ONE + "unchanged, refused 0"],
    "face_run_show_error": [ASK, SHOW, "pause 1", ASK, "finish", "keep", ON_ONE + "unchanged, refused 4"],
    # no answer: the list is asked for again, the write is not sent again, and the connection is given up
    "face_run_show_silent": [ASK, SHOW, ASK, "finish", "drop", ON_ONE + "unchanged, silent"],
    "face_run_show_silent_done": [ASK, SHOW, ASK, "finish", "drop", ON_TWO + "done"],
    "face_run_show_already": [ASK, "finish", "keep", ON_TWO + "done"],
    "face_run_delete": [ASK, DELETE, "pause 1", ASK, "finish", "keep", f"{ONE}* {THREE}: done"],
    "face_run_delete_kept": [ASK, DELETE, "pause 1", ASK, "finish", "keep", ON_ONE + "unchanged, accepted"],
    # nothing may be sent
    "face_run_delete_shown": [ASK, "finish", "keep", ON_TWO + "not sent, current"],
    "face_run_delete_builtin": [ASK, "finish", "keep", ON_TWO + "not sent, builtIn"],
    "face_run_delete_gone": [ASK, "finish", "keep", ON_ONE + "not sent, gone"],
    "face_run_delete_twins": [ASK, "finish", "keep", "nil: not sent, unreadable"],
    "face_run_read_silent": [ASK, "finish", "drop", "nil: failed, silent"],
    "face_run_read_error": [ASK, "finish", "keep", "nil: failed, refused 1"],
    "face_run_lost_before": [ASK, "drop", "nil: failed, interrupted"],
    # the write went out and nobody knows what became of it
    "face_run_lost_sent": [ASK, DELETE, "drop", "nil: unknown, none"],
    "face_run_lost_answered": [ASK, DELETE, "pause 1", "drop", "nil: unknown, accepted"],
    "face_run_reread_silent": [ASK, DELETE, "pause 1", ASK, "finish", "drop", "nil: unknown, accepted"],
})
# Alarms (docs/ALARMS.md): list 17/0, add 17/1, change 17/2, delete 17/4, payload in field 19.
# `more`: seconds, a label and a field 9 in the details and a field 3 next to them. `added`: a days field the
# alarm didn't have, which goes to the end.
def adetails(h, m, mode, days=None, on=1, smart=2, more=False, added=None):
    d = f_bytes(2, f_varint(1, h) + f_varint(2, m) + (f_varint(3, 30) if more else b"")) + f_varint(3, mode)
    if days is not None: d += f_varint(4, days)
    d += f_varint(5, on)
    if more: d += f_bytes(6, "Koşu".encode())
    d += f_varint(7, smart)
    if more: d += f_varint(9, 300)
    return d if added is None else d + f_varint(4, added)
def alarm(id, *a, more=False, **k):
    return f_varint(1, id) + f_bytes(2, adetails(*a, more=more, **k)) + (f_varint(3, 8) if more else b"")
def acmd(sub, payload=None): return (f_varint(1, 17) + f_varint(2, sub) + (b"" if payload is None else f_bytes(19, payload))).hex()
def alist(*alarms): return acmd(0, f_bytes(1, b"".join(f_bytes(1, a) for a in alarms) + f_varint(2, 10) + f_varint(3, 1) + f_varint(4, 1)))
def aadd(*a, **k): return acmd(1, f_bytes(2, adetails(*a, **k)))
def aedit(*a, **k): return acmd(2, f_bytes(3, alarm(*a, **k)))
def adelete(id): return acmd(4, f_bytes(5, f_varint(1, id)))
A_ASK = "08111000"
A_ADD, A_EDIT, A_DELETE = aadd(6, 45, 5, days=1 + 4, smart=1), aedit(0, 8, 0, 5, days=31, smart=1), adelete(0)
NIGHT, WORK, LATE = "0:5 once off", "7:30 days(31) on smart", "23:59 daily on"
NEW, LATER = "6:45 days(5) on smart", "8:0 days(31) on smart"
def seven(rest): return f"[1=7:0 {rest}] of 10"
def changed(cmd, *end): return [A_ASK, cmd, "pause 1", A_ASK, "finish", "keep", *end]
want.update({
    "alarm_list_cmd": A_ASK,
    "alarm_add_cmds": [aadd(0, 0, 0, smart=1), aadd(0, 5, 1), aadd(23, 59, 0, on=0), "081110019a0110120e12040806102d1805200528013801"],
    "alarm_add_days": [aadd(12, 0, 5, days=n) for n in (1, 2, 4, 8, 16, 32, 64)],
    "alarm_delete_cmds": ["081110049a01042a020800", "081110049a01052a0308ac02"],
    "alarm_repeats_on": ["nil", "days(1)", "days(64)", "days(96)", "days(126)", "daily", "nil", "nil"],
    # 0 is Monday; the week starts on Sunday, Monday, ... Saturday
    "alarm_week": ["6012345", "0123456", "1234560", "2345601", "3456012", "4560123", "5601234"],
    "alarm_day_names": ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"],
    # the alarm with the label, the seconds and the unknown fields: everything else goes back as it came
    "alarm_edit_time": aedit(2, 6, 0, 0, on=0, more=True),
    "alarm_edit_days": aedit(2, 0, 5, 5, on=0, more=True, added=64),
    "alarm_edit_daily": aedit(2, 0, 5, 1, on=0, more=True),
    "alarm_edit_on": aedit(2, 0, 5, 0, on=1, more=True),
    "alarm_edit_smart": aedit(2, 0, 5, 0, on=0, smart=1, more=True),
    "alarm_edit_all": aedit(2, 23, 0, 5, smart=1, more=True, added=3),
    "alarm_edit_nothing": "finish",
    "alarm_edit_work": aedit(0, 7, 30, 0),
    "alarm_list_in": alist(alarm(2, 0, 5, 0, on=0, more=True), alarm(0, 7, 30, 5, days=31, smart=1), alarm(5, 23, 59, 1)),
    "alarm_list_parsed": f"[2={NIGHT}; 0={WORK}; 5={LATE}] of 10",
    "alarm_list_empty": "[] of 10",
    "alarm_list_no_limit": f"[5={LATE}] of ?",
    "alarm_list_band10": "[2=6:30 once off; 0=7:0 days(3) on smart] of 10",
    "alarm_list_repeats": [seven(r + " on") for r in ("once", "once", "daily", "other(2, nil)", "other(3, nil)", "days(31)", "days(1)", "days(64)", "daily",
                           "other(5, Optional(0))", "other(5, nil)", "other(5, Optional(128))", "other(6, Optional(2))", "other(15, nil)")],
    "alarm_list_smart": [seven("daily on" + s) for s in (" smart", "", "", "", "")],
    "alarm_list_bad": ["nil"] * 19,
    "alarm_list_one_bad": "nil",
    "alarm_summary": ["3 alarm(s), room for 10 3=1 4=1", "  id 2 00:05 mode 0 days - on 0 smart 2 6=5 bytes 9=300 3=8",
                      "  id 0 07:30 mode 5 days 31 on 1 smart 1", "  id 5 23:59 mode 1 days - on 1 smart 2"],
    "alarm_summary_none": True,
    "alarm_answers": ["accepted", "accepted", "unclear", "accepted", "refused 4", "refused 3"],
    "alarm_answers_edit": ["accepted", "accepted", "none", "unclear", "refused 5"],
    "alarm_run_read": [A_ASK, "finish", "keep", "2 0 5: done"],
    "alarm_run_read_bad": [A_ASK, "finish", "keep", "nil: not sent, unreadable"],
    "alarm_run_read_silent": [A_ASK, "finish", "drop", "nil: failed, silent"],
    "alarm_run_read_error": [A_ASK, "finish", "keep", "nil: failed, refused 1"],
    "alarm_run_add": changed(A_ADD, "2 1 0 5: done"),
    "alarm_run_add_strays": [A_ASK, "-", A_ADD, "-", "-", "-", "pause 1", "-", A_ASK, "-", "finish", "keep", "2 1 0 5: done"],
    "alarm_run_add_ninth": [A_ASK, A_ADD, "drop", "nil: unknown, none"],
    "alarm_run_add_kept_out": changed(A_ADD, "2 0 5: unchanged, refused 1"),
    "alarm_run_add_yes_only": changed(A_ADD, "2 0 5: unchanged, accepted"),
    # no answer: asked again, not sent again, and the connection is given up
    "alarm_run_add_silent": [A_ASK, A_ADD, A_ASK, "finish", "drop", "2 0 5: unchanged, silent"],
    "alarm_run_add_silent_done": [A_ASK, A_ADD, A_ASK, "finish", "drop", "2 1 0 5: done"],
    "alarm_run_add_renumbered": changed(A_ADD, "0 1 2 3: done"),
    "alarm_run_add_other_time": changed(A_ADD, f"2 1 0 5: different, missing [{NEW}], unexpected [6:30 once off]"),
    "alarm_run_add_not_smart": changed(A_ADD, f"2 1 0 5: different, missing [{NEW}], unexpected [6:45 days(5) on]"),
    "alarm_run_add_loses_one": changed(A_ADD, f"2 1 5: different, missing [{WORK}], unexpected []"),
    "alarm_run_full": [A_ASK, "finish", "keep", "0 1 2 3 4 5 6 7 8 9: not sent, full(10)"],
    "alarm_run_no_limit": [A_ASK, "finish", "keep", "5: not sent, noLimit"],
    "alarm_run_unreadable": [A_ASK, "finish", "keep", "nil: not sent, unreadable"],
    "alarm_run_changed_gone": [A_ASK, "finish", "keep", "2 5: not sent, changed"],
    "alarm_run_changed_new": [A_ASK, "finish", "keep", "2 1 0 5: not sent, changed"],
    "alarm_run_changed_off": [A_ASK, "finish", "keep", "2 0 5: not sent, changed"],
    "alarm_run_changed_other": [" | ".join([A_ASK, "finish", "keep", "2 0 5: not sent, changed"])] * 3,
    "alarm_run_other_type": [A_ASK, "-", A_ADD, "-", "pause 1", A_ASK, "-", "finish", "keep", "2 1 0 5: done"],
    "alarm_run_changed_number": [A_ASK, "finish", "keep", "0 2 5: not sent, changed"],
    "alarm_run_never_seen": [A_ASK, "finish", "keep", "2 5: not sent, changed"],
    "alarm_run_reordered": [A_ASK, aedit(0, 8, 0, 5, days=31, smart=1, more=True), "drop", "nil: unknown, none"],
    "alarm_run_edit": changed(A_EDIT, "2 0 5: done"),
    "alarm_run_edit_five": changed(A_EDIT, "2 0 5: done"),
    "alarm_run_edit_strays": [A_ASK, "-", A_EDIT, "-", "-", "-", "pause 1", "-", A_ASK, "-", "finish", "keep", "2 0 5: done"],
    "alarm_run_edit_refused": changed(A_EDIT, "2 0 5: unchanged, refused 3"),
    "alarm_run_edit_bare": changed(A_EDIT, "2 0 5: unchanged, unclear"),
    "alarm_run_edit_nothing": [A_ASK, "finish", "keep", "2 0 5: done"],
    "alarm_run_edit_added": changed(A_EDIT, f"2 0 5 1: different, missing [], unexpected [{WORK}]"),
    "alarm_run_delete": changed(A_DELETE, "2 5: done"),
    "alarm_run_delete_other": changed(A_DELETE, f"2 0: different, missing [{LATE}], unexpected [{WORK}]"),
    "alarm_run_delete_kept": changed(A_DELETE, "2 0 5: unchanged, accepted"),
    "alarm_run_lost_before": [A_ASK, "drop", "nil: failed, interrupted"],
    "alarm_run_lost_sent": [A_ASK, A_DELETE, "drop", "nil: unknown, none"],
    "alarm_run_lost_answered": [A_ASK, A_DELETE, "pause 1", "drop", "nil: unknown, accepted"],
    "alarm_run_reread_silent": [A_ASK, A_DELETE, "pause 1", A_ASK, "finish", "drop", "nil: unknown, accepted"],
    "alarm_run_reread_bad": changed(A_DELETE, "nil: unknown, accepted"),
})
# Do Not Disturb (docs/DO-NOT-DISTURB.md): read 2/22, change 2/23, in system(4).timing_setting(11).
# `more`: seconds in the times and a field 9 and a field 10 in the setting.
def qtime(h, m, more=False): return f_varint(1, h) + f_varint(2, m) + (f_varint(3, 30) if more else b"")
def qbody(mode, start=None, end=None, days=None, stamp=None, more=False):
    s = f_varint(1, mode)
    if start is not None: s += f_bytes(2, qtime(*start, more=more))
    if end is not None: s += f_bytes(3, qtime(*end, more=more))
    if days is not None: s += f_varint(4, days)
    if stamp is not None: s += f_varint(5, stamp)
    return s + (f_varint(9, 300) + f_bytes(10, b"Gece") if more else b"")
def qset(body): return (f_varint(1, 2) + f_varint(2, 23) + f_bytes(4, f_bytes(11, body))).hex()
def qfull(mode, start=(22, 0), end=(7, 0)): return qset(qbody(mode, start, end, 31, 1_790_000_000, True))
Q_ASK = "08021016"
Q_OFF, Q_ON, Q_SMART, Q_NIGHT, Q_LATER = qfull(2), qfull(0), qfull(3), qfull(1), qfull(1, (23, 30), (0, 15))
def said(mode, times=" from 22:0 to 7:0", days=" days 31"): return mode + times + days
NIGHT_SAID, OFF_SAID, LATER_SAID = said("scheduled"), said("off"), said("scheduled", " from 23:30 to 0:15")
def qchanged(cmd, end): return [Q_ASK, cmd, "pause 1", Q_ASK, "finish", "keep", end]
want.update({
    "dnd_read_cmd": Q_ASK,
    # the first is the bytes written out in the notes, the second the shortest change there is
    "dnd_cmd_plain": ["0802101722105a0e08011204081610001a0408071000", "0802101722105a0e08021204081610001a0408071000"],
    "dnd_cmd_modes": [Q_OFF, Q_ON, Q_SMART],
    "dnd_cmd_times": [Q_LATER, qfull(1, (0, 0), (12, 5))],
    "dnd_cmd_added": qset(f_varint(1, 1) + f_varint(4, 96) + f_bytes(2, qtime(23, 30)) + f_bytes(3, qtime(0, 15))),
    "dnd_cmd_end_only": qfull(1, (22, 0), (6, 30)),
    "dnd_cmd_unreadable": ["nil"] * 3,
    "dnd_parsed": ["on", "off", "smart", NIGHT_SAID, OFF_SAID, LATER_SAID, "off days 96", "off from 22:0",
                   "scheduled from 0:0 to 23:59", "on"],
    "dnd_bad": ["nil"] * 26,
    "dnd_answers": ["accepted", "refused 3", "unclear", "none", "accepted", "unclear"],
    "dnd_run_read": [Q_ASK, "finish", "keep", NIGHT_SAID + ": done"],
    "dnd_run_read_bad": [Q_ASK, "finish", "keep", "nil: not sent, unreadable"],
    "dnd_run_read_silent": [Q_ASK, "08021001", "finish", "drop", "nil: failed, silent"],
    "dnd_run_not_shared": [Q_ASK, "08021001", "-", "finish", "keep", "nil: not shared"],
    "dnd_run_lost_checking": [Q_ASK, "08021001", "drop", "nil: failed, interrupted"],
    "dnd_run_read_refused": [Q_ASK, "finish", "keep", "nil: failed, refused 1"],
    "dnd_run_off": qchanged(Q_OFF, OFF_SAID + ": done"),
    "dnd_run_on": qchanged(Q_ON, said("on") + ": done"),
    "dnd_run_smart": qchanged(Q_SMART, said("smart") + ": done"),
    "dnd_run_schedule": qchanged(Q_NIGHT, NIGHT_SAID + ": done"),
    "dnd_run_midnight": qchanged(Q_LATER, LATER_SAID + ": done"),
    "dnd_run_new_times": qchanged(Q_LATER, LATER_SAID + ": done"),
    "dnd_run_news": [Q_ASK, "-", Q_OFF, "-", "pause 1", "-", Q_ASK, "-", "finish", "keep", OFF_SAID + ": done"],
    "dnd_run_news_only": [Q_ASK, Q_OFF, "-", Q_ASK, "finish", "keep", OFF_SAID + ": done"],
    "dnd_run_refused": qchanged(Q_OFF, NIGHT_SAID + ": unchanged, refused 3"),
    "dnd_run_bare": qchanged(Q_OFF, NIGHT_SAID + ": unchanged, unclear"),
    "dnd_run_silent": [Q_ASK, Q_OFF, Q_ASK, "finish", "keep", NIGHT_SAID + ": unchanged, silent"],
    "dnd_run_silent_done": [Q_ASK, Q_OFF, Q_ASK, "finish", "keep", OFF_SAID + ": done"],
    "dnd_run_other_mode": qchanged(Q_OFF, said("on") + ": different"),
    "dnd_run_other_time": qchanged(Q_LATER, said("scheduled", " from 23:30 to 1:15") + ": different"),
    "dnd_run_old_time": qchanged(Q_LATER, NIGHT_SAID + ": different"),
    "dnd_run_times_gone": qchanged(Q_OFF, "off: done"),
    "dnd_run_already": [Q_ASK, "finish", "keep", OFF_SAID + ": done"],
    "dnd_run_changed_mode": [Q_ASK, "finish", "keep", OFF_SAID + ": not sent, changed"],
    "dnd_run_changed_time": [Q_ASK, "finish", "keep", LATER_SAID + ": not sent, changed"],
    "dnd_run_never_seen": [Q_ASK, "finish", "keep", NIGHT_SAID + ": not sent, changed"],
    "dnd_run_unreadable": [Q_ASK, "finish", "keep", "nil: not sent, unreadable"],
    "dnd_run_other_days": qchanged(qset(qbody(2, (22, 0), (7, 0), 1)), "off: done"),
    "dnd_run_other_type": [Q_ASK, "-", Q_OFF, "-", "pause 1", Q_ASK, "-", "finish", "keep", OFF_SAID + ": done"],
    "dnd_run_lost_before": [Q_ASK, "drop", "nil: failed, interrupted"],
    "dnd_run_lost_sent": [Q_ASK, Q_OFF, "drop", "nil: unknown, none"],
    "dnd_run_lost_answered": [Q_ASK, Q_OFF, "pause 1", "drop", "nil: unknown, accepted"],
    "dnd_run_reread_silent": [Q_ASK, Q_OFF, "pause 1", Q_ASK, "08021001", "finish", "drop", "nil: unknown, accepted"],
    "dnd_run_reread_not_shared": [Q_ASK, Q_OFF, "pause 1", Q_ASK, "08021001", "finish", "keep", "nil: unknown, accepted"],
    "dnd_run_reread_bad": qchanged(Q_OFF, "nil: unknown, accepted"),
    "dnd_run_reread_refused": qchanged(Q_OFF, "nil: unknown, accepted"),
})
# Weather (docs/WEATHER.md 2 and 3): type 10, payload in field 12. Highest first, sint32, °C, "+00:00" for UTC.
# The input is written again here: noon is 2026-12-25 11:07:59 UTC, nine days from the 24th on.
from datetime import datetime, timedelta, timezone
from decimal import Decimal, ROUND_HALF_UP
def whole(x): return int(Decimal(str(x)).quantize(Decimal(1), rounding=ROUND_HALF_UP))
def wcmd(sub, payload=None, status=None):
    return f_varint(1, 10) + f_varint(2, sub) + (b"" if payload is None else f_bytes(12, payload)) + (b"" if status is None else f_varint(100, status))
def wvalue(unit, n): return f_bytes(1, unit.encode()) + f_sint(2, n)
def wrange(a, b): return f_sint(1, a) + f_sint(2, b)
def stamp(moment, hours):
    return moment.astimezone(timezone(timedelta(hours=hours))).strftime("%Y-%m-%dT%H:%M:%S") + f"+{hours:02d}:00"
BEAUFORT = [(0.3, 0), (1.6, 1), (3.4, 2), (5.5, 3), (8.0, 4), (10.8, 5), (13.9, 6), (17.2, 7), (20.8, 8), (24.5, 9), (28.5, 10), (32.7, 11)]
def beaufort(v): return next((n for end, n in BEAUFORT if v < end), 12)
# section 4's table: Open-Meteo's code -> the band's
BAND = {0: 0, 1: 0, 2: 1, 3: 2, 45: 18, 48: 18, 51: 7, 53: 7, 55: 7, 56: 19, 57: 19, 61: 7, 63: 8, 65: 9, 66: 19, 67: 19, 71: 14, 73: 15, 75: 16,
        77: 14, 80: 3, 81: 3, 82: 9, 85: 13, 86: 16, 95: 4, 96: 5, 97: 4, 99: 5}
NO_AIR, NOON, MIDNIGHT = wvalue("Unknown", 0), datetime(2026, 12, 25, 11, 7, 59, tzinfo=timezone.utc), datetime(2026, 12, 25, tzinfo=timezone.utc)
CITY, OLD, THEIRS = ("accu:3133895", "Tromsø"), ("accu:323786", "Ankara"), ("accu:7", "Oslo")
def meta(hours): return f_bytes(1, stamp(NOON, hours).encode()) + f_bytes(2, b"") + f_bytes(3, CITY[1].encode()) + f_bytes(4, CITY[0].encode()) + f_varint(5, 0)
def air(n):
    """The band's pair for an index: the category's name and the number."""
    if n is None: return NO_AIR
    name = next((name for end, name in ((50, "Good"), (100, "Moderate"), (150, "Unhealthy for some"), (200, "Unhealthy"),
                                        (300, "Very unhealthy")) if n <= end), "Hazardous")
    return wvalue(name, n)
def w_current(hours, aqi=None):
    return wcmd(0, f_bytes(1, f_bytes(1, meta(hours)) + f_varint(2, 15) + f_bytes(3, wvalue("℃", -13)) + f_bytes(4, wvalue("%", 81))
        + f_bytes(5, wvalue("0", 5)) + f_bytes(6, wvalue("", 0)) + f_bytes(7, air(aqi)) + f_bytes(8, b"")))
def w_forecast(sub, hours, entries): return wcmd(sub, f_bytes(2, f_bytes(1, meta(hours)) + f_bytes(2, b"".join(f_bytes(1, e) for e in entries))))
def w_daily(hours, aqi={}):
    entries = []
    for n in range(1, 8):  # today is the second of the nine; seven at most
        sky, day = BAND[[0, 71, 1, 2, 45, 63, 95, 99, 3][n]], MIDNIGHT + timedelta(days=n - 1)
        sun = ["", ""] if n < 4 else [stamp(day + timedelta(seconds=s), hours) for s in (36000, 40000)]
        entries.append(f_bytes(1, air(aqi.get(n))) + f_bytes(2, wrange(sky, sky)) + f_bytes(3, wrange(whole(2.4 - n), whole(-3.5 - n * 10))) + f_bytes(4, "℃".encode())
            + f_bytes(5, f_bytes(1, sun[0].encode()) + f_bytes(2, sun[1].encode())))
    return w_forecast(1, hours, entries)
def w_hourly(aqi=()):
    return w_forecast(2, 0, [f_bytes(1, air(aqi[n] if n < len(aqi) else None)) + f_bytes(2, wrange(0, 13 if n % 2 else 2)) + f_bytes(3, wrange(0, whole(1.5 - n)))
        + f_bytes(4, "℃".encode()) + f_bytes(6, wvalue(str(n * 15), beaufort(n))) for n in range(23)])
W_HOURLY = w_hourly()

def place(p): return f_bytes(1, p[0].encode()) + f_bytes(2, p[1].encode()) + (f_varint(9, 5) if p is THEIRS else b"")
def listed(*places): return f_bytes(4, b"".join(f_bytes(1, place(p)) for p in places))
W_ASK, W_ADD = "080a1005 5", wcmd(7, f_bytes(5, place(CITY))).hex() + " 5"
def w_remove(*places): return wcmd(8, listed(*places)).hex() + " 5"
def w_order(*places): return wcmd(6, listed(*places)).hex() + " 5"
def seen(n, position=None): return f"[{n} place(s) on the band, " + (f"the city is number {position}]" if position else "the city is not one of them]")
def answers(unit, current, daily, hourly): return f"[answers: 10/10 {unit}, 10/0 {current}, 10/1 {daily}, 10/2 {hourly}]"
W_SENT = ["weather 4", "-", "-", "-", answers(0, "none", 0, 0), "finish", "sent true"]
want.update({
    "weather_current": w_current(0).hex(),
    "weather_current_istanbul": w_current(3).hex(),
    "weather_daily": w_daily(0).hex(),
    "weather_daily_istanbul": w_daily(3).hex(),
    "weather_hourly": W_HOURLY.hex(),
    "weather_air": [w_current(0, 151).hex(), w_daily(0, {1: 100, 2: 150, 3: 200, 4: 300}).hex(), w_hourly([0, 50, 51, 101, 201, 301]).hex()],
    "weather_settings": ["080a100a620432020801", "080a100a620432020802"],
    "weather_add": W_ADD[:-2],
    "weather_conditions": [BAND.get(n, 2) for n in range(100)],
    "weather_beaufort": [0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12],
    "weather_time": ["2026-12-25T11:07:59+00:00", "2026-12-25T14:07:59+03:00", "2026-12-25T16:52:59+05:45", "2026-12-25T07:37:59-03:30"],
    "weather_places": ["accu:3133895 accu:7", "", "", "", "nil", "nil", "nil", "nil"],
    "weather_run_first": [W_ASK, seen(1, 1)] + W_SENT,
    # all four answered: it doesn't wait on
    "weather_run_new": [W_ASK, seen(0), W_ADD, W_ASK, seen(1, 1), "weather 4", "-", "-", "-", answers(0, 0, 0, 0), "finish", "sent true"],
    # the band's own entry goes back as it came
    "weather_run_behind": [W_ASK, seen(1), W_ADD, W_ASK, seen(2, 2), w_order(CITY, THEIRS)] + W_SENT,
    # only the city Freeband added before is removed
    "weather_run_other_city": [W_ASK, seen(2), w_remove(OLD), W_ADD, W_ASK, seen(2, 2), w_order(CITY, THEIRS)] + W_SENT,
    "weather_run_twice": [W_ASK, seen(3, 1), w_remove(CITY, CITY), W_ADD, W_ASK, seen(2, 2), w_order(CITY, THEIRS)] + W_SENT,
    "weather_run_no_list": [W_ASK, "[the band keeps no list of places]", W_ADD] + W_SENT,
    "weather_run_strays": [W_ASK, "-", "-", "-", seen(1, 1)] + W_SENT,
    "weather_run_add_there": [W_ASK, seen(0), W_ADD, "[the band answered 3 to 10/7]", W_ASK, seen(1, 1)] + W_SENT,
    "weather_run_add_silent": [W_ASK, seen(0), W_ADD, "[no answer to the change]", W_ASK, seen(1, 1)] + W_SENT,
    "weather_run_not_taken": [W_ASK, seen(1), W_ADD, "[the band answered 2 to 10/7]", W_ASK, seen(1), "finish", "cityRefused false"],
    "weather_run_silent": [W_ASK, "finish", "silent false"],
    "weather_run_refused": [W_ASK, "finish", "refused(4) false"],
    "weather_run_unreadable": [W_ASK, "finish", "unreadable false"],
    "weather_run_unconfirmed": [W_ASK, seen(1, 1), "weather 4", answers("none", "none", "none", "none"), "finish", "unconfirmed true"],
    "weather_run_no_days": [W_ASK, seen(1, 1), "weather 4", "-", "-", "-", answers(0, "none", 1, 1), "finish", "withoutForecast true"],
    "weather_run_no_hours": [W_ASK, seen(1, 1), "weather 4", "-", "-", "-", answers(0, "none", 0, 1), "finish", "sent true"],
    "weather_run_no_current": [W_ASK, seen(1, 1), "weather 4", "-", "-", "-", answers(0, 2, 0, 0), "finish", "refused(2) false"],
    "weather_run_lost": [W_ASK, seen(0), W_ADD, "interrupted false"],
    "weather_run_lost_sent": [W_ASK, seen(1, 1), "weather 4", "-", "interrupted false"],
    "weather_log_text": [f"10/5, {len(wcmd(5, listed(CITY, THEIRS), 0))} bytes, status 0", f"10/0, {len(w_current(0))} bytes", "10/3, 4 bytes",
                         f"not a command, {len(wcmd(5, listed(CITY), 0)) - 4} bytes", "4/0 08041000"],
    # every line of every run above, checked below: no place in any of them
    "weather_log": got.get("weather_log") or "missing",
})
leaks = [line for line in got.get("weather_log", []) + got.get("weather_log_text", []) for name, code in [(p[1], p[0][5:]) for p in (CITY, OLD, THEIRS)]
         if name in line or name.encode().hex() in line.lower() or code in line and len(code) > 1 or "accu" in line]
want["weather_log_leaks"], got["weather_log_leaks"] = [], leaks
# Apps and the file upload (docs/BAND-APPS.md): commands 20/0-4 with field 22, the upload request
# 22/0 with field 24, then data parts 02 01 | parts | number | slice of the envelope.
import io, struct, zipfile, zlib
from fractions import Fraction
def stored_zip(entries):
    files, directory = b"", b""
    for name, body in entries:
        common = struct.pack("<HHHHHIIIHH", 20, 0, 0, 0, 0x21, zlib.crc32(body), len(body), len(body), len(name), 0)
        offset = len(files)
        files += struct.pack("<I", 0x04034B50) + common + name + body
        directory += struct.pack("<IH", 0x02014B50, 20) + common + struct.pack("<HHHII", 0, 0, 0, 0, offset) + name
    return files + directory + struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, len(entries), len(entries), len(directory), len(files), 0)
MANIFEST = b'{"package":"com.example.timer","name":"Tea timer","versionName":"1.2","versionCode":3}'
RPK = stored_zip([(b"manifest.json", MANIFEST), (b"app.js", bytes(i % 251 for i in range(700)))])
assert zipfile.ZipFile(io.BytesIO(RPK)).testzip() is None
PACKED_SIZE = 212
PKG, MD5, SIZE = b"com.example.timer", hashlib.md5(RPK).digest(), len(RPK)
def app_cmd(sub, payload=None): return (f_varint(1, 20) + f_varint(2, sub) + (b"" if payload is None else f_bytes(22, payload))).hex()
def ref(package, fp): return f_bytes(1, package) + f_bytes(2, fp)
def envelope(kind, start=0):
    body = bytes([0, kind]) + MD5 + struct.pack("<I", SIZE - start) + RPK[start:]
    return body + struct.pack("<I", zlib.crc32(body))
def request(kind): return f_varint(1, 22) + f_varint(2, 0) + f_bytes(24, f_bytes(1, f_varint(1, kind) + f_bytes(2, MD5) + f_varint(3, SIZE)))
def parts(kind, slice_, start=0):
    body, size = envelope(kind, start), slice_ - 6
    total = -(-len(body) // size)
    return [(bytes([2, 1]) + struct.pack("<HH", total, i + 1) + body[i * size:(i + 1) * size]).hex() for i in range(total)]
def ready(slice_, start=0): return f"ready {len(parts(64, slice_, start))} of {slice_ - 6}"
# What the band has after `done` parts of a resumed upload, in percent of the whole file.
def share(start, done, total): return int(Fraction(start + (SIZE - start) * Fraction(done, total)) * 100 / SIZE)
def resumed(start):
    out = parts(16, 106, start)
    n = len(out)
    return [f"starts at {share(start, 0, n)}"] + out + ["windows " + " ".join(str(min(4, n - i)) for i in range(0, n, 4)), "percent 100"]
N, R = len(parts(64, 106)), len(parts(64, 106, 378))
assert N == 11, N  # the runs below are written for three windows: 4, 4, 3
LIST, INSTALL, UPLOAD = app_cmd(0), app_cmd(1, f_bytes(2, f_bytes(1, PKG) + f_varint(2, 3) + f_varint(3, SIZE))), request(64).hex()
REMOVE, OPEN = app_cmd(3, f_bytes(5, ref(b"com.example.dice", b"\xaa\xbb"))), app_cmd(4, f_bytes(6, f_bytes(1, ref(b"com.example.dice", b"\xaa\xbb")) + f_bytes(2, b"com.example.dice")))
OPEN_BUILTIN = app_cmd(4, f_bytes(6, f_bytes(1, ref(b"com.example.builtin", b"\xcc")) + f_bytes(2, b"com.example.builtin")))
ALL, BOTH = "com.example.dice com.example.builtin", [LIST, INSTALL, UPLOAD]
ASKED = BOTH + ["-"]
SENT = ASKED + [f"parts {N}"]
def run(steps, at, end): return steps + [at, end]
def zipped(manifest): return len(stored_zip([(b'manifest.json', manifest)]))
OTHER_MANIFESTS = [
    ('a.b-c_d/x/1', b'{"package":"a.b-c_d","name":" x "}'),
    ('a/n/0', b'\xef\xbb\xbf{"package":"a","name":"n","versionCode":0}'),
    ('a.b/n/4294967295', b'{"package":"a.b","name":"n","versionCode":4294967295}'),
]
want.update({
    "rpk_read": [f"com.example.timer/Tea timer/3/{SIZE}", f"com.example.packed/Packed/7/{PACKED_SIZE}"]
        + [f"{shown}/{zipped(manifest)}" for shown, manifest in OTHER_MANIFESTS],
    "rpk_refused": ["notAZip", "notAZip", "noManifest", "noManifest"] + ["badManifest"] * 14 + ["damaged", "damaged", "tooBig"],
    "app_list_cmd": "08141000",
    "app_install_cmd": INSTALL,
    "app_remove_cmd": app_cmd(3, f_bytes(5, ref(b"com.example.dice", b"\x01"))),
    "app_open_cmd": app_cmd(4, f_bytes(6, f_bytes(1, ref(b"com.example.dice", b"\x01")) + f_bytes(2, b"com.example.dice"))),
    "app_list_parsed": "com.example.dice/Dice/1/true/aabb;com.example.builtin/Calculator/1/false/cc;x//0/true/",
    "app_list_empty": ["", ""],
    "app_list_bad": ["nil"] * 5,
    "app_summary": ["2 app(s)", '  com.example.dice "Dice" version 1, fingerprint 2 bytes, removable 1',
                    '  com.example.builtin "Calculator" version 1, fingerprint 1 bytes, removable 0'],
    "app_summary_other": True,
    "upload_request": [UPLOAD, request(16).hex()],
    "upload_start": [ready(106), ready(206), ready(2048), ready(4096), ready(506), ready(32), ready(64512), "badSlice", "badSlice",
                     "refused(3)", "unreadable", "unreadable", "wrongFile", "wrongFile", "partlyThere"],
    "upload_parts": parts(64, 106) + ["windows 4 4 3", "percent 100"],
    "upload_parts_face": parts(16, 4096) + ["windows 1", "percent 100"],
    "upload_window": ["part"] * 4 + ["full", "255 0 1", "", "true 3", "false 3", "1", "1", "1", "gave up"],
    # 378 = four parts of 100 bytes less the 22 in front of the file, as the band counts
    "upload_resume": [resumed(378), resumed(1), resumed(SIZE - 1)],
    "upload_resume_start": [ready(106), ready(106, 378), "partlyThere", "partlyThere", "wrongFile"],

    "app_run_read": [LIST, "finish", "keep", "waits -", ALL + ": done"],
    "app_run_silent": [LIST, "finish", "drop", "waits -", "nil: failed, silent"],
    "app_run_remove": [LIST, REMOVE, LIST, "finish", "keep", "waits - 3 -", "com.example.builtin: done"],
    "app_run_remove_answered": [LIST, REMOVE, "pause 1", LIST, "finish", "keep", "waits - 3 -", "com.example.builtin: done"],
    "app_run_remove_kept": [LIST, REMOVE, LIST, "finish", "keep", "waits - 3 -", ALL + ": still there, silent"],
    "app_run_remove_refused": [LIST, REMOVE, "pause 1", LIST, "finish", "keep", "waits - 3 -", ALL + ": still there, refused 2"],
    "app_run_remove_builtin": [LIST, "finish", "keep", "waits -", ALL + ": not sent, notRemovable"],
    "app_run_remove_gone": [LIST, "finish", "keep", "waits -", ALL + ": not sent, gone"],
    "app_run_remove_lost": [LIST, REMOVE, "drop", "waits - 3", "nil: unknown"],
    "app_run_remove_unread": [LIST, REMOVE, LIST, "finish", "drop", "waits - 3 -", "nil: unknown"],
    "app_run_open": [LIST, OPEN, "-", "pause 1", LIST, "finish", "keep", "waits - 3 -", ALL + ": opened"],
    "app_run_open_silent": [LIST, OPEN, LIST, "finish", "keep", "waits - 3 -", ALL + ": asked"],
    "app_run_open_refused": [LIST, OPEN, "pause 1", LIST, "finish", "keep", "waits - 3 -", ALL + ": open refused"],
    "app_run_open_builtin": [LIST, OPEN_BUILTIN, LIST, "finish", "keep", "waits - 3 -", ALL + ": asked"],

    "install_ok": run(SENT + [LIST, "-"], "over 10", "3: installed")
        + ["listing 0", "preparing 0", "negotiating 0", "uploading 0", f"uploading {400 // N}", f"uploading {800 // N}", "confirming 100",
           "listingAgain 100", "over 100"],
    "install_item_verdict": run(SENT + [LIST, "-"], "over 10", "3: installed"),
    "install_no_hint": run(BOTH + ["-", "parts 1", LIST, "-"], "over 10", "3: installed"),
    "install_hint_only": run(SENT + [LIST, "-"], "over 10", "3: installed"),
    "install_missing": run(SENT + [LIST, "-"], "over 10", "2: reported, missing"),
    "install_unread": run(SENT + [LIST, "-"], "over 10", "nil: reported, unread"),
    "install_unread_refused": run(SENT + [LIST, "-"], "over 10", "nil: reported, unread"),
    "install_strays": run(SENT + ["-", "-", "-", LIST, "-", "-"], "over 10", "2: failed 1"),
    "install_early_success": run(ASKED + ["sent 4", "-", f"parts {N - 4}", LIST, "-"], "over 10", "3: installed"),
    "install_early_failure": run(ASKED + ["sent 4", LIST, "-"], "over 10", "2: failed 2"),
    "install_verdict_before_last_ack": run(ASKED + ["sent 4", "confirmed 4", "sent 4", "confirmed 8", "sent 3", LIST, "-"], "over 10", "3: installed"),
    "install_failed": run(SENT + [LIST, "-"], "over 10", "3: failed 2"),
    "install_quiet_new": run(SENT + [LIST, "-"], "over 10", "3: installed"),
    "install_quiet_newer": run(SENT + [LIST, "-"], "over 10", "3: installed"),
    "install_quiet_same": run(SENT + [LIST, "-"], "over 10", "3: unknown"),
    "install_quiet_absent": run(SENT + [LIST, "-"], "over 10", "2: unknown"),
    "install_quiet_unread": run(SENT + [LIST, "-"], "over 10", "nil: unknown"),
    "install_declined": [f"2: stopped, declined {n}" for n in (1, 2, 3, 4, 5, 6, 7, 255)],
    "install_declined_run": run([LIST, INSTALL, "-"], "over 10", "2: stopped, declined 3"),
    "install_declined_upload": run(BOTH + ["-"], "over 10", "2: stopped, declined 4"),
    "install_refused_prepare": run([LIST, INSTALL, "-"], "over 10", "2: stopped, refused preparing 5"),
    "install_refused_upload": run(BOTH + ["-", "-"], "over 10", "2: stopped, refused negotiating 5"),
    "install_unreadable_prepare": run([LIST, INSTALL, "-"], "over 10", "2: stopped, unreadable preparing"),
    "install_unreadable_list": run([LIST, "-"], "over 10", "nil: stopped, not wanted"),
    "install_no_list": run([LIST, "-"], "over 10", "nil: stopped, silent listing"),
    "install_no_prepare": run([LIST, INSTALL, "-"], "over 10", "2: stopped, silent preparing"),
    "install_no_upload_answer": run(BOTH + ["-"], "over 10", "2: stopped, silent negotiating"),
    "install_wrong_file": run(BOTH + ["-"], "over 10", "2: stopped, wrong file"),
    "install_partly_there": run(BOTH + ["-"], "over 10", "2: stopped, partly there"),
    "install_resumed": run(ASKED + [f"parts {R}", LIST, "-"], "over 10", "3: installed")
        + ["listing 0", "preparing 0", "negotiating 0", f"uploading {share(378, 0, R)}"]
        + [f"uploading {share(378, n, R)}" for n in range(4, R, 4)] + ["confirming 100", "listingAgain 100", "over 100"],
    "install_bad_slice": run(BOTH + ["-"], "over 10", "2: stopped, bad slice"),
    "install_cancelled": run(ASKED + ["sent 4", "-"], "over 10", "2: stopped, cancelled 2"),
    "install_cancelled_late": run(SENT + ["-"], "over 10", "nil: stopped, cancelled 3"),
    "install_cancel_other": run(ASKED + ["-", f"parts {N}", LIST, "-"], "over 10", "3: installed"),
    "install_stalled": run(ASKED + ["sent 4", "again 4", "again 2", "again 0", "again 4", "again 0"], "over 10", "2: stopped, stalled"),
    "install_recovered": run(ASKED + ["sent 4", "again 4", "again 4", "again 4", "confirmed 4", "again 0", f"parts {N - 4}", LIST, "-"],
                             "over 10", "3: installed"),
    # a session that ends: what the phone was waiting for, and what may be on the band
    "install_lost_listing": run([LIST], "listing 10", "nil: stopped, interrupted listing"),
    "install_lost_preparing": run([LIST, INSTALL], "preparing 30", "2: stopped, interrupted preparing"),
    "install_lost_uploading": run(ASKED + ["sent 4", "confirmed 4"], "uploading 6", "2: stopped, interrupted uploading"),
    "install_lost_all_sent": run(ASKED + ["sent 4", "confirmed 4", "sent 4", "confirmed 8", "sent 3"], "uploading 6", "nil: unknown"),
    "install_lost_confirming": run(SENT, "confirming 120", "nil: unknown"),
    "install_lost_listing_again": run(SENT + [LIST], "listingAgain 10", "nil: reported, unread"),
    "install_after_end": run([LIST, INSTALL, "-", "-", "-"], "over 10", "2: stopped, declined 3"),
})

# Installing a watch face (docs/WATCH-FACES.md section 7): the file built here from the header in the
# notes, the command 4/4 with field 6.6, the upload as type 16.
FACE_ID = b"987654321"
def face_bin(ident=FACE_ID, preview=(134, 342), version=0x00020001):
    head = bytearray(0x100)
    head[0:4] = bytes.fromhex("5aa53412")
    head[4:8] = struct.pack("<I", version)
    head[0x28:0x28 + len(ident)] = ident
    head[0x68:0x68 + 12] = b"Made-up face"
    body = b""
    if preview:
        head[0x20:0x24] = struct.pack("<I", 0x100)
        body = bytes(4) + struct.pack("<HHI", preview[0], preview[1], 900)
    return bytes(head) + body + bytes(i % 251 for i in range(900))
FACE = face_bin()
assert len(FACE) == 0x100 + 12 + 900
FMD5, FSIZE = hashlib.md5(FACE).digest(), len(FACE)
def face_envelope():
    body = bytes([0, 16]) + FMD5 + struct.pack("<I", FSIZE) + FACE
    return body + struct.pack("<I", zlib.crc32(body))
FN = -(-len(face_envelope()) // 100)
assert FN == 12, FN  # three windows of 4
FLIST = "08041000"
FMAY = (f_varint(1, 4) + f_varint(2, 4) + f_bytes(6, f_bytes(6, f_bytes(1, FACE_ID) + f_varint(2, FSIZE) + f_varint(3, 0x00020001)))).hex()
FUP = (f_varint(1, 22) + f_varint(2, 0) + f_bytes(24, f_bytes(1, f_varint(1, 16) + f_bytes(2, FMD5) + f_varint(3, FSIZE)))).hex()
FBOTH = [FLIST, FMAY, FUP]
FSENT = FBOTH + ["-", f"parts {FN}"]
OLD_FACES, NEW_FACES = "123456789 345678901", "123456789 345678901 987654321"
def fdone(end): return run(FSENT + [FLIST, "-"], "over 10", end)
def ok(name="Made-up face", version=131073, preview="134x342", size=len(FACE)): return f"987654321/{name}/{version}/{preview}/{size}"
want.update({
    "face_file": [ok(), ok(preview="none", size=len(face_bin(preview=None))), ok(preview="192x490"), ok(name="", version=0, preview="122x310"),
                  ok(name="ab"), ok(preview="none"), ok(preview="none")],
    "face_file_refused": ["notAFace"] * 5 + ["unsupportedFormat", "noID", "noID", "noID", "otherScreen(width: 336, height: 480, screenWidth: 192, screenHeight: 490)", "tooBig"],
    "face_file_largest": True,
    # 2 % around 192:490, and never larger than the screen
    "face_shapes": ["taken" if w <= 192 and h <= 490 and abs((w / h) / (192 / 490) - 1) <= 0.02 else "refused"
                    for w, h in [(192, 490), (96, 245), (122, 310), (192, 481), (192, 480), (192, 491), (193, 490), (212, 520), (106, 260),
                                 (172, 320), (230, 328), (336, 480), (490, 192)]],
    # docs/WATCH-FACES.md 7.3
    "face_screens": ["336x480"] * 3 + ["172x320"] * 2 + ["212x520", "192x490", "192x490", "320x385", "466x466", "466x466", "unknown"],
    "face_shapes_band10": ["taken", "taken", "refused", "refused"],
    "face_shapes_band10pro": ["taken", "taken", "refused", "refused"],
    "face_shapes_unknown": ["taken"] * 3,
    # the made-up file grows by the table: mask, a length per name, the names
    "face_names": [ok(name=n, size=len(FACE) + 8 + 4 * len(t) + len("".join(t).encode())) for n, t in
                   [("Halkalar", ["Rings", "Halkalar", "Ringe"]), ("Rings", ["Rings", "Halkalar"]), ("Anneaux", ["Ringe", "Anneaux"]), ("", [])]],
    "face_package": [ok(), ok(), ok(), "severalInPackage", "severalInPackage", "noFaceInPackage", "notAFace",
                     "otherScreen(width: 336, height: 480, screenWidth: 192, screenHeight: 490)", "damaged", "damaged", "tooBig"],
    "face_package_data": True,
    "face_install_cmd": FMAY,
    "face_may": ["0/106", "0/0", "2/0", "0/0", "3/0", "nil", "nil", "nil", "nil"],
    "face_verdicts": ["failed(0)", "failed(1)", "installed", "installed", "failed(4)", "nil", "nil", "nil"],

    "face_install_ok": fdone(f"{NEW_FACES}: installed"),
    "face_install_in_use": fdone(f"{NEW_FACES}: installed"),
    "face_install_bare": fdone(f"{NEW_FACES}: installed"),
    "face_install_verify_failed": fdone(f"{OLD_FACES}: failed 0"),
    "face_install_failed": fdone(f"{OLD_FACES}: failed 1"),
    "face_install_strays": run(FSENT + ["-", "-", FLIST, "-"], "over 10", f"{NEW_FACES}: installed"),
    "face_install_missing": fdone(f"{OLD_FACES}: reported, missing"),
    "face_install_unread": fdone("nil: reported, unread"),
    "face_install_quiet_absent": fdone(f"{OLD_FACES}: unknown"),
    "face_install_quiet_there_before": fdone(f"{NEW_FACES}: unknown"),
    "face_install_declined": [f"{OLD_FACES}: stopped, declined {n}" for n in (1, 2, 3, 4, 5, 6, 7, 255)],
    "face_install_declined_bare": run([FLIST, FMAY, "-"], "over 10", f"{OLD_FACES}: stopped, declined 2"),
    "face_install_refused": run([FLIST, FMAY, "-"], "over 10", f"{OLD_FACES}: stopped, refused preparing 7"),
    "face_install_other_face": run([FLIST, FMAY, "-"], "over 10", f"{OLD_FACES}: stopped, unreadable preparing"),
    "face_install_no_list": run([FLIST, "-"], "over 10", "nil: stopped, not wanted"),
    "face_install_lost_uploading": run(FBOTH + ["-", "sent 4", "confirmed 4"], "uploading 6", f"{OLD_FACES}: stopped, interrupted uploading"),
    "face_install_lost_confirming": run(FSENT, "confirming 120", "nil: unknown"),
})

bad = [k for k in want if got.get(k) != want[k]]
for k in want:
    print(("OK  " if k not in bad else "FAIL"), k)
sys.exit(1 if bad else 0)
