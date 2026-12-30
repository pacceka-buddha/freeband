import Foundation

/// A watch face as picked from Files: a `.bin`, or a `.mwz` zip with the `.bin` inside
/// (docs/WATCH-FACES.md section 7). Only what the install needs is read. No I/O.
struct WatchFaceFile: Equatable {
    enum Problem: Error, Equatable {
        case tooBig
        case notAFace
        /// The other face format, which names no id where Freeband looks.
        case unsupportedFormat
        case noID
        /// The preview picture doesn't have the shape of the screen.
        case otherScreen(width: Int, height: Int, screenWidth: Int, screenHeight: Int)
        /// A zip without a `.bin`, or with several.
        case noFaceInPackage, severalInPackage
        /// The zip can't be read.
        case damaged
    }

    struct Size: Equatable {
        let width: Int
        let height: Int
    }

    /// Freeband's own limit.
    static let sizeLimit = 16 << 20
    /// By the band's name, longer names first (docs/WATCH-FACES.md 7.3).
    private static let screens: [(name: String, size: Size)] = [
        ("band10pro", Size(width: 336, height: 480)),
        ("band9pro", Size(width: 336, height: 480)),
        ("band8pro", Size(width: 336, height: 480)),
        ("band9active", Size(width: 172, height: 320)),
        ("band8active", Size(width: 172, height: 320)),
        ("band10", Size(width: 212, height: 520)),
        ("band9", Size(width: 192, height: 490)),
        ("band8", Size(width: 192, height: 490)),
        ("redmiwatch5active", Size(width: 320, height: 385)),
        ("watchs1active", Size(width: 466, height: 466)),
    ]
    /// The header up to the end of the name table's place.
    static let headerLength = 0x7C

    /// Digits, as the band lists it.
    let id: String
    /// Empty when the file has none.
    let name: String
    let version: UInt32
    /// Of the preview picture, which has the shape of the screen when that is known; nil when the
    /// file has none.
    let preview: Size?
    /// What goes to the band.
    let data: Data

    /// `screen`: the band's; nil when it isn't known, and then the shape isn't checked.
    /// `language`: the phone's, as in "tr-TR", for a face with a name per language.
    init(_ data: Data, screen: Size?, language: String = "en") throws {
        guard data.count <= Self.sizeLimit else { throw Problem.tooBig }
        let face = ZipArchive.looksLikeZip(data) ? try Self.unpack(data) : Data(data)
        let bytes = [UInt8](face.prefix(Self.headerLength))
        if bytes.starts(with: [0x00, 0x00, 0x06, 0x07, 0x00, 0x02, 0x00, 0x01]) { throw Problem.unsupportedFormat }
        guard bytes.count == Self.headerLength, bytes.starts(with: [0x5A, 0xA5, 0x34, 0x12]) else { throw Problem.notAFace }

        let digits = bytes[0x28 ..< 0x68].prefix { $0 != 0 }
        guard (1 ... 24).contains(digits.count), digits.allSatisfy({ (0x30 ... 0x39).contains($0) }) else { throw Problem.noID }

        let preview = Self.preview(face)
        if let preview, let screen, !Self.fits(preview, screen) {
            throw Problem.otherScreen(width: preview.width, height: preview.height,
                                      screenWidth: screen.width, screenHeight: screen.height)
        }
        id = String(decoding: digits, as: UTF8.self)
        name = Self.name(face, language: language)
        version = UInt32(Self.number(face, at: 4, 4) ?? 0)
        self.preview = preview
        self.data = face
    }

    /// Not larger than the screen, and its width to height within 2 % of the screen's.
    static func fits(_ size: Size, _ screen: Size) -> Bool {
        guard size.width <= screen.width, size.height <= screen.height else { return false }
        let shape = Double(size.width) / Double(size.height)
        return abs(shape / (Double(screen.width) / Double(screen.height)) - 1) <= 0.02
    }

    /// The screen of a band called this, by Mi Fitness or Bluetooth; nil for one Freeband doesn't know.
    static func screen(ofBandNamed name: String) -> Size? {
        let compact = name.lowercased().filter { !$0.isWhitespace }
        return screens.first { compact.contains($0.name) }?.size
    }

    // MARK: the header

    /// A little-endian number; nil past the end.
    private static func number(_ data: Data, at offset: Int, _ length: Int) -> UInt64? {
        guard offset >= 0, offset <= data.count - length else { return nil }
        let start = data.startIndex + offset
        return data[start ..< start + length].reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func preview(_ data: Data) -> Size? {
        guard let start = number(data, at: 0x20, 4).map(Int.init), start > 0, start <= data.count - 12,
              let width = number(data, at: start + 4, 2), let height = number(data, at: start + 6, 2),
              width > 0, height > 0 else { return nil }
        return Size(width: Int(width), height: Int(height))
    }

    private static func name(_ data: Data, language: String) -> String {
        let field = data.dropFirst(0x68)
        let text: Data
        if field.starts(with: [0xFF, 0xFF, 0xFF, 0xFF]) {
            text = translated(data, language: language) ?? Data()
        } else {
            text = Data(field.prefix(256).prefix { $0 != 0 })
        }
        let scalars = String(decoding: text.prefix(256), as: UTF8.self).unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The name in the phone's language, else in English, else the first.
    private static func translated(_ data: Data, language: String) -> Data? {
        guard let start = number(data, at: 0x74, 4).map(Int.init), let size = number(data, at: 0x78, 4).map(Int.init),
              size >= 8, start <= data.count - size, let mask = number(data, at: start, 8) else { return nil }
        let languages = (0 ..< 64).filter { mask & (1 << $0) != 0 }
        var at = start + 8 + 4 * languages.count
        guard at <= start + size else { return nil }
        var names: [Int: Data] = [:]
        for (index, bit) in languages.enumerated() {
            guard let length = number(data, at: start + 8 + 4 * index, 4).map(Int.init), length <= start + size - at else { return nil }
            let from = data.startIndex + at
            names[bit] = Data(data[from ..< from + length])
            at += length
        }
        // Bit 0 is English, bit 12 Turkish.
        let wanted = language.hasPrefix("tr") ? 12 : 0
        return names[wanted] ?? names[0] ?? languages.first.flatMap { names[$0] }
    }

    // MARK: a package

    private static func unpack(_ data: Data) throws -> Data {
        var face = Data()
        do {
            let zip = try ZipArchive(data)
            let all = zip.entries.filter { $0.name.lowercased().hasSuffix(".bin") }
            let root = all.filter { !$0.name.contains("/") }
            let found = root.isEmpty ? all : root
            guard let entry = found.first else { throw Problem.noFaceInPackage }
            guard found.count == 1 else { throw Problem.severalInPackage }
            guard !entry.isEncrypted else { throw Problem.damaged }
            guard entry.size <= sizeLimit else { throw Problem.tooBig }
            try zip.read(entry, password: nil) {
                // The directory's size is not to be trusted.
                guard face.count + $0.count <= sizeLimit else { throw Problem.tooBig }
                face.append(contentsOf: $0)
            }
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem.damaged
        }
        return face
    }
}
