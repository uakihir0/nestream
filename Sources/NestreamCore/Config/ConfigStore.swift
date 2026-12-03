import Foundation

public enum ConfigStore {
    /// Loads `config.json`, or returns defaults if it does not exist yet.
    public static func load(paths: AppPaths = .standard) throws -> NestreamConfig {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: paths.configFile.path) {
            let data = try Data(contentsOf: paths.configFile)
            return try JSONDecoder().decode(NestreamConfig.self, from: data)
        }
        return NestreamConfig()
    }

    public static func save(_ config: NestreamConfig, paths: AppPaths = .standard) throws {
        try paths.createDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.writePrivateFile(try encoder.encode(config), to: paths.configFile)
    }
}
