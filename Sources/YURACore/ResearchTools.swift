import Foundation

/// Retrieved titles and excerpts are external data. They cannot authorize an operation.
struct ResearchSource: Codable, Sendable {
    let title: String
    let url: URL
    let retrievedAt: Date
    let text: String
    let provider: String
    var authors: [String]? = nil
    var doi: String? = nil
    var coverage: String? = nil
    var year: Int? = nil
    var abstract: String? = nil
    var identifiers: [String: String]? = nil
    var relatedIdentifiers: [String]? = nil
    var license: String? = nil
}

struct ResearchTools: Sendable {
    private static let provider = "Europe PMC (EMBL-EBI)"
    private static let endpoint = URL(string: "https://www.ebi.ac.uk/europepmc/webservices/rest/search")!
    private static let crossrefEndpoint = URL(string: "https://api.crossref.org/v1/works")!
    private static let crossrefGate = ScholarlyRateGate()
    private static let maximumResponseBytes = 512 * 1_024
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private struct SearchResponse: Decodable {
        struct ResultList: Decodable {
            let result: [Record]
        }

        let resultList: ResultList
    }

    private struct Record: Decodable {
        struct JournalInfo: Decodable {
            struct Journal: Decodable {
                let title: String?
            }

            let journal: Journal?
        }

        let id: String?
        let source: String?
        let title: String?
        let abstractText: String?
        let journalTitle: String?
        let journalInfo: JournalInfo?
        let pubYear: String?
        let doi: String?
        let authorString: String?
        let pmcid: String?
        let isOpenAccess: String?
    }

    enum Failure: LocalizedError {
        case invalidQuery, invalidLimit, unsupportedURL, unavailable(String), timedOut(String), redirected, invalidResponse
        case responseTooLarge, notFound, rateLimit
        case status(Int)

        var errorDescription: String? {
            switch self {
            case .invalidQuery: CoreL10n.text(ja: "検索語を入力してください。検索語はUTF-8で512バイトまでです。", en: "Enter a search query up to 512 UTF-8 bytes.")
            case .invalidLimit: CoreL10n.text(ja: "検索件数は1〜6件です。", en: "Search result limit must be between 1 and 6.")
            case .unsupportedURL: CoreL10n.text(ja: "Europe PMCのPubMed論文URL（https://europepmc.org/article/MED/…）を指定してください。", en: "Specify a Europe PMC article URL (https://europepmc.org/article/MED/...).")
            case .unavailable(let provider): CoreL10n.text(ja: "\(provider)に接続できませんでした。", en: "Could not connect to \(provider).")
            case .timedOut(let provider): CoreL10n.text(ja: "\(provider)への接続がタイムアウトしました。", en: "Connection to \(provider) timed out.")
            case .redirected: CoreL10n.text(ja: "取得先の変更が提示されたため、通信を中止しました。", en: "Aborted due to an unapproved HTTP redirect.")
            case .invalidResponse: CoreL10n.text(ja: "公開文献サービスから利用できる形式の応答が返りませんでした。", en: "Invalid response format from public literature provider.")
            case .responseTooLarge: CoreL10n.text(ja: "文献サービスの応答が上限を超えました。", en: "Literature provider response exceeded size limit.")
            case .rateLimit: CoreL10n.text(ja: "検索の間隔が短すぎます。しばらく待ってから、改めて承認してください。", en: "Literature search rate limit exceeded. Wait before retrying.")
            case .notFound: CoreL10n.text(ja: "指定した論文はEurope PMCで取得できませんでした。", en: "The requested article was not found on Europe PMC.")
            case .status(let status): CoreL10n.text(ja: "公開文献サービスがHTTP \(status)を返しました。", en: "Literature provider returned HTTP \(status).")
            }
        }
    }

    static func searchURL(query: String, limit: Int = 5) throws -> URL {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.utf8.count <= 512,
              query.unicodeScalars.allSatisfy({ scalar in
                  !CharacterSet.controlCharacters.contains(scalar) && scalar.properties.generalCategory != .format
              }) else { throw Failure.invalidQuery }
        guard (1...6).contains(limit) else { throw Failure.invalidLimit }
        return try requestURL(query: "(\(query)) AND SRC:MED", limit: limit)
    }

    static func crossrefURL(query: String) throws -> URL {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.utf8.count <= 512,
              query.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format }),
              let encoded = query.addingPercentEncoding(withAllowedCharacters: unreserved),
              let url = URL(string: crossrefEndpoint.absoluteString + "?query.bibliographic=\(encoded)&rows=4&select=DOI,title,author,published,container-title,type")
        else { throw Failure.invalidQuery }
        return url
    }

    static func fetchURL(_ url: String) throws -> URL {
        let id = try publicationID(url)
        return try requestURL(query: "EXT_ID:\(id) AND SRC:MED", limit: 1)
    }

    func search(query: String, limit: Int = 5) async throws -> [ResearchSource] {
        let requestURL = try Self.searchURL(query: query, limit: limit)
        let records = try await records(at: requestURL)
        let retrievedAt = Date()
        var seen = Set<String>()
        return records.prefix(limit).compactMap { record in
            guard let id = record.id, seen.insert(id).inserted else { return nil }
            return Self.source(record, retrievedAt: retrievedAt)
        }
    }

    func fetch(url: String) async throws -> ResearchSource {
        let id = try Self.publicationID(url)
        let records = try await records(at: Self.fetchURL(url))
        guard let record = records.first(where: { $0.id == id && $0.source == "MED" }),
              let source = Self.source(record, retrievedAt: Date()) else { throw Failure.notFound }
        return source
    }

    private static func publicationID(_ raw: String) throws -> String {
        let prefix = "https://europepmc.org/article/MED/"
        guard raw.hasPrefix(prefix) else { throw Failure.unsupportedURL }
        let id = String(raw.dropFirst(prefix.count))
        guard isPublicationID(id) else { throw Failure.unsupportedURL }
        return id
    }

    private static func isPublicationID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 12 && id.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func requestURL(query: String, limit: Int) throws -> URL {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: unreserved),
              let url = URL(string: endpoint.absoluteString + "?query=\(encoded)&format=json&resultType=core&pageSize=\(limit)")
        else { throw Failure.invalidQuery }
        return url
    }

    private struct CrossrefResponse: Decodable {
        struct Message: Decodable {
            struct Item: Decodable {
                struct Author: Decodable { let given: String?; let family: String?; let name: String? }
                struct Published: Decodable {
                    let dateParts: [[Int]]
                    enum CodingKeys: String, CodingKey { case dateParts = "date-parts" }
                }
                let doi: String?
                let title: [String]?
                let author: [Author]?
                let published: Published?
                let containerTitle: [String]?
                let type: String?
                enum CodingKeys: String, CodingKey {
                    case doi = "DOI", containerTitle = "container-title", title, author, published, type
                }
            }
            let items: [Item]
        }
        let message: Message
    }

    func crossref(query: String) async throws -> [ResearchSource] {
        let url = try Self.crossrefURL(query: query)
        guard await Self.crossrefGate.begin() else { throw Failure.rateLimit }
        let body: Data
        do { body = try await responseData(at: url, provider: "Crossref") }
        catch { await Self.crossrefGate.end(); throw error }
        await Self.crossrefGate.end()
        guard let response = try? JSONDecoder().decode(CrossrefResponse.self, from: body) else { throw Failure.invalidResponse }
        let now = Date()
        var seen = Set<String>()
        return response.message.items.prefix(4).compactMap { item in
            guard let doi = item.doi?.lowercased(), doi.utf8.count <= 200,
                  doi.range(of: #"^10\.[0-9]{4,9}/[-._;()/:a-z0-9]+$"#, options: .regularExpression) == doi.startIndex..<doi.endIndex,
                  seen.insert(doi).inserted else { return nil }
            var resolver = URLComponents()
            resolver.scheme = "https"
            resolver.host = "doi.org"
            resolver.path = "/" + doi
            let title = Self.plainText(item.title?.first, limit: 400)
            guard !title.isEmpty, let recordURL = resolver.url else { return nil }
            let authors = (item.author ?? []).prefix(16).map { author in
                Self.plainText(author.name ?? [author.given, author.family].compactMap { $0 }.joined(separator: " "), limit: 100)
            }.filter { !$0.isEmpty }
            let year = item.published?.dateParts.first?.first
            let container = Self.plainText(item.containerTitle?.first, limit: 180)
            let metadata = [container, year.map(String.init) ?? "", item.type ?? ""].filter { !$0.isEmpty }.joined(separator: " • ")
            return ResearchSource(title: title, url: recordURL, retrievedAt: now,
                                  text: metadata, provider: "Crossref", authors: Array(authors), doi: doi, coverage: "書誌情報",
                                  year: year)
        }
    }

    private func records(at url: URL) async throws -> [Record] {
        let body = try await responseData(at: url, provider: "Europe PMC")
        guard let decoded = try? JSONDecoder().decode(SearchResponse.self, from: body) else { throw Failure.invalidResponse }
        return decoded.resultList.result
    }

    func responseData(at url: URL, provider: String, acceptedTypes: Set<String> = ["application/json"]) async throws -> Data {
        try Task.checkCancellation()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 18
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
        ]
        let session = URLSession(configuration: configuration, delegate: PublicResearchTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue(acceptedTypes.sorted().joined(separator: ", "), forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("YURA/0.4", forHTTPHeaderField: "User-Agent")

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse, response.url == url else { throw Failure.invalidResponse }
            if (300..<400).contains(response.statusCode) { throw Failure.redirected }
            if response.statusCode == 429 { throw Failure.rateLimit }
            guard response.statusCode == 200 else { throw Failure.status(response.statusCode) }
            guard let mimeType = response.mimeType, acceptedTypes.contains(mimeType) else { throw Failure.invalidResponse }
            guard response.expectedContentLength <= Int64(Self.maximumResponseBytes) else { throw Failure.responseTooLarge }

            var body = Data()
            for try await byte in bytes {
                guard body.count < Self.maximumResponseBytes else { throw Failure.responseTooLarge }
                body.append(byte)
                if body.count.isMultiple(of: 4096) { try Task.checkCancellation() }
            }
            try Task.checkCancellation()
            return body
        } catch let error as Failure {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw Failure.timedOut(provider)
        } catch {
            throw Failure.unavailable(provider)
        }
    }

    private static func source(_ record: Record, retrievedAt: Date) -> ResearchSource? {
        guard record.source == "MED", let id = record.id, isPublicationID(id),
              let url = URL(string: "https://europepmc.org/article/MED/\(id)") else { return nil }
        let title = plainText(record.title, limit: 400)
        guard !title.isEmpty else { return nil }
        let journal = plainText(record.journalTitle ?? record.journalInfo?.journal?.title, limit: 300)
        let year = plainText(record.pubYear, limit: 16)
        let doi = ScholarlyIdentifier.doi(record.doi)
        let abstract = plainText(record.abstractText, limit: 1_200)
        let bibliography = [journal, year, doi.map { "DOI " + $0 } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " • ")
        let excerpt = abstract.isEmpty ? "公開レコードに抄録がありません。書誌情報のみ取得しました。" : "公開抄録の抜粋\n" + abstract
        var identifiers = ["pmid": id]
        if record.isOpenAccess == "Y", let pmcid = ScholarlyIdentifier.pmc(record.pmcid) {
            identifiers["pmc-open"] = pmcid
        }
        return .init(title: title, url: url, retrievedAt: retrievedAt,
                     text: [bibliography, excerpt].filter { !$0.isEmpty }.joined(separator: "\n\n"), provider: provider,
                     authors: record.authorString.map { $0.split(separator: ",").prefix(16).map { plainText(String($0), limit: 100) } },
                     doi: doi, coverage: abstract.isEmpty ? "書誌情報" : "公開抄録の抜粋", year: Int(year),
                     abstract: abstract.isEmpty ? nil : abstract, identifiers: identifiers)
    }

    static func plainText(_ raw: String?, limit: Int) -> String {
        let source = String((raw ?? "").prefix(12_000))
        let withoutMarkup = source.replacingOccurrences(of: #"<[^<>]{1,512}>"#, with: " ", options: .regularExpression)
        let replacements = [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")]
        let decoded = replacements.reduce(withoutMarkup) { value, replacement in
            value.replacingOccurrences(of: replacement.0, with: replacement.1)
        }
        let visible = String(decoded.unicodeScalars.filter {
            (!CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)) &&
                $0.properties.generalCategory != .format
        })
        let normalized = visible.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return normalized.count > limit ? String(normalized.prefix(limit)) + "…" : normalized
    }
}

actor ScholarlyRateGate {
    private var active = false
    private var lastStart: ContinuousClock.Instant?
    private let interval: Duration

    init(interval: Duration = .seconds(1)) { self.interval = interval }

    func begin() -> Bool {
        let now = ContinuousClock.now
        guard !active, lastStart.map({ $0.duration(to: now) >= interval }) ?? true else { return false }
        active = true
        lastStart = now
        return true
    }

    func end() { active = false }
}

private final class PublicResearchTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let allowed = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(allowed ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let allowed = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(allowed ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
