import Foundation

extension ResearchTools {
    static func openFullTextURL(pmcid: String) throws -> URL {
        guard let pmcid = ScholarlyIdentifier.pmc(pmcid),
              let url = URL(string: "https://www.ebi.ac.uk/europepmc/webservices/rest/" + pmcid + "/fullTextXML") else {
            throw Failure.unsupportedURL
        }
        return url
    }

    func openFullText(pmcid: String) async throws -> ResearchSource {
        let url = try Self.openFullTextURL(pmcid: pmcid)
        let bytes = try await responseData(at: url, provider: "Europe PMC", acceptedTypes: ["application/xml", "text/xml"])
        return try Self.parseOpenFullText(bytes, pmcid: pmcid, retrievedAt: Date())
    }

    static func parseOpenFullText(_ data: Data, pmcid: String, retrievedAt: Date) throws -> ResearchSource {
        guard let requested = ScholarlyIdentifier.pmc(pmcid), let raw = String(data: data, encoding: .utf8) else {
            throw Failure.invalidResponse
        }
        // JATS documents may identify a DTD, but external and internal subsets must never be parsed.
        let simpleDeclaration = #"<!DOCTYPE[ \t\r\n]+article[ \t\r\n]+(?:PUBLIC[ \t\r\n]+["'][^"'\[\]<>]*["'][ \t\r\n]+)?(?:SYSTEM[ \t\r\n]+)?["'][^"'\[\]<>]*["'][ \t\r\n]*>"#
        let text = raw.replacingOccurrences(of: simpleDeclaration, with: "", options: .regularExpression)
        let document = try ScholarlyAtom.parseXML(Data(text.utf8), delegate: OpenArticle())
        guard !document.exceedsLimit, let canonical = document.identifier, canonical == requested,
              let license = document.license, !document.title.isEmpty, !document.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: "https://europepmc.org/articles/" + canonical) else { throw Failure.invalidResponse }
        return .init(title: plainText(document.title, limit: 380), url: url, retrievedAt: retrievedAt,
                     text: document.body.trimmingCharacters(in: .whitespacesAndNewlines),
                     provider: "Europe PMC (EMBL-EBI)", doi: ScholarlyIdentifier.doi(document.doi),
                     coverage: "公開本文テキスト", identifiers: ["pmc-open": canonical], license: license)
    }
}

private final class OpenArticle: NSObject, XMLParserDelegate {
    var title = ""
    var identifier: String?
    var doi: String?
    var license: String?
    var body = ""
    var exceedsLimit = false
    private var stack: [String] = []
    private var idKind: String?
    private var idValue = ""
    private var withinBody = false
    private var inTitle = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        stack.append(name)
        guard stack.count <= 48 else { exceedsLimit = true; parser.abortParsing(); return }
        if stack == ["article", "body"] { withinBody = true }
        if stack == ["article", "front", "article-meta", "title-group", "article-title"] { inTitle = true }
        if stack == ["article", "front", "article-meta", "article-id"] {
            idKind = attributes["pub-id-type"]
            idValue = ""
        }
        if stack == ["article", "front", "article-meta", "permissions", "license"],
           let raw = attributes["xlink:href"], let url = URLComponents(string: raw),
           ["https", "http"].contains(url.scheme), url.host == "creativecommons.org",
           url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
           url.path.range(of: #"^/(licenses/(by|by-sa)/[0-9]\.[0-9]|publicdomain/zero/1\.0)/?$"#,
                          options: .regularExpression) != nil {
            license = "https://creativecommons.org" + url.path
        }
    }

    func parser(_ parser: XMLParser, foundCharacters text: String) {
        if idKind != nil, idValue.utf8.count < 250 { idValue += text }
        if inTitle, title.utf8.count < 1_600 { title += text }
        guard withinBody else { return }
        body += text
        if body.utf8.count > 120_000 { exceedsLimit = true; parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if let text = String(data: data, encoding: .utf8) { self.parser(parser, foundCharacters: text) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if withinBody, ["title", "p", "sec", "caption", "disp-formula", "table-wrap"].contains(name) { body += "\n" }
        if stack == ["article", "body"] { withinBody = false }
        if stack == ["article", "front", "article-meta", "title-group", "article-title"] { inTitle = false }
        if stack == ["article", "front", "article-meta", "article-id"] {
            let value = idValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if let idKind, ["pmc", "pmcid"].contains(idKind) {
                identifier = ScholarlyIdentifier.pmc(value.hasPrefix("PMC") ? value : "PMC" + value)
            }
            if idKind == "doi" { doi = value }
            idKind = nil
        }
        _ = stack.popLast()
    }
}
