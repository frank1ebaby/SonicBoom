// Release notes (0.8.0): the latest GitHub Releases' notes, shown in Settings ▸ Updates. Each
// release's notes are its CHANGELOG.md section (scripts/package.sh writes them). Fetched only when
// the tab is opened or Refresh is clicked: one GET, nothing sent but the app's version.

import Foundation

enum ReleaseNotes {
    static let releasesPage = "https://github.com/frank1ebaby/SonicBoom/releases"
    static let count = 3
    /// Bigger answers or notes are refused or cut: the notes are short, and this is shown as-is.
    static let maxResponseBytes = 1_000_000
    static let maxNoteCharacters = 20_000

    struct Release: Equatable, Sendable, Identifiable {
        let version: String
        let date: Date?
        let notes: String
        var id: String { version }
    }

    static func url(environment env: [String: String]) -> URL {
        if Updates.isTesting(env), let custom = env["SONIC_BOOM_NOTES_URL"], let url = URL(string: custom) { return url }
        return URL(string: "https://api.github.com/repos/frank1ebaby/SonicBoom/releases?per_page=10")!
    }

    /// Published releases with a plain version tag, newest first, at most `count`.
    static func parse(_ data: Data) -> [Release]? {
        guard data.count <= maxResponseBytes,
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        let dates = ISO8601DateFormatter()
        var releases: [Release] = []
        for item in list {
            guard item["draft"] as? Bool != true, item["prerelease"] as? Bool != true,
                  let tag = item["tag_name"] as? String, let version = Updates.Version(tag) else { continue }
            let body = (item["body"] as? String ?? "").replacingOccurrences(of: "\r\n", with: "\n")
            releases.append(Release(version: version.description,
                                    date: (item["published_at"] as? String).flatMap(dates.date(from:)),
                                    notes: String(body.prefix(maxNoteCharacters))))
        }
        releases.sort { Updates.Version($0.version)! > Updates.Version($1.version)! }
        return Array(releases.prefix(count))
    }

    enum FetchError: Error, Equatable { case http(Int), unreadable, network }

    static func fetch(environment env: [String: String], currentVersion: String) async -> Result<[Release], FetchError> {
        var request = URLRequest(url: url(environment: env), timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("SonicBoom/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { return .failure(.http(status)) }
            guard let releases = parse(data) else { return .failure(.unreadable) }
            return .success(releases)
        } catch {
            return .failure(.network)
        }
    }

    // MARK: Showing them

    /// The small piece of Markdown release notes use: headings, bullets (an "[x]" checkbox is
    /// dropped), and paragraphs. Inline bold, code and links are left for the view.
    enum Block: Equatable {
        case heading(String)
        case bullet(String)
        case paragraph(String)
    }

    static func blocks(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        var current: Block?
        func flush() { if let c = current { blocks.append(c) }; current = nil }
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                flush()
                let title = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { blocks.append(.heading(title)) }
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flush()
                var item = String(line.dropFirst(2))
                for box in ["[x] ", "[X] ", "[ ] "] where item.hasPrefix(box) { item.removeFirst(box.count) }
                current = .bullet(item)
            } else {
                switch current {   // a wrapped line continues what came before
                case .bullet(let t): current = .bullet(t + " " + line)
                case .paragraph(let t): current = .paragraph(t + " " + line)
                default: current = .paragraph(line)
                }
            }
        }
        flush()
        return blocks
    }

    /// Inline Markdown as styled text. Links stay only if they go to github.com over https; any
    /// other link keeps its words and loses the link.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var styled = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in styled.runs {
            guard let link = run.link else { continue }
            if !(link.scheme == "https" && link.host == "github.com") { styled[run.range].link = nil }
        }
        return styled
    }
}
