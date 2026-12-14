import Foundation

enum ScholarlyAtom {
    static func parse(_ data: Data, provider: ScholarlyProvider, retrievedAt: Date) throws -> [ResearchSource] {
        let document = try parseXML(data, delegate: Feed())
        guard document.validFeed, provider != .jstage || document.status == "0" else {
            throw ResearchTools.Failure.invalidResponse
        }
        return document.entries.compactMap { entry in
            switch provider {
            case .arxiv: arxiv(entry, retrievedAt: retrievedAt)
            case .jstage: jstage(entry, retrievedAt: retrievedAt)
            case .openalex: nil
            }
        }
    }

    static func parseXML<Delegate: XMLParserDelegate>(_ data: Data, delegate: Delegate) throws -> Delegate {
        // Only UTF-8/XML without a DTD is accepted. Entity resolution is disabled as a second guard.
        guard data.count <= 512 * 1_024, let utf8 = String(data: data, encoding: .utf8),
              !utf8.contains("\u{0}"), !utf8.contains("<!DOCTYPE"), !utf8.contains("<!ENTITY") else {
            throw ResearchTools.Failure.invalidResponse
        }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse() else { throw ResearchTools.Failure.invalidResponse }
        return delegate
    }

    private static func arxiv(_ entry: Feed.Entry, retrievedAt: Date) -> ResearchSource? {
        let title = ResearchTools.plainText(entry.title, limit: 380)
        let abstract = ResearchTools.plainText(entry.summary, limit: 2_400)
        guard !title.isEmpty, let id = ScholarlyIdentifier.arxiv(entry.id),
              let url = URL(string: "https://arxiv.org/abs/" + id) else { return nil }
        let authors = entry.authors.map { ResearchTools.plainText($0, limit: 100) }.filter { !$0.isEmpty }
        return .init(title: title, url: url, retrievedAt: retrievedAt,
                     text: abstract.isEmpty ? "arXivの書誌情報のみ取得しました。" : abstract,
                     provider: "arXiv", authors: authors, doi: ScholarlyIdentifier.doi(entry.doi),
                     coverage: abstract.isEmpty ? "書誌情報" : "公開抄録の抜粋",
                     year: entry.published.flatMap { Int($0.prefix(4)) },
                     abstract: abstract.isEmpty ? nil : abstract, identifiers: ["arxiv": id])
    }

    private static func jstage(_ entry: Feed.Entry, retrievedAt: Date) -> ResearchSource? {
        let japanese = ResearchTools.plainText(entry.japaneseTitle, limit: 380)
        let english = ResearchTools.plainText(entry.englishTitle, limit: 380)
        let title = [japanese, english, ResearchTools.plainText(entry.title, limit: 380)].first { !$0.isEmpty }
        guard let title, let url = [entry.japaneseLink, entry.englishLink, entry.id].compactMap(jstageURL).first else { return nil }
        let authors = (entry.japaneseAuthors.isEmpty ? entry.englishAuthors : entry.japaneseAuthors)
            .map { ResearchTools.plainText($0, limit: 100) }.filter { !$0.isEmpty }
        let journal = ResearchTools.plainText(entry.journal, limit: 180)
        let joi = ResearchTools.plainText(entry.joi, limit: 150)
        return .init(title: title, url: url, retrievedAt: retrievedAt,
                     text: ([journal].filter { !$0.isEmpty } + ["表示情報提供元：科学技術振興機構（JST） J-STAGE"]).joined(separator: "\n"),
                     provider: "J-STAGE", authors: authors, doi: ScholarlyIdentifier.doi(entry.doi), coverage: "書誌情報",
                     year: entry.year.flatMap(Int.init), identifiers: joi.isEmpty ? nil : ["joi": joi])
    }

    private static func jstageURL(_ raw: String?) -> URL? {
        guard let raw, raw.utf8.count <= 1_200, var parsed = URLComponents(string: raw),
              ["http", "https"].contains(parsed.scheme ?? ""), parsed.host == "www.jstage.jst.go.jp",
              parsed.port == nil, parsed.user == nil, parsed.password == nil, parsed.fragment == nil,
              parsed.query == nil, parsed.path.hasPrefix("/article/"),
              !parsed.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        parsed.scheme = "https"
        return parsed.url
    }

    private final class Feed: NSObject, XMLParserDelegate {
        struct Entry {
            var title: String?
            var id: String?
            var summary: String?
            var published: String?
            var year: String?
            var doi: String?
            var joi: String?
            var journal: String?
            var authors: [String] = []
            var japaneseTitle: String?
            var englishTitle: String?
            var japaneseAuthors: [String] = []
            var englishAuthors: [String] = []
            var japaneseLink: String?
            var englishLink: String?
        }

        private struct Frame {
            let name: String
            var text = ""
        }

        private(set) var validFeed = false
        private(set) var status: String?
        private(set) var entries: [Entry] = []
        private var entry: Entry?
        private var frames: [Frame] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            let local = name.split(separator: ":").last.map(String.init) ?? name
            guard frames.count < 20 else { parser.abortParsing(); return }
            if frames.isEmpty { validFeed = local == "feed" }
            frames.append(.init(name: local))
            if frames.count == 2, local == "entry", entries.count < 4 { entry = Entry() }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard let index = frames.indices.last, frames[index].text.utf8.count < 6_000 else { return }
            frames[index].text.append(contentsOf: string.prefix(6_000))
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            if let text = String(data: data, encoding: .utf8) { self.parser(parser, foundCharacters: text) }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard let last = frames.popLast() else { return }
            let path = Array(frames.map(\.name).dropFirst()) + [last.name]
            if path == ["result", "status"] {
                status = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
            guard entry != nil else { return }
            let value = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch path {
            case ["entry", "title"]: entry?.title = value
            case ["entry", "id"]: entry?.id = value
            case ["entry", "summary"]: entry?.summary = value
            case ["entry", "published"]: entry?.published = value
            case ["entry", "pubyear"]: entry?.year = value
            case ["entry", "doi"]: entry?.doi = value
            case ["entry", "joi"]: entry?.joi = value
            case ["entry", "material_title", "ja"]: entry?.journal = value
            case ["entry", "article_title", "ja"]: entry?.japaneseTitle = value
            case ["entry", "article_title", "en"]: entry?.englishTitle = value
            case ["entry", "article_link", "ja"]: entry?.japaneseLink = value
            case ["entry", "article_link", "en"]: entry?.englishLink = value
            case ["entry", "author", "name"]: Self.push(value, to: &entry!.authors)
            case ["entry", "author", "ja", "name"]: Self.push(value, to: &entry!.japaneseAuthors)
            case ["entry", "author", "en", "name"]: Self.push(value, to: &entry!.englishAuthors)
            case ["entry"]:
                if let entry { entries.append(entry) }
                self.entry = nil
            default: break
            }
        }

        private static func push(_ value: String, to values: inout [String]) {
            if values.count < 16, !value.isEmpty { values.append(value) }
        }
    }
}
