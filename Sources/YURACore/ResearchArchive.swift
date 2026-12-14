import Foundation

enum ResearchCategory: String, Codable, CaseIterable, Sendable {
    case research, literature, hypothesis, experiment, simulation, works, questions, feedback, connections
    case sourceCode, shader, executionLog, verification, failedExperiment
}

enum ResearchStage: String, Codable, CaseIterable, Sendable {
    case candidate, planning, awaitingApproval, research, designing, computing, experiment, verifying, creating, completed, paused, failed, ended
}

enum ResearchMethod: String, Codable, Sendable { case generated }

enum ResearchEvidence: String, Codable, Sendable {
    case original, hypothesis, model, creation, metadata, abstract, fullText, unverified, feedback
}

struct ResearchArchivedFile: Codable, Equatable, Sendable {
    var path: String
    var sha256: String
    var bytes: Int

    init(path: String, sha256: String, bytes: Int) {
        self.path = path
        self.sha256 = sha256
        self.bytes = bytes
    }

    init(_ file: WorkspaceDocument) {
        self.init(path: file.path, sha256: file.sha256, bytes: file.bytes)
    }

    init(_ file: WorkspaceArtifact) {
        self.init(path: file.path, sha256: file.sha256, bytes: file.bytes)
    }
}

struct ResearchAsset: Codable, Equatable, Sendable {
    var id = UUID()
    var category: ResearchCategory
    var title: String
    var text: String
    var path: String? = nil
    var relatedIDs: [UUID] = []
    var createdAt = Date()
    var sha256: String? = nil
    var source: String? = nil
    var evidence: ResearchEvidence? = nil
    var attachments: [ResearchArchivedFile]? = nil
    var citation: ResearchCitation? = nil
}

struct ResearchCheckpoint: Codable, Equatable, Sendable {
    var completed: [String] = []
    var next = "研究の問いと計画を作成する"
    var resumeAutomatically = false
    var resumeAttempts: Int? = nil
    var history: [String] = []
    var topic: String? = nil

    mutating func record(_ reason: String) {
        history.append(String(reason.prefix(500)))
        history = Array(history.suffix(12))
    }
}

struct ScientificProgress: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case independent, branch, reverify }

    var kind: Kind = .independent
    var parentID: UUID? = nil
    var queries: [ScientificSearchQuery] = []
    var awaitingLiterature: Bool? = nil
    var skipLiterature: Bool? = nil
}

struct ResearchProject: Codable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var question: String = ""
    var reason: String = ""
    var stage: ResearchStage = .candidate
    var createdAt = Date()
    var updatedAt = Date()
    var assets: [ResearchAsset] = []
    var selectedPreset: String? = nil
    var error: String? = nil
    var checkpoint: ResearchCheckpoint? = nil
    var runMetrics: ResearchRunMetrics? = nil
    var method: ResearchMethod? = nil
    var scientific: ScientificProgress? = nil
    var collective: Bool? = nil

    var displayID: String {
        id == ResearchArchive.research001ID ? "Research 001" : "Research " + id.uuidString.prefix(8)
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, question, reason, stage, createdAt, updatedAt, assets, selectedPreset, error, checkpoint, runMetrics, method, scientific, collective
    }

    private enum LabelKeys: String, CodingKey { case displayID }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(title, forKey: .title)
        try fields.encode(question, forKey: .question)
        try fields.encode(reason, forKey: .reason)
        try fields.encode(stage, forKey: .stage)
        try fields.encode(createdAt, forKey: .createdAt)
        try fields.encode(updatedAt, forKey: .updatedAt)
        try fields.encode(assets, forKey: .assets)
        try fields.encodeIfPresent(selectedPreset, forKey: .selectedPreset)
        try fields.encodeIfPresent(error, forKey: .error)
        try fields.encodeIfPresent(checkpoint, forKey: .checkpoint)
        try fields.encodeIfPresent(runMetrics, forKey: .runMetrics)
        try fields.encodeIfPresent(method, forKey: .method)
        try fields.encodeIfPresent(scientific, forKey: .scientific)
        try fields.encodeIfPresent(collective, forKey: .collective)
        var labels = encoder.container(keyedBy: LabelKeys.self)
        try labels.encode(displayID, forKey: .displayID)
    }
}

enum ResearchArchiveError: LocalizedError, Equatable {
    case invalidIndex, unsupportedVersion, invalidArtifact, changedArtifact, capacity, missingSource

    var errorDescription: String? {
        switch self {
        case .invalidIndex: "研究アーカイブの形式を確認できません。"
        case .unsupportedVersion: "この版では研究アーカイブの形式を読み込めません。"
        case .invalidArtifact: "選んだファイルはこの研究に登録されていません。"
        case .changedArtifact: "保存時からファイルの内容が変わっています。"
        case .capacity: "研究アーカイブの容量上限に達しました。"
        case .missingSource: "Research 001 の原資料または記録を確認できません。"
        }
    }
}

/// Stores curated research records and verified text assets outside the engine's workspace.
struct ResearchArchive: Sendable {
    private struct Index: Codable {
        var version = 1
        var projects: [ResearchProject]
    }

    static let defaultByteLimit = 64 * 1024 * 1024
    static let research001ID = UUID(uuidString: "59555241-0000-4000-8000-000000000001")!
    private static let indexLimit = WorkspaceTools.maximumResearchIndexBytes
    private static let indexName = "research.json"
    private static let projectLimit = 2_048
    private static let entryLimit = 4_096
    private static let metadataAllowance = 32 * 1_024

    let root: URL
    var importWorkspace: URL? = nil

    private var workspace: WorkspaceTools { .init(root: root) }

    func prepare() throws {
        try workspace.prepare()
    }

    func load() throws -> [ResearchProject] {
        let text: String
        do {
            text = try workspace.readResearchArtifact(path: Self.indexName, maxBytes: Self.indexLimit).text
        } catch WorkspaceError.notFound {
            return []
        }
        let index = try JSONDecoder().decode(Index.self, from: Data(text.utf8))
        guard index.version == 1 else { throw ResearchArchiveError.unsupportedVersion }
        try validate(index.projects)
        return index.projects
    }

    func save(_ projects: [ResearchProject], byteLimit: Int = Self.defaultByteLimit, maintenance: Bool = false) throws {
        try prepare()
        try validate(projects)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(Index(projects: projects))
        let previous: WorkspaceDocument?
        do {
            previous = try workspace.readResearchArtifact(path: Self.indexName, maxBytes: Self.indexLimit)
        } catch WorkspaceError.notFound {
            previous = nil
        }
        let previousBytes = previous?.bytes ?? 0
        let occupied = try usedBytes() - previousBytes
        let withinQuota = occupied >= 0 && occupied <= byteLimit && data.count <= byteLimit - occupied
        let checkpointUpdate = maintenance && previous != nil && data.count <= previousBytes + Self.metadataAllowance
        guard data.count <= Self.indexLimit, withinQuota || checkpointUpdate else { throw ResearchArchiveError.capacity }
        try requireDisk(forWriting: data.count, maintenance: checkpointUpdate)
        try workspace.saveResearchIndex(String(decoding: data, as: UTF8.self), previousSHA256: previous?.sha256)
    }

    func search(_ query: String, in projects: [ResearchProject], category: ResearchCategory? = nil) -> [ResearchProject] {
        let words = query.prefix(256).split(whereSeparator: \.isWhitespace).prefix(12).map(String.init)
        return projects.filter { project in
            let assets = project.assets.filter { category == nil || $0.category == category }
            guard category == nil || !assets.isEmpty else { return false }
            let fields = [project.title, project.question, project.reason, project.displayID] +
                assets.flatMap { [$0.title, $0.text, $0.source ?? "", $0.path ?? ""] }
            return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func usedBytes() throws -> Int {
        var directories = [""]
        var visited = 0
        var bytes = 0
        while let directory = directories.popLast() {
            visited += 1
            guard visited <= Self.entryLimit * 8 else { throw ResearchArchiveError.capacity }
            let entries = try workspace.listResearchArtifacts(path: directory, limit: Self.entryLimit)
            for entry in entries {
                if entry.kind == .directory {
                    directories.append(entry.path)
                } else {
                    let (total, overflow) = bytes.addingReportingOverflow(entry.bytes)
                    guard !overflow else { throw ResearchArchiveError.capacity }
                    bytes = total
                }
            }
        }
        return bytes
    }

    func requireDisk(forWriting added: Int, maintenance: Bool = false) throws {
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: root.path)
        let reserve = maintenance ? 64 * 1_024 * 1_024 : ResearchResources.minimumDiskMB * 1_024 * 1_024
        guard let free = (attributes[.systemFreeSize] as? NSNumber)?.int64Value,
              free >= Int64(added) + Int64(reserve) else { throw ResearchArchiveError.capacity }
    }

    func writeArtifact(projectID: UUID, name: String, text: String,
                       byteLimit: Int = Self.defaultByteLimit) throws -> ResearchArchivedFile {
        try prepare()
        let base = Self.projectDirectory(projectID)
        let path = base + "/" + name
        try workspace.validatePath(path)
        let alreadyStored = try existingArtifact(path)
        if let alreadyStored {
            guard alreadyStored.text == text else { throw ResearchArchiveError.changedArtifact }
            return .init(alreadyStored)
        }
        let occupied = try usedBytes()
        guard occupied <= byteLimit, text.utf8.count <= byteLimit - occupied else { throw ResearchArchiveError.capacity }
        try requireDisk(forWriting: text.utf8.count)
        for directory in Self.parentDirectories(of: path) {
            do {
                _ = try workspace.createDirectory(path: directory)
            } catch WorkspaceError.exists {
                _ = try workspace.list(path: directory)
            }
        }
        return try .init(workspace.createResearchArtifact(path: path, text: text))
    }

    func artifactURL(_ asset: ResearchAsset, in project: ResearchProject) throws -> URL {
        let file = try verifiedArtifact(asset, in: project)
        return root.appendingPathComponent(file.path)
    }

    func artifactText(_ asset: ResearchAsset, in project: ResearchProject) throws -> String {
        try verifiedArtifact(asset, in: project).text
    }

    /// Exports a fresh directory of portable JSON plus the original and generated assets.
    func export(_ project: ResearchProject, into directory: URL) throws -> URL {
        try validate([project])
        var documents: [String: WorkspaceDocument] = [:]
        for asset in project.assets {
            if asset.path != nil {
                let document = try verifiedArtifact(asset, in: project)
                documents[document.path] = document
            }
            for attachment in asset.attachments ?? [] {
                documents[attachment.path] = try verify(path: attachment.path, sha256: attachment.sha256,
                                                        projectID: project.id)
            }
        }
        let destination = directory.appendingPathComponent("YURA-Research-" + project.id.uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(project).write(to: destination.appendingPathComponent("research.json"),
                                         options: .withoutOverwriting)
        let copy = WorkspaceTools(root: destination)
        let folders = Set(documents.keys.flatMap(Self.parentDirectories)).sorted { $0.count < $1.count }
        for folder in folders { _ = try copy.createDirectory(path: folder) }
        for document in documents.values.sorted(by: { $0.path < $1.path }) {
            let saved = try copy.createResearchArtifact(path: document.path, text: document.text)
            guard saved.sha256 == document.sha256 else { throw ResearchArchiveError.changedArtifact }
        }
        return destination
    }

    private static func projectDirectory(_ id: UUID) -> String { id.uuidString.lowercased() }

    private static func parentDirectories(of path: String) -> [String] {
        let components = path.components(separatedBy: "/").dropLast()
        return components.indices.map { components.prefix(through: $0).joined(separator: "/") }
    }

    private func existingArtifact(_ path: String) throws -> WorkspaceDocument? {
        do {
            return try workspace.readResearchArtifact(path: path)
        } catch WorkspaceError.notFound {
            return nil
        }
    }

    private func verifiedArtifact(_ asset: ResearchAsset, in project: ResearchProject) throws -> WorkspaceDocument {
        guard project.assets.contains(asset), let path = asset.path, let hash = asset.sha256 else {
            throw ResearchArchiveError.invalidArtifact
        }
        return try verify(path: path, sha256: hash, projectID: project.id)
    }

    private func verify(path: String, sha256: String, projectID: UUID) throws -> WorkspaceDocument {
        guard path.hasPrefix(Self.projectDirectory(projectID) + "/") else { throw ResearchArchiveError.invalidArtifact }
        let document = try workspace.readResearchArtifact(path: path)
        guard document.sha256 == sha256 else { throw ResearchArchiveError.changedArtifact }
        return document
    }

    private func validate(_ projects: [ResearchProject]) throws {
        guard projects.count <= Self.projectLimit,
              Set(projects.map(\.id)).count == projects.count else { throw ResearchArchiveError.invalidIndex }
        var assetIDs = Set<UUID>()
        for project in projects {
            guard !project.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  project.title.utf8.count <= 1_024, project.question.utf8.count <= 16_384,
                  project.reason.utf8.count <= 16_384, project.assets.count <= 256 else { throw ResearchArchiveError.invalidIndex }
            for asset in project.assets {
                guard assetIDs.insert(asset.id).inserted, !asset.title.isEmpty, asset.title.utf8.count <= 1_024,
                      asset.text.utf8.count <= 64 * 1024, asset.relatedIDs.count <= 64,
                      (asset.attachments?.count ?? 0) <= 32 else { throw ResearchArchiveError.invalidIndex }
                switch (asset.path, asset.sha256) {
                case (nil, nil): break
                case (let path?, let hash?): try validate(path: path, hash: hash, projectID: project.id)
                default: throw ResearchArchiveError.invalidIndex
                }
                for file in asset.attachments ?? [] {
                    try validate(path: file.path, hash: file.sha256, projectID: project.id)
                }
            }
        }
    }

    private func validate(path: String, hash: String, projectID: UUID) throws {
        guard path.hasPrefix(Self.projectDirectory(projectID) + "/"), hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw ResearchArchiveError.invalidArtifact
        }
        try workspace.validatePath(path)
    }
}

extension ResearchArchive {
    private struct ImportedFile: Encodable {
        let sourcePath: String
        let archivePath: String
        let sha256: String
        let bytes: Int
    }

    func importResearch001(into projects: [ResearchProject], byteLimit: Int = Self.defaultByteLimit) throws -> [ResearchProject] {
        guard !projects.contains(where: { $0.id == Self.research001ID }), let importWorkspace else { return projects }
        let source = WorkspaceTools(root: importWorkspace)
        let reportName = "自由研究01-くしゃくしゃの紙の力学的記憶-文献検索前.md"
        let recordName = "研究記録.md"
        let workNames = [
            "折り跡/index.html", "折り跡/README.md", "折り跡/app.js", "折り跡/material.js",
            "折り跡/paper.js", "折り跡/paper-audio.js", "折り跡/style.css", "折り跡/tests/material.test.cjs"
        ]
        let originalNames = [reportName, recordName] + workNames
        let documents: [WorkspaceDocument]
        do {
            documents = try originalNames.map { try source.readResearchArtifact(path: $0) }
        } catch WorkspaceError.notFound {
            throw ResearchArchiveError.missingSource
        }
        let report = documents[0].text
        let record = documents[1].text
        let fence = String(repeating: Character(UnicodeScalar(96)), count: 3)
        guard let codeStart = report.range(of: fence + "python\n"),
              let codeEnd = report.range(of: "\n" + fence, range: codeStart.upperBound..<report.endIndex),
              let experiment = Self.section("## 5. ", to: "### 再現コード", in: report),
              let questions = Self.section("## 4. ", to: "## 5. ", in: report),
              let philosophy = Self.section("## これからのテーマ選びと試作", to: "## 2026年", in: record),
              let feedbackLine = record.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("> ") }) else {
            throw ResearchArchiveError.missingSource
        }

        let id = Self.research001ID
        var files: [String: ResearchArchivedFile] = [:]
        for document in documents {
            let saved = try writeArtifact(projectID: id, name: document.path, text: document.text, byteLimit: byteLimit)
            guard saved.sha256 == document.sha256, saved.bytes == document.bytes else { throw ResearchArchiveError.changedArtifact }
            files[document.path] = saved
        }
        let reproduction = try writeArtifact(projectID: id, name: "reproduce.py",
                                             text: String(report[codeStart.upperBound..<codeEnd.lowerBound]) + "\n",
                                             byteLimit: byteLimit)
        let results = try writeArtifact(projectID: id, name: "experiment-results.md", text: experiment + "\n",
                                        byteLimit: byteLimit)
        let originals = originalNames.compactMap { name -> ImportedFile? in
            guard let entry = files[name] else { return nil }
            return .init(sourcePath: name, archivePath: entry.path, sha256: entry.sha256, bytes: entry.bytes)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let manifestText = String(decoding: try encoder.encode(originals), as: UTF8.self)
        let manifest = try writeArtifact(projectID: id, name: "originals-manifest.json", text: manifestText,
                                         byteLimit: byteLimit)

        guard let reportFile = files[reportName], let recordFile = files[recordName],
              let work = files["折り跡/index.html"], let model = files["折り跡/material.js"] else {
            throw ResearchArchiveError.missingSource
        }

        var overview = Self.importedAsset(.research, title: "力学的記憶の研究レポート", text: report,
                                          file: reportFile, source: reportName, evidence: .original)
        let literature = ResearchAsset(category: .literature, title: "文献調査前の状態",
                                       text: "元の自由研究は論文検索の承認待ちで、抄録・全文は取得していない。理想化した履歴モデルの観測結果と、現実の紙に関する仮説を区別する。",
                                       relatedIDs: [overview.id], source: reportName, evidence: .unverified)
        let hypothesis = ResearchAsset(category: .hypothesis, title: "折り返しの履歴が応答に残る条件",
                                       text: "実物の紙で測定すべき仮説。折れの干渉、紙の劣化、待ち時間や湿度によって、理想ヒステロンのような挙動が崩れる可能性がある。",
                                       relatedIDs: [overview.id, literature.id], source: reportName, evidence: .hypothesis)
        let simulation = Self.importedAsset(.simulation, title: "三つの独立ヒステロン",
                                            text: "独立な二状態素子を三つ使う。無次元入力0〜100、切替境界20/60、40/50、60/90。確率を使わない決定論的なモデル。紙の繊維や折れ同士の相互作用は含まない。",
                                            file: model, source: "折り跡/material.js", evidence: .model, relatedIDs: [hypothesis.id])
        let run = Self.importedAsset(.experiment, title: "入力46で一致する二つの履歴",
                                    text: experiment, file: reproduction, source: reportName,
                                    evidence: .model, relatedIDs: [simulation.id], attachments: [results])
        let artwork = Self.importedAsset(.works, title: "折り跡",
                                        text: "紙の感触と静けさを残した対話作品。Chromeで描画単体を、WebKitで合成音の波形を確認。完成ページの操作は模擬入力で確認し、完成ページ全体の実ブラウザ操作・Safari実機表示・音の聴感は未検証。紙の形、光、音は作品上の表現。",
                                        file: work, source: "折り跡/README.md", evidence: .creation,
                                        relatedIDs: [simulation.id, run.id],
                                        attachments: workNames.filter { $0 != "折り跡/index.html" }.compactMap { files[$0] })
        let feedback = Self.importedAsset(.feedback, title: "『折り跡』に触れた感想",
                                         text: String(feedbackLine.dropFirst(2)), file: recordFile,
                                         source: recordName, evidence: .feedback, relatedIDs: [artwork.id])
        let inquiry = ResearchAsset(category: .questions, title: "実物の紙で未確認の問い", text: questions,
                                    relatedIDs: [hypothesis.id, run.id, artwork.id], source: reportName, evidence: .unverified)
        let connections = ResearchAsset(category: .connections, title: "履歴・状態変化・情報の読み出し",
                                        text: "観察の仕方そのものが状態を変える、という共通点から別の現象との比較を始められる。物理的な結合を確認したものではなく、異分野の制作に再利用するための着想。",
                                        relatedIDs: [artwork.id, simulation.id, inquiry.id, feedback.id], evidence: .creation)
        let notes = ResearchAsset(category: .research, title: "今後のテーマ選びと試作方針", text: philosophy,
                                  relatedIDs: [feedback.id, connections.id], source: recordName, evidence: .original)
        let provenance = Self.importedAsset(.research, title: "原資料ハッシュ一覧",
                                           text: "原資料とコピーのSHA-256を照合した。実験コードと結果の抜粋はレポートから別ファイルとして抽出。",
                                           file: manifest, evidence: .original, relatedIDs: [overview.id, artwork.id, feedback.id])
        overview.relatedIDs = [literature.id, hypothesis.id, run.id, artwork.id, inquiry.id, provenance.id]
        let importedAt = ISO8601DateFormatter().date(from: "2026-12-05T15:55:00+09:00") ?? Date()
        let project = ResearchProject(id: id, title: "くしゃくしゃの紙は、どこまで押されたかを覚えているか",
                                      question: "同じ押し加減でも、押し方の履歴から次の応答を区別できるか。",
                                      reason: "操作する行為が、読み出そうとした痕跡そのものを書き換える現象を、モデルと作品で確かめる。",
                                      stage: .completed, createdAt: importedAt, updatedAt: Date(),
                                      assets: [overview, literature, hypothesis, run, simulation, artwork, inquiry, feedback,
                                               connections, notes, provenance])
        return projects + [project]
    }

    private static func importedAsset(_ category: ResearchCategory, title: String, text: String,
                                      file: ResearchArchivedFile, source: String? = nil, evidence: ResearchEvidence,
                                      relatedIDs: [UUID] = [], attachments: [ResearchArchivedFile]? = nil) -> ResearchAsset {
        ResearchAsset(category: category, title: title, text: text, path: file.path, relatedIDs: relatedIDs,
                      sha256: file.sha256, source: source, evidence: evidence, attachments: attachments)
    }

    private static func section(_ start: String, to end: String, in text: String) -> String? {
        guard let beginning = text.range(of: "\n" + start),
              let headingEnd = text[beginning.upperBound...].firstIndex(of: "\n"),
              let ending = text.range(of: "\n" + end, range: headingEnd..<text.endIndex) else { return nil }
        return text[headingEnd..<ending.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
