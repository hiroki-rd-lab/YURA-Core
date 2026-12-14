import Foundation

enum LiteratureOperation: String, Codable, Sendable {
    case search, related, references, fullText
}

struct LiteratureCall: Codable, Sendable {
    let provider: ResearchProvider
    let query: String
    let destination: String
    var operation: LiteratureOperation = .search

    init(provider: ResearchProvider, query: String, operation: LiteratureOperation = .search) throws {
        self.provider = provider
        self.query = query
        self.operation = operation
        destination = try provider.destination(query, operation: operation).absoluteString
    }

    func matchesApprovedDestination() throws -> Bool {
        try provider.destination(query, operation: operation).absoluteString == destination
    }
}

struct ResearchCitation: Codable, Equatable, Sendable {
    enum Scope: String, Codable, Sendable {
        case metadata, abstract, fullText

        var evidence: ResearchEvidence {
            switch self {
            case .metadata: .metadata
            case .abstract: .abstract
            case .fullText: .fullText
            }
        }

        var rank: Int {
            switch self {
            case .metadata: 0
            case .abstract: 1
            case .fullText: 2
            }
        }
    }

    struct Observation: Codable, Equatable, Sendable {
        var provider: String
        var url: String
        var retrievedAt: Date
        var coverage: Scope
    }

    var title: String
    var authors: [String]
    var year: Int?
    var url: String
    var doi: String?
    var retrievedAt: Date
    var coverage: Scope
    var provider: String
    var identifiers: [String: String]
    var relatedIdentifiers: [String]
    var relatedResearchID: UUID
    var observations: [Observation]
    var license: String?

    init(_ source: ResearchSource, projectID: UUID) {
        title = String(source.title.prefix(240))
        authors = Array((source.authors ?? []).prefix(40)).map { String($0.prefix(180)) }
        year = source.year
        url = source.url.absoluteString
        doi = source.doi
        retrievedAt = source.retrievedAt
        if source.license != nil && source.coverage == "公開本文テキスト" {
            coverage = .fullText
        } else {
            coverage = source.abstract != nil || source.coverage?.contains("抄録") == true ? .abstract : .metadata
        }
        provider = source.provider
        identifiers = source.identifiers ?? [:]
        relatedIdentifiers = source.relatedIdentifiers ?? []
        relatedResearchID = projectID
        observations = [.init(provider: provider, url: url, retrievedAt: retrievedAt, coverage: coverage)]
        license = source.license
    }

    mutating func addObservation(_ new: Self) {
        if new.coverage.rank > coverage.rank || (new.coverage == coverage && new.retrievedAt >= retrievedAt) {
            coverage = new.coverage
            url = new.url
            provider = new.provider
            retrievedAt = new.retrievedAt
        }
        doi = doi ?? new.doi
        year = year ?? new.year
        license = license ?? new.license
        if authors.isEmpty { authors = new.authors }
        identifiers.merge(new.identifiers) { old, _ in old }
        relatedIdentifiers = Array(Set(relatedIdentifiers + new.relatedIdentifiers).sorted().prefix(32))
        for observation in new.observations {
            observations.removeAll { $0.provider == observation.provider && $0.url == observation.url && $0.coverage == observation.coverage }
            observations.append(observation)
        }
        observations = Array(observations.suffix(8))
    }

    func matches(_ other: ResearchSource) -> Bool {
        guard let parsedURL = URL(string: url) else { return false }
        let stored = ResearchSource(title: title, url: parsedURL, retrievedAt: retrievedAt,
                                    text: "", provider: provider, authors: authors, doi: doi, year: year,
                                    identifiers: identifiers)
        return stored.matches(other)
    }
}
