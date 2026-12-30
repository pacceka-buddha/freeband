import Foundation

/// A quick app's package as picked from Files: a zip with a manifest.json
/// (docs/BAND-APPS.md section 4). Only what the install needs is read.
struct RpkFile: Equatable {
    enum Problem: Error, Equatable {
        case tooBig
        case notAZip
        case noManifest
        /// The manifest has no usable package, name or version code.
        case badManifest
        /// The zip can't be read.
        case damaged
    }

    /// Freeband's own limits: the page is for small apps.
    static let sizeLimit = 8 << 20
    static let manifestLimit = 256 << 10

    let package: String
    let name: String
    let versionCode: UInt32
    /// The whole file, as it goes to the band.
    let data: Data

    init(_ data: Data) throws {
        guard data.count <= Self.sizeLimit else { throw Problem.tooBig }
        guard ZipArchive.looksLikeZip(data) else { throw Problem.notAZip }
        var manifest = Data()
        do {
            let zip = try ZipArchive(data)
            guard let entry = zip.entries.first(where: { $0.name == "manifest.json" }) else { throw Problem.noManifest }
            guard entry.size <= Self.manifestLimit, !entry.isEncrypted else { throw Problem.badManifest }
            try zip.read(entry, password: nil) { manifest.append(contentsOf: $0) }
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem.damaged
        }
        // A byte order mark is not part of JSON, and some tools write one.
        if manifest.starts(with: [0xEF, 0xBB, 0xBF]) { manifest = Data(manifest.dropFirst(3)) }
        guard let object = try? JSONSerialization.jsonObject(with: manifest),
              let fields = object as? [String: Any],
              let package = fields["package"] as? String, Self.isPackage(package),
              let name = (fields["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
        else { throw Problem.badManifest }
        var versionCode: UInt32 = 1
        if let value = fields["versionCode"] {
            // true and false come out of JSONSerialization as numbers too.
            guard let number = value as? NSNumber, number !== kCFBooleanTrue, number !== kCFBooleanFalse,
                  let code = UInt32(exactly: number.doubleValue) else { throw Problem.badManifest }
            versionCode = code
        }
        self.package = package
        self.name = name
        self.versionCode = versionCode
        self.data = data
    }

    private static func isPackage(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 128 && text.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0))
        }
    }
}
