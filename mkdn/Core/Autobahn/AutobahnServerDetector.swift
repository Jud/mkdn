import Foundation

/// Probes an already-running Autobahn server. It never starts or manages a process.
public enum AutobahnServerDetector {
    public static func isRunning(
        configuration: AutobahnConfiguration,
        backlogURL: URL
    ) async -> Bool {
        guard configuration.matchesBacklogFile(backlogURL),
              let url = URL(string: "http://127.0.0.1:\(configuration.port)/api/board")
        else {
            return false
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 0.7
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled,
                  let response = response as? HTTPURLResponse,
                  response.statusCode == 200,
                  let board = try? JSONDecoder().decode(BoardResponse.self, from: data),
                  matches(board: board, configuration: configuration, backlogURL: backlogURL)
            else {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    private static func matches(
        board: BoardResponse,
        configuration: AutobahnConfiguration,
        backlogURL: URL
    ) -> Bool {
        let servedBacklog = URL(fileURLWithPath: board.backlog).lastPathComponent
        let expectedBacklog = URL(fileURLWithPath: configuration.backlog).lastPathComponent
        guard servedBacklog.caseInsensitiveCompare(expectedBacklog) == .orderedSame,
              servedBacklog.caseInsensitiveCompare(backlogURL.lastPathComponent) == .orderedSame
        else {
            return false
        }

        let expectedRoot = backlogURL.deletingLastPathComponent().standardizedFileURL
        let servedRoot = URL(fileURLWithPath: board.root).standardizedFileURL
        if servedRoot.path == expectedRoot.path { return true }
        return board.root.caseInsensitiveCompare(expectedRoot.lastPathComponent) == .orderedSame
    }

    private struct BoardResponse: Decodable {
        let backlog: String
        let root: String
    }
}
