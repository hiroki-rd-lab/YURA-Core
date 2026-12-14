import Foundation

enum ScholarlyProvider: String, Codable, CaseIterable, Sendable {
    case arxiv, openalex, jstage

    var title: String {
        switch self {
        case .arxiv: "arXiv"
        case .openalex: "OpenAlex"
        case .jstage: "J-STAGE"
        }
    }
}

enum ScholarlyIdentifier {
    static func doi(_ input: String?) -> String? {
        guard var value = input?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        for prefix in ["https://doi.org/", "http://doi.org/", "https://dx.doi.org/", "http://dx.doi.org/", "doi:"] {
            if value.hasPrefix(prefix) {
                value.removeFirst(prefix.count)
                value = value.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return exact(value, #"10\.[0-9]{4,9}/[-._;()/:a-z0-9]+"#, limit: 200)
    }

    static func arxiv(_ input: String?) -> String? {
        guard let input else { return nil }
        let value: String
        if input.hasPrefix("arXiv:") || input.hasPrefix("arxiv:") {
            value = String(input.dropFirst(6))
        } else if let url = URLComponents(string: input), let host = url.host, ["arxiv.org", "www.arxiv.org"].contains(host),
                  ["http", "https"].contains(url.scheme ?? ""), url.port == nil, url.user == nil,
                  url.password == nil, url.query == nil, url.fragment == nil, url.path.hasPrefix("/abs/") {
            value = String(url.path.dropFirst(5))
        } else {
            value = input
        }
        guard exact(value, #"(?:[0-9]{4}\.[0-9]{4,5}|[a-zA-Z][a-zA-Z0-9.-]*/[0-9]{7})(?:v[1-9][0-9]{0,4})?"#, limit: 78) != nil
        else { return nil }
        return value
    }

    static func openAlex(_ input: String?) -> String? {
        guard var value = input else { return nil }
        if value.hasPrefix("https://openalex.org/") { value.removeFirst("https://openalex.org/".count) }
        return exact(value, #"W[0-9]{1,20}"#, limit: 21)
    }

    static func pmc(_ input: String?) -> String? {
        guard let input else { return nil }
        return exact(input, #"PMC[0-9]{1,12}"#, limit: 15)
    }

    static func doiURL(_ doi: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "doi.org"
        parts.path = "/" + doi
        return parts.url
    }

    private static func exact(_ value: String, _ pattern: String, limit: Int) -> String? {
        guard !value.isEmpty, value.utf8.count <= limit,
              value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex else { return nil }
        return value
    }
}

extension ResearchSource {
    func matches(_ other: ResearchSource) -> Bool {
        let firstDOI = ScholarlyIdentifier.doi(doi)
        let secondDOI = ScholarlyIdentifier.doi(other.doi)
        if let firstDOI, let secondDOI, firstDOI == secondDOI { return true }
        if let first = arxivKey, let second = other.arxivKey, first == second { return true }
        for key in ["openalex", "pmid", "pmc-open", "joi"] {
            if let first = identifiers?[key], !first.isEmpty, first == other.identifiers?[key] { return true }
        }
        if firstDOI != nil && secondDOI != nil { return false }
        if let first = arxivKey, let second = other.arxivKey, first != second { return false }
        guard let year, year == other.year else { return false }
        let title = Self.matchTitle(self.title)
        return title.count >= 10 && title == Self.matchTitle(other.title)
    }

    static func deduplicated(_ sources: [ResearchSource]) -> [ResearchSource] {
        var result: [ResearchSource] = []
        for candidate in sources {
            let equivalent = result.indices.filter { result[$0].matches(candidate) }
            guard let first = equivalent.first else { result.append(candidate); continue }
            let records = equivalent.map { result[$0] } + [candidate]
            var best = records.max(by: { $0.coverageRank < $1.coverageRank }) ?? candidate
            let identifiers = records.reduce(into: best.identifiers ?? [:]) { found, record in
                for (key, value) in record.identifiers ?? [:] where found[key] == nil { found[key] = value }
            }
            var seen = Set<String>()
            let related = records.flatMap { $0.relatedIdentifiers ?? [] }.filter { seen.insert($0).inserted }
            if best.doi == nil { best.doi = records.compactMap(\.doi).first }
            if best.year == nil { best.year = records.compactMap(\.year).first }
            if best.authors?.isEmpty != false { best.authors = records.compactMap(\.authors).first(where: { !$0.isEmpty }) }
            best.identifiers = identifiers.isEmpty ? nil : identifiers
            best.relatedIdentifiers = related.isEmpty ? nil : Array(related.prefix(24))
            result[first] = best
            for index in equivalent.dropFirst().reversed() { result.remove(at: index) }
        }
        return result
    }

    private var coverageRank: Int {
        if coverage?.contains("全文") == true { return 2 }
        if abstract?.isEmpty == false || coverage?.contains("抄録") == true { return 1 }
        return 0
    }

    private var arxivKey: String? {
        let repositoryDOI = ScholarlyIdentifier.doi(doi).flatMap { value in
            value.hasPrefix("10.48550/arxiv.") ? String(value.dropFirst("10.48550/arxiv.".count)) : nil
        }
        let id = ScholarlyIdentifier.arxiv(identifiers?["arxiv"] ?? repositoryDOI ?? url.absoluteString)
        return id?.lowercased().replacingOccurrences(of: #"v[0-9]+$"#, with: "", options: .regularExpression)
    }

    private static func matchTitle(_ title: String) -> String {
        let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                   locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}

extension ResearchTools {
    private static let arxivGate = ScholarlyRateGate(interval: .seconds(3))
    private static let openAlexGate = ScholarlyRateGate()
    private static let jstageGate = ScholarlyRateGate()
    private static let atomTypes: Set<String> = ["application/atom+xml", "application/xml", "text/xml"]
    private static let openAlexFields = "id,doi,title,publication_year,authorships,abstract_inverted_index,referenced_works"

    static func scholarlyURL(provider: ScholarlyProvider, query: String) throws -> URL {
        guard query.utf8.count <= 512,
              query.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format })
        else { throw Failure.invalidQuery }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw Failure.invalidQuery }

        switch provider {
        case .arxiv:
            // Search literally inside the provider's phrase syntax. Drop its quote and escape delimiters.
            let phrase = query.filter { $0 != "\"" && $0 != "\\" }.trimmingCharacters(in: .whitespaces)
            guard !phrase.isEmpty else { throw Failure.invalidQuery }
            return try scholarlyURL(host: "export.arxiv.org", path: "/api/query", fields: [
                ("search_query", "all:\"" + phrase + "\""), ("start", "0"), ("max_results", "4")
            ])
        case .openalex:
            return try openAlexURL(key: "search", value: query)
        case .jstage:
            return try scholarlyURL(host: "api.jstage.jst.go.jp", path: "/searchapi/do", fields: [
                ("service", "3"), ("article", query), ("count", "4")
            ])
        }
    }

    static func relatedURL(openAlexID: String, citing: Bool = true) throws -> URL {
        guard let id = ScholarlyIdentifier.openAlex(openAlexID) else { throw Failure.invalidQuery }
        return try openAlexURL(key: "filter", value: (citing ? "cites:" : "cited_by:") + id)
    }

    func scholarly(provider: ScholarlyProvider, query: String) async throws -> [ResearchSource] {
        let url = try Self.scholarlyURL(provider: provider, query: query)
        return try await scholarly(provider: provider, url: url)
    }

    func related(openAlexID: String, citing: Bool = true) async throws -> [ResearchSource] {
        let url = try Self.relatedURL(openAlexID: openAlexID, citing: citing)
        return try await scholarly(provider: .openalex, url: url)
    }

    private func scholarly(provider: ScholarlyProvider, url: URL) async throws -> [ResearchSource] {
        let gate: ScholarlyRateGate
        switch provider {
        case .arxiv: gate = Self.arxivGate
        case .openalex: gate = Self.openAlexGate
        case .jstage: gate = Self.jstageGate
        }
        guard await gate.begin() else { throw Failure.rateLimit }
        let body: Data
        do {
            body = try await responseData(at: url, provider: provider.title,
                                          acceptedTypes: provider == .openalex ? ["application/json"] : Self.atomTypes)
        } catch {
            await gate.end()
            throw error
        }
        await gate.end()
        return try Self.parseScholarly(body, provider: provider, retrievedAt: Date())
    }

    static func parseScholarly(_ data: Data, provider: ScholarlyProvider, retrievedAt: Date) throws -> [ResearchSource] {
        let sources: [ResearchSource]
        switch provider {
        case .openalex: sources = try openAlexSources(data, retrievedAt: retrievedAt)
        case .arxiv, .jstage: sources = try ScholarlyAtom.parse(data, provider: provider, retrievedAt: retrievedAt)
        }
        return ResearchSource.deduplicated(sources)
    }

    private static func openAlexURL(key: String, value: String) throws -> URL {
        try scholarlyURL(host: "api.openalex.org", path: "/works", fields: [(key, value), ("per_page", "4"), ("select", openAlexFields)])
    }

    static func scholarlyURL(host: String, path: String, fields: [(String, String)]) throws -> URL {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let query = try fields.map { name, value in
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: unreserved) else { throw Failure.invalidQuery }
            return name + "=" + encoded
        }.joined(separator: "&")
        let suffix = query.isEmpty ? "" : "?" + query
        guard let url = URL(string: "https://" + host + path + suffix), url.host == host else { throw Failure.invalidQuery }
        return url
    }

    private struct OpenAlexResponse: Decodable {
        struct Work: Decodable {
            struct Authorship: Decodable {
                struct Author: Decodable { let displayName: String? }
                let author: Author?
            }
            let id: String
            let doi: String?
            let title: String?
            let publicationYear: Int?
            let authorships: [Authorship]?
            let abstractInvertedIndex: [String: [Int]]?
            let referencedWorks: [String]?
        }
        let results: [Work]
    }

    private static func openAlexSources(_ data: Data, retrievedAt: Date) throws -> [ResearchSource] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(OpenAlexResponse.self, from: data) else { throw Failure.invalidResponse }
        return response.results.prefix(4).compactMap { item in
            let title = plainText(item.title, limit: 380)
            guard !title.isEmpty, let id = ScholarlyIdentifier.openAlex(item.id),
                  let url = URL(string: "https://openalex.org/" + id) else { return nil }
            let authors = (item.authorships ?? []).prefix(16).map { plainText($0.author?.displayName, limit: 100) }.filter { !$0.isEmpty }
            let abstract = unpackAbstract(item.abstractInvertedIndex)
            let referenced = Array((item.referencedWorks ?? []).compactMap(ScholarlyIdentifier.openAlex).prefix(24))
            return .init(title: title, url: url, retrievedAt: retrievedAt,
                         text: abstract ?? "書誌情報のみ取得しました。", provider: "OpenAlex",
                         authors: authors, doi: ScholarlyIdentifier.doi(item.doi),
                         coverage: abstract == nil ? "書誌情報" : "公開抄録の抜粋", year: item.publicationYear,
                         abstract: abstract, identifiers: ["openalex": id], relatedIdentifiers: referenced.isEmpty ? nil : referenced)
        }
    }

    private static func unpackAbstract(_ index: [String: [Int]]?) -> String? {
        guard let index, !index.isEmpty else { return nil }
        var words = [String?](repeating: nil, count: 550)
        for (token, positions) in index {
            guard token.utf8.count <= 180 else { return nil }
            for position in positions where words.indices.contains(position) {
                guard words[position] == nil else { return nil }
                words[position] = token
            }
        }
        let text = plainText(words.prefix(while: { $0 != nil }).compactMap { $0 }.joined(separator: " "), limit: 2_400)
        return text.isEmpty ? nil : text
    }
}
