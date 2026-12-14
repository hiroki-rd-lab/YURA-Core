import Foundation

@main
@MainActor
enum ScientificLiteratureSmoke {
    enum Failure: Error { case unexpected(String) }
    private static let date = Date(timeIntervalSince1970: 1_777_000_000)

    static func main() async throws {
        try parsingFixtures()
        try reviewFixture()
        guard let root = CommandLine.arguments.dropFirst().first else { throw Failure.unexpected("missing scratch directory") }
        try await approvalFixture(root)
    }

    private static func reviewFixture() throws {
        let design = StudioDesign(title: "Synthetic model", question: "What differs?", hypothesis: "Spatial pattern changes",
                                  model: "Diffusion fixture", units: "unitless", assumptions: "periodic", limits: "finite",
                                  nextQuestion: "What changes early?", workTitle: "Fixture", artDirection: "None",
                                  grid: 12, steps: 8, seed: 10,
                                  fields: [.init(id: "a", initial: "rand()", advance: "a + gain*lap(a)")],
                                  parameters: [.init(id: "gain", label: "gain", min: 0, max: 0.2, value: 0.05)],
                                  comparison: .init(parameter: "gain", value: 0.15, prediction: .varianceLower), observe: "a")
        let baseline = try SimulationStudio.run(design)
        let resultID = UUID(), first = UUID(), second = UUID(), unsupported = UUID(), project = UUID()
        let context = ScientificReviewInput(setup: .init(design), firstResultID: resultID, firstResult: baseline,
            evidence: [
                .init(assetID: first, projectID: project, title: "Synthetic abstract", coverage: .abstract,
                      source: "https://fixture.invalid/a", excerpt: "Synthetic excerpt.", publication: true),
                .init(assetID: second, projectID: project, title: "Synthetic body", coverage: .fullText,
                      source: "https://fixture.invalid/b", excerpt: "Synthetic excerpt.", publication: true),
                .init(assetID: unsupported, projectID: project, title: "Book title", coverage: .metadata,
                      source: "https://fixture.invalid/c", excerpt: "Bibliography only.", publication: true),
            ])
        let choice = ScientificReviewDecision(action: .shortenHorizon, newValue: 2, prediction: .varianceLower,
            interpretation: "Early dynamics", revisedHypothesis: "Variance depends on gain", reason: "Compare early",
            limits: "Numerical model", nextQuestion: "What changes close to the start?", evidenceIDs: [resultID.uuidString],
            sourceComparisons: [
                .init(firstID: first, secondID: second, agreement: "Common", difference: "Different", unresolved: "Open"),
                .init(firstID: first, secondID: unsupported, agreement: "Invalid", difference: "Invalid", unresolved: "Open"),
            ])
        let shortened = try choice.revised(design)
        let citations = try context.verifyCitations(choice)
        try require(shortened?.steps == 2 && shortened?.seed == design.seed && citations == [resultID] &&
                    context.verifiedComparisons(choice).count == 1, "typed review enforces one changed condition and observed evidence scope")
        print("PASS hypothesis review fixture checks sources and a bounded early observation rerun")
    }

    private static func require(_ matched: Bool, _ message: String) throws {
        guard matched else { throw Failure.unexpected(message) }
    }

    private static func parsingFixtures() throws {
        let atom = """
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:arxiv="http://arxiv.org/schemas/atom">
          <entry><id>http://arxiv.org/abs/2501.00001v2</id><title>Fabricated fixture article</title>
          <published>2025-01-10T14:31:00Z</published><author><name>Example Author</name></author>
          <arxiv:doi>10.5000/fixture</arxiv:doi><summary>Only synthetic text.</summary></entry>
        </feed>
        """
        let openAlex = """
        {"results":[{"id":"https://openalex.org/W12345","doi":"https://doi.org/10.5000/FIXTURE","title":"Fabricated fixture article",
        "publication_year":2025,"authorships":[{"author":{"display_name":"Example Author"}}],
        "abstract_inverted_index":{"Only":[0],"synthetic":[1],"text.":[2]},"referenced_works":["https://openalex.org/W99999"]}]}
        """
        let jstage = """
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:jstage="https://www.jstage.jst.go.jp/" xmlns:opensearch="http://a9.com/-/spec/opensearch/1.1/">
          <jstage:result><jstage:status>0</jstage:status></jstage:result><entry><id>https://www.jstage.jst.go.jp/article/fixture/1/2/Fixture/_article/-char/ja</id>
          <jstage:article_title><jstage:ja>試験専用の架空論文</jstage:ja></jstage:article_title>
          <jstage:pubyear>2025</jstage:pubyear></entry>
        </feed>
        """
        let arxiv = try ResearchTools.parseScholarly(Data(atom.utf8), provider: .arxiv, retrievedAt: date)
        let open = try ResearchTools.parseScholarly(Data(openAlex.utf8), provider: .openalex, retrievedAt: date)
        let japanese = try ResearchTools.parseScholarly(Data(jstage.utf8), provider: .jstage, retrievedAt: date)
        try require(arxiv.count == 1 && arxiv[0].year == 2025 && arxiv[0].abstract != nil, "arXiv Atom fields")
        try require(open.count == 1 && open[0].abstract == "Only synthetic text." && open[0].relatedIdentifiers == ["W99999"], "OpenAlex reconstructed abstract and links")
        try require(ResearchSource.deduplicated(arxiv + open).count == 1, "canonical DOI deduplication")
        try require(japanese.first?.title == "試験専用の架空論文" && japanese.first?.abstract == nil, "J-STAGE metadata and Japanese title")
        let outbound = try ResearchTools.relatedURL(openAlexID: "W12345")
        let inbound = try ResearchTools.relatedURL(openAlexID: "W12345", citing: false)
        try require(outbound.host == "api.openalex.org" && outbound != inbound && !outbound.absoluteString.contains("api_key"), "pinned related URLs")

        let xml = """
        <!DOCTYPE article SYSTEM "https://example.invalid/jats.dtd">
        <article xmlns:xlink="http://www.w3.org/1999/xlink"><front><article-meta>
        <article-id pub-id-type="pmc">987654</article-id><title-group><article-title>Test only</article-title></title-group>
        <permissions><license xlink:href="https://creativecommons.org/licenses/by/4.0/"/></permissions>
        </article-meta></front><body><sec><title>Methods</title><p>This synthetic body is distinct from the abstract.</p></sec></body>
        </article>
        """
        let full = try ResearchTools.parseOpenFullText(Data(xml.utf8), pmcid: "PMC987654", retrievedAt: date)
        try require(full.license != nil && full.text.contains("distinct from the abstract"), "licensed JATS body")
        for denied in [xml.replacingOccurrences(of: "/by/", with: "/by-nc/"),
                       xml.replacingOccurrences(of: "987654", with: "111111"),
                       xml.replacingOccurrences(of: #"SYSTEM "https://example.invalid/jats.dtd""#,
                                                with: #"[<!ENTITY fixture "must not be resolved">]"#)] {
            do {
                _ = try ResearchTools.parseOpenFullText(Data(denied.utf8), pmcid: "PMC987654", retrievedAt: date)
                throw Failure.unexpected("unlicensed, foreign or DTD entity input accepted")
            } catch is ResearchTools.Failure {}
        }
        print("PASS arXiv/OpenAlex/J-STAGE fixtures, identifier dedup and license-gated JATS body")
    }

    private static func approvalFixture(_ root: String) async throws {
        let store = ResearchArchive(root: URL(fileURLWithPath: root, isDirectory: true))
        let study = ResearchProject(title: "Synthetic fixture only", stage: .completed)
        try store.save([study])
        var sent: [LiteratureCall] = []
        let doi = "10.5000/fixture"
        let lab = ResearchLab(archive: store, router: EngineRouter([]), preferences: { .init() }, interests: { [] }, canStart: { true },
                              retrieveLiterature: { call in
            sent.append(call)
            let scope = call.provider == .arxiv ? "書誌情報" : "公開抄録の抜粋"
            return [.init(title: "Laboratory fixture", url: URL(string: "https://fixture.invalid/" + call.provider.rawValue)!,
                          retrievedAt: date, text: "Only synthetic text.", provider: call.provider.title, doi: doi,
                          coverage: scope, year: 2025, abstract: call.provider == .openalex ? "Only synthetic text." : nil)]
        })
        lab.load()
        var settings = lab.state.settings
        settings.networkCallsLimit = 1
        lab.configure(settings)
        lab.requestLiterature(projectID: study.id, query: "synthetic topic", providers: [.arxiv, .openalex])
        guard let approval = lab.state.pending else { throw Failure.unexpected("no preview") }
        lab.approve(UUID())
        lab.approve(approval.id)
        try require(lab.state.pending?.id == approval.id && sent.isEmpty && lab.state.usage.networkCalls == 0, "no send without ID or enough quota")
        settings.networkCallsLimit = 2
        lab.configure(settings)
        lab.approve(approval.id)
        for _ in 0..<50 {
            if !lab.isBusy { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        lab.approve(approval.id)
        let citations = try store.load().first?.assets.compactMap(\.citation) ?? []
        try require(sent.count == 2 && sent.map(\.destination) == approval.requests?.map(\.destination), "exact one-time approved URL sequence")
        try require(citations.count == 1 && citations[0].observations.count == 2 && citations[0].coverage == .abstract &&
                    citations[0].relatedResearchID == study.id && lab.state.usage.networkCalls == 2, "merged provenance and restored state")
        print("PASS exact batch preview, wrong ID and budget rejection, single-use tally, coverage upgrade and provenance")
    }
}
