import Foundation

/// A GitHub identity: a gist's owner, and the GitHub side of your account.
public struct GitHubUser: Codable, Equatable, Sendable {
    public let id: Int64
    public let login: String
    public let avatarURL: URL?

    public init(id: Int64, login: String, avatarURL: URL? = nil) {
        self.id = id
        self.login = login
        self.avatarURL = avatarURL
    }

    enum CodingKeys: String, CodingKey {
        case id, login
        case avatarURL = "avatar_url"
    }
}

public struct Gist: Codable, Equatable, Identifiable, Sendable {
    public internal(set) var id: String
    public internal(set) var description: String?
    public internal(set) var files: [String: File]
    public internal(set) var updatedAt: Date
    public internal(set) var isPublic: Bool
    public internal(set) var owner: GitHubUser?
    public internal(set) var truncated: Bool?
    var history: [Revision]?
    public internal(set) var commentCount: Int?

    struct Revision: Codable, Equatable, Sendable {
        let version: String
    }

    enum CodingKeys: String, CodingKey {
        case id, description, files, owner, truncated, history
        case updatedAt = "updated_at"
        case isPublic = "public"
        case commentCount = "comments"
    }

    public var isDailyNote: Bool { description == DailyNote.gistDescription }
    public var isArchived: Bool { description?.contains(/\s*\[Archived\]$/) ?? false }
    var displayDescription: String { description?.replacing(/\s*\[Archived\]$/, with: "") ?? "" }
    public var markdownFilenames: [String] { files.keys.filter { $0.hasSuffix(".md") }.sorted() }
    /// The files GistPad opens: Markdown, and the HTML pages agents write.
    public var documentFilenames: [String] {
        files.keys.filter(Gist.File.isDocument).sorted()
    }
    /// The file the web opens: the Markdown default, else `index.html` or `index.htm`, else any page.
    public var defaultFilename: String? {
        defaultMarkdownFilename
            ?? documentFilenames.first { $0.wholeMatch(of: /index\.html?/.ignoresCase()) != nil }
            ?? documentFilenames.first
    }
    public var defaultMarkdownFilename: String? {
        let named = markdownFilenames.filter { $0.lowercased() != "readme.md" }
        for format in FilenameDateFormat.allCases {
            let dated = named.compactMap { name in
                format.date(filename: name).map { (filename: name, date: $0) }
            }
            if !dated.isEmpty, dated.count == named.count {
                return dated.max { $0.date < $1.date }?.filename
            }
        }
        return files["README.md"] != nil ? "README.md" : markdownFilenames.first
    }
    public var displayName: String {
        let name = displayDescription.isEmpty
            ? (files.keys.sorted().first.map(Gist.File.displayName) ?? "Empty")
            : displayDescription
        return name == "README" ? "Untitled" : name
    }
    public var revision: String? { history?.first?.version }

    /// The gistpad.dev link that shares `filename`, or nil when the gist doesn't have that file.
    public func shareURL(filename: String) -> URL? {
        guard files[filename] != nil,
              let path = filename.addingPercentEncoding(withAllowedCharacters: Self.unreserved) else { return nil }
        return URL(string: "https://gistpad.dev/#/share/\(id)/\(path)")
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// The web's list keeps a gist of notes, pages and what they embed, judged by filename alone.
    func matchesWebDocumentFilter(allowImages: Bool) -> Bool {
        files.keys.allSatisfy {
            Gist.File.isDocument($0) || $0.hasSuffix(".tldraw") || (allowImages && $0.hasSuffix(".png"))
        }
    }
}

extension Gist {
    /// GitHub's data for one file in a gist. It never holds your edits.
    public struct File: Codable, Equatable, Sendable {
        public internal(set) var filename: String
        public internal(set) var content: String?
        public internal(set) var truncated: Bool?
        public internal(set) var rawURL: URL?
        public internal(set) var size: Int?

        enum CodingKeys: String, CodingKey {
            case filename, content, truncated, size
            case rawURL = "raw_url"
        }
    }
}

enum FilenameDateFormat: CaseIterable {
    case isoDay, monthFirstDay, month, year

    /// The date `filename` names in this format, matched like the web's `date-filenames.ts`, whose
    /// `\d` is ASCII only.
    func date(filename: String, timeZone: TimeZone = .gmt) -> Date? {
        let name = filename.dropLast(3)
        let components: DateComponents? = switch self {
        case .isoDay:
            name.wholeMatch(of: /(?<year>[0-9]{4})-(?<month>[0-9]{2})-(?<day>[0-9]{2})/)
                .map { DateComponents(year: Int($0.year), month: Int($0.month), day: Int($0.day)) }
        case .monthFirstDay:
            name.wholeMatch(of: /(?<month>[0-9]{2})-(?<day>[0-9]{2})-(?<year>[0-9]{4})/)
                .map { DateComponents(year: Int($0.year), month: Int($0.month), day: Int($0.day)) }
        case .month:
            name.wholeMatch(of: /(?<year>[0-9]{4})-(?<month>[0-9]{2})/)
                .map { DateComponents(year: Int($0.year), month: Int($0.month), day: 1) }
        case .year:
            name.wholeMatch(of: /(?<year>[0-9]{4})/).map { DateComponents(year: Int($0.year), month: 1, day: 1) }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let components, components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }
}

extension Gist.File {
    /// What GitHub stores for an empty file, since a gist can't hold one. The web saves an invisible
    /// plus, and only GitHub's boundary sees it: files and raw text decode it, and sent text encodes it.
    static let emptyContent = "\u{2064}"

    static func decodeContent(_ content: String) -> String {
        content == emptyContent ? "" : content
    }

    static func encodeContent(_ content: String) -> String {
        content.isEmpty ? emptyContent : content
    }

    public init(from decoder: any Decoder) throws {
        let file = try decoder.container(keyedBy: CodingKeys.self)
        filename = try file.decode(String.self, forKey: .filename)
        content = try file.decodeIfPresent(String.self, forKey: .content).map(Self.decodeContent)
        truncated = try file.decodeIfPresent(Bool.self, forKey: .truncated)
        rawURL = try file.decodeIfPresent(URL.self, forKey: .rawURL)
        size = try file.decodeIfPresent(Int.self, forKey: .size)
    }

    /// Whether GitHub's size for this file is the size of `text`, which is cheaper than reading it.
    public func hasSize(of text: String) -> Bool {
        size == Self.encodeContent(text).utf8.count
    }

    public static func displayName(_ filename: String) -> String {
        filename.replacing(/\.(?:md|html?)$/.ignoresCase(), with: "")
    }

    /// Whether GistPad opens `filename`: a Markdown note or an HTML page.
    public static func isDocument(_ filename: String) -> Bool {
        filename.hasSuffix(".md") || isHTML(filename)
    }

    /// Whether `filename` is an HTML page, which the web knows by its name alone.
    public static func isHTML(_ filename: String) -> Bool {
        filename.contains(/\.html?$/.ignoresCase())
    }
}
