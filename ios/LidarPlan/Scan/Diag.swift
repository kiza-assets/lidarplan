import Foundation
import os

/// Journal de diagnostic : Documents/diagnostic.txt (visible dans Fichiers › Sur mon iPhone › LidarPlan)
/// et journal système (console Xcode, sous-système com.aracgroupe.lidarplan).
/// Sert à comprendre un scan qui ne démarre pas sans avoir besoin du débogueur.
final class Diag: @unchecked Sendable {
    static let shared = Diag()

    private let queue = DispatchQueue(label: "lidarplan.diag", qos: .utility)
    private let logger = Logger(subsystem: "com.aracgroupe.lidarplan", category: "scan")
    private let url: URL
    private let formatter: DateFormatter

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        url = docs.appendingPathComponent("diagnostic.txt")
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        // On garde les derniers essais seulement.
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 300_000 {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func log(_ message: String) {
        let now = Date()
        logger.notice("\(message, privacy: .public)")
        queue.async { [url, formatter] in
            let line = Data("\(formatter.string(from: now)) \(message)\n".utf8)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(line)
                try? h.close()
            } else {
                try? line.write(to: url)
            }
        }
    }
}
