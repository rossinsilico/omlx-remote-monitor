import Foundation

public struct LastRun: Codable, Sendable, Equatable {
    public let model: String?
    public let prefillTPS: Double?
    public let generationTPS: Double?
    public let isEstimated: Bool

    public var summary: String {
        var parts = ["Last run"]
        if let prefillTPS { parts.append(String(format: "PP %.1f tok/s", prefillTPS)) }
        if let generationTPS {
            let value = String(format: "%.1f tok/s", generationTPS)
            parts.append("TG avg \(isEstimated ? "≈" : "")\(value)")
        }
        return parts.joined(separator: " · ")
    }

    public init(model: String?, prefillTPS: Double?, generationTPS: Double?, isEstimated: Bool = true) {
        let name = model?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        self.model = name.flatMap {
            $0 != "." && $0 != ".." && $0.utf8.count <= 512 &&
                !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) ? $0 : nil
        }
        self.prefillTPS = Self.rate(prefillTPS)
        self.generationTPS = Self.rate(generationTPS)
        self.isEstimated = isEstimated
    }

    private static func rate(_ value: Double?) -> Double? {
        guard let value, value > 0, value <= 1e12 else { return nil }
        return value
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(model: try values.decodeIfPresent(String.self, forKey: .model),
                  prefillTPS: try values.decodeIfPresent(Double.self, forKey: .prefillTPS),
                  generationTPS: try values.decodeIfPresent(Double.self, forKey: .generationTPS),
                  isEstimated: try values.decodeIfPresent(Bool.self, forKey: .isEstimated) ?? true)
    }
}
