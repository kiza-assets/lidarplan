import Foundation
import SwiftUI

/// Les enregistrements sur l'iPhone : Documents/Scans/<id>/…
/// Le dossier Documents est visible dans l'app Fichiers (Sur mon iPhone › LidarPlan).
@MainActor
final class ScanStore: ObservableObject {
    @Published private(set) var scans: [ScanMeta] = []
    @Published var lastError: String?

    nonisolated static var root: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Scans", isDirectory: true)
    }

    init() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.root, withIntermediateDirectories: true)
        // Restes d'un enregistrement interrompu (app tuée pendant l'écriture) : jamais affichés, supprimés ici.
        for name in (try? fm.contentsOfDirectory(atPath: Self.root.path)) ?? []
        where name.hasPrefix(ScanExporter.partialPrefix) {
            try? fm.removeItem(at: Self.root.appendingPathComponent(name))
        }
        reload()
    }

    nonisolated func folder(for id: UUID) -> URL {
        Self.root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    nonisolated static func defaultName(for date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "'Scan du' d MMM 'à' HH'h'mm"
        return f.string(from: date)
    }

    func reload() {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dirs = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil,
                                                options: [.skipsHiddenFiles])) ?? []
        var found: [ScanMeta] = []
        for dir in dirs {
            let metaURL = dir.appendingPathComponent("meta.json")
            if let data = try? Data(contentsOf: metaURL), let meta = try? decoder.decode(ScanMeta.self, from: data) {
                found.append(meta)
            }
        }
        scans = found.sorted { $0.createdAt > $1.createdAt }
    }

    func delete(_ meta: ScanMeta) {
        do {
            try FileManager.default.removeItem(at: folder(for: meta.id))
        } catch {
            lastError = "Suppression impossible : \(error.localizedDescription)"
        }
        reload()
    }

    func rename(_ meta: ScanMeta, to newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var m = meta
        m.name = name
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(m)
            try data.write(to: folder(for: meta.id).appendingPathComponent("meta.json"), options: .atomic)
            // scan.json garde le nom d'origine dans son en-tête : la visionneuse lit meta.json en priorité.
        } catch {
            lastError = "Renommage impossible : \(error.localizedDescription)"
        }
        reload()
    }

    func previewImage(for meta: ScanMeta) -> UIImage? {
        UIImage(contentsOfFile: folder(for: meta.id).appendingPathComponent("preview.png").path)
    }

    func files(for meta: ScanMeta) -> [(name: String, size: Int64)] {
        let dir = folder(for: meta.id)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.sorted().map { n in
            let attrs = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(n).path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return (n, size)
        }
    }

    /// Fabrique un .zip du dossier de l'enregistrement (pour AirDrop, Mail, Fichiers…).
    nonisolated func makeZip(for meta: ScanMeta) throws -> URL {
        let src = folder(for: meta.id)
        let safe = meta.name
            .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
            .replacingOccurrences(of: "[^A-Za-z0-9_-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let stamp: String = {
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmm"; return f.string(from: meta.createdAt)
        }()
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        // On ne garde pas les zips des exports précédents.
        for name in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? [] where name.hasPrefix("lidarplan-") {
            try? fm.removeItem(at: tmp.appendingPathComponent(name))
        }
        let base = "lidarplan-\(stamp)-\(safe.isEmpty ? "scan" : safe)"
        let dest = tmp.appendingPathComponent(base + ".zip")
        // Copie sous un nom lisible : c'est le nom du dossier à l'intérieur du zip.
        let staging = tmp.appendingPathComponent(base, isDirectory: true)
        try fm.copyItem(at: src, to: staging)
        defer { try? fm.removeItem(at: staging) }

        var coordError: NSError?
        var copyError: Error?
        // Avec .forUploading, le système fournit une copie zippée du dossier.
        NSFileCoordinator().coordinate(readingItemAt: staging, options: [.forUploading], error: &coordError) { zipURL in
            do { try fm.copyItem(at: zipURL, to: dest) } catch { copyError = error }
        }
        if let coordError { throw coordError }
        if let copyError { throw copyError }
        return dest
    }
}
