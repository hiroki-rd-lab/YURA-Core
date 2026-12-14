import Foundation
import CryptoKit

struct MemoryRelationship: Codable, Equatable {
    var subject: String
    var relation: String
    var object: String
    var event: String? = nil

    var isValid: Bool {
        ([subject, relation, object] + [event].compactMap { $0 }).allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf16.count <= 180
        }
    }
}

struct MemorySource: Codable, Equatable {
    var id: UUID
    var citation: String
    var title: String
    var source: String
    var category: MemoryCategory
}

struct MemorySearchTrace: Encodable {
    struct Candidate: Encodable {
        var id: UUID
        var title: String
        var category: MemoryCategory
        var score: Double
        var reason: String
        var selected = false
        var source: String? = nil
        var confidence: Double? = nil
    }

    var query: String
    var queryTerms: [String]
    var searchedCount: Int
    var candidates: [Candidate]
    var includedIds: [UUID]
    var sentIds: [UUID] = []
    var approvalState: String
    var memoryAvailability: String? = nil
    var characterCount: Int = 0
    var estimatedTokens: Int = 0

    mutating func measure(_ payload: String) {
        characterCount = payload.count
        // Model tokenizers differ. This deliberately rough estimate is shared only with the local inspector.
        let ascii = payload.unicodeScalars.lazy.filter { $0.isASCII }.count
        estimatedTokens = (ascii + 3) / 4 + payload.unicodeScalars.count - ascii
    }
}

enum MemoryGrounding {
    static func resolve(_ answer: String, against sources: [MemorySource]) -> (sources: [MemorySource], unknown: Int) {
        let pattern = #/\[M[0-9]{1,6}\]/#
        let cited = Set(answer.matches(of: pattern).map { String($0.output.dropFirst().dropLast()) })
        let known = Set(sources.map(\.citation))
        return (sources.filter { cited.contains($0.citation) }, cited.subtracting(known).count)
    }
}

struct MemoryReviewFile: Decodable {
    struct Structure: Decodable {
        var id: UUID
        var textSHA256: String
        var relationships: [MemoryRelationship]
        var excerpt: String?
    }

    var version: Int
    var structures: [Structure]
    var drafts: [MemoryNote]

    func apply(to data: inout LocalData) throws {
        guard version == 1, structures.count <= 100, drafts.count <= 100,
              Set(structures.map(\.id)).count == structures.count,
              Set(drafts.map(\.id)).count == drafts.count,
              drafts.allSatisfy({ $0.isValid && $0.transfer?.externalAllowed == false }) else {
            throw LocalDataStore.DataError.invalidNotes
        }
        for structure in structures {
            guard structure.relationships.count <= 12, structure.relationships.allSatisfy(\.isValid),
                  let index = data.memories.firstIndex(where: { $0.id == structure.id }) else {
                throw LocalDataStore.DataError.invalidNotes
            }
            let digest = SHA256.hash(data: Data(data.memories[index].text.utf8))
                .map { String(format: "%02x", $0) }.joined()
            guard digest == structure.textSHA256 else { throw LocalDataStore.DataError.invalidNotes }
            data.memories[index].relationships = structure.relationships
            data.memories[index].groundingExcerpt = structure.excerpt
            guard data.memories[index].isValid else { throw LocalDataStore.DataError.invalidNotes }
        }
        let known = Set(data.memories.map(\.id) + data.memoryDrafts.map(\.id))
        data.memoryDrafts.append(contentsOf: drafts.filter { !known.contains($0.id) })
        guard data.memoryDrafts.count <= 100 else { throw LocalDataStore.DataError.invalidNotes }
    }
}
