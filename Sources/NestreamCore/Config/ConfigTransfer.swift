import Foundation

/// Reads and writes settings files for backing up or moving Nestream to another Mac.
///
/// The file holds the whole `config.json`, including the OAuth secrets and refresh
/// tokens, so it is written with `0600` permissions. The agent's runtime state
/// (`state.json`) is not included: a fresh reusable YouTube stream is created on
/// first start after importing.
public enum ConfigTransfer {
    static let format = "nestream-config"
    static let version = 1

    private struct Envelope: Codable {
        var format: String
        var version: Int
        var exportedAt: Date
        var config: NestreamConfig
    }

    public static func exportData(_ config: NestreamConfig, date: Date = Date()) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Envelope(format: format, version: version, exportedAt: date, config: config))
    }

    /// Writes an export file that only the current user can read.
    public static func export(_ config: NestreamConfig, to url: URL) throws {
        try FileManager.default.writePrivateFile(try exportData(config), to: url)
    }

    /// Accepts an export file, or a plain `config.json` copied from another Mac.
    public static func importConfig(from data: Data) throws -> NestreamConfig {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NestreamError("JSON として読み込めませんでした。Nestream から書き出したファイルを選んでください。")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let fileFormat = object["format"] as? String {
            guard fileFormat == format else {
                throw NestreamError("Nestream の設定ファイルではありません。")
            }
            guard let fileVersion = object["version"] as? Int, fileVersion <= version else {
                throw NestreamError("新しいバージョンの Nestream で書き出されたファイルです。アプリを更新してから読み込んでください。")
            }
            do {
                return try decoder.decode(Envelope.self, from: data).config
            } catch {
                throw NestreamError("設定ファイルが壊れています: \(error.localizedDescription)")
            }
        }

        // 足りない項目は既定値で補われるため、無関係な JSON で設定を消さないよう
        // config.json の項目が 1 つもなければ受け付けない。
        guard !Set(object.keys).isDisjoint(with: ["nest", "youtube", "video", "advanced"]) else {
            throw NestreamError("Nestream の設定ファイルではありません。")
        }
        do {
            return try decoder.decode(NestreamConfig.self, from: data)
        } catch {
            throw NestreamError("設定ファイルが壊れています: \(error.localizedDescription)")
        }
    }

    public static func importConfig(from url: URL) throws -> NestreamConfig {
        try importConfig(from: try Data(contentsOf: url))
    }

    /// Suggested file name, e.g. `Nestream 設定 2026-12-05.json`.
    public static func suggestedFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "Nestream 設定 \(formatter.string(from: date)).json"
    }
}
