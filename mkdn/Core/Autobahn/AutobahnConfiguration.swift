import Foundation

/// The small subset of `autobahn.config.json` that affects mkdn's board projection.
public struct AutobahnConfiguration: Equatable, Sendable {
    public static let defaults = AutobahnConfiguration(
        backlog: "BACKLOG.md",
        lanes: ["Now", "Next", "Later"],
        prefix: "TASK",
        port: 4_780
    )

    public let backlog: String
    public let lanes: [String]
    public let prefix: String
    public let port: Int

    public init(backlog: String, lanes: [String], prefix: String, port: Int) {
        self.backlog = backlog
        self.lanes = lanes
        self.prefix = prefix
        self.port = port
    }

    /// Loads a sibling Autobahn config, falling back field-by-field to Autobahn's defaults.
    public static func load(forBacklogURL backlogURL: URL) -> AutobahnConfiguration {
        let configURL = backlogURL.deletingLastPathComponent()
            .appendingPathComponent("autobahn.config.json")
        guard let data = try? Data(contentsOf: configURL),
              let raw = try? JSONDecoder().decode(RawConfiguration.self, from: data)
        else {
            return .defaults
        }

        let backlog = raw.backlog?.nilIfEmpty ?? defaults.backlog
        let lanes = raw.lanes?.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let prefix = raw.prefix?.nilIfEmpty ?? defaults.prefix
        let port = raw.port.flatMap { (1 ... 65_535).contains($0) ? $0 : nil }
            ?? defaults.port

        return AutobahnConfiguration(
            backlog: backlog,
            lanes: lanes?.isEmpty == false ? lanes ?? defaults.lanes : defaults.lanes,
            prefix: prefix,
            port: port
        )
    }

    /// True when this file is the backlog named by the active config.
    public func matchesBacklogFile(_ url: URL) -> Bool {
        let configuredName = URL(fileURLWithPath: backlog).lastPathComponent
        return configuredName.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame
    }

    private struct RawConfiguration: Decodable {
        let backlog: String?
        let lanes: [String]?
        let prefix: String?
        let port: Int?
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
