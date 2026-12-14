import CryptoKit
import Foundation

struct StudioDesign: Codable, Sendable {
    struct Field: Codable, Sendable {
        let id: String
        let initial: String
        let advance: String
    }

    struct Parameter: Codable, Sendable {
        let id: String
        let label: String
        let min: Double
        let max: Double
        let value: Double
    }

    struct Comparison: Codable, Sendable {
        enum Prediction: String, Codable, Sendable {
            case meanHigher, meanLower, varianceHigher, varianceLower, spatialChange
        }

        let parameter: String
        let value: Double
        let prediction: Prediction
    }

    let title: String
    let question: String
    let hypothesis: String
    let model: String
    let units: String
    let assumptions: String
    let limits: String
    let nextQuestion: String
    let workTitle: String
    let artDirection: String
    var relatedIDs: [String]? = nil
    let grid: Int
    let steps: Int
    let seed: UInt32
    var fields: [Field]
    let parameters: [Parameter]
    let comparison: Comparison
    let observe: String
}

enum StudioFault: LocalizedError {
    case invalid, formula, budget, unstable, timeout

    var errorDescription: String? {
        switch self {
        case .invalid: "実験の設計に不足または範囲外の値があります。"
        case .formula: "数式に未対応の構文、名前、または引数があります。"
        case .budget: "実験の演算量が上限を超えています。格子、反復数または数式を短くしてください。"
        case .unstable: "計算が有限な範囲を外れました。式、刻み幅、初期条件を確認してください。"
        case .timeout: "数値実験が実行時間の上限に達しました。"
        }
    }
}

private struct StudioDesignIssue: LocalizedError {
    let errorDescription: String?
}

struct StudioReport: Codable, Sendable {
    struct Metrics: Codable, Equatable, Sendable {
        let mean: Double
        let variance: Double
        let min: Double
        let max: Double
    }

    struct Run: Codable, Sendable {
        let initial: Metrics
        let final: Metrics
        let finalStateHash: String
    }

    let observe: String
    let seed: UInt32
    let grid: Int
    let steps: Int
    let baseline: Run
    let repeated: Run
    let control: Run
    let comparisonParameter: String
    let baselineValue: Double
    let comparisonValue: Double
    let rootMeanSquareChange: Double
    let comparisonPrediction: StudioDesign.Comparison.Prediction
    let reproducible: Bool
    let predictionAgrees: Bool
    let maximumEvaluationCost: Int
    let elapsedMilliseconds: Int

    var markdown: String {
        let number = { (value: Double) in String(format: "%.7g", value) }
        return """
        ## 数値実験と検証

        周期境界の \(grid)×\(grid) 格子、同期更新 \(steps) 回、乱数シード \(seed)、観測場 `\(observe)`。
        各条件は独立に初期化した。比較条件では `\(comparisonParameter)` だけを \(number(baselineValue)) から \(number(comparisonValue)) に変更した。

        | 条件 | 初期平均 | 最終平均 | 最終分散 | 最小値 | 最大値 |
        | --- | ---: | ---: | ---: | ---: | ---: |
        | 基準 | \(number(baseline.initial.mean)) | \(number(baseline.final.mean)) | \(number(baseline.final.variance)) | \(number(baseline.final.min)) | \(number(baseline.final.max)) |
        | 基準の再実行 | \(number(repeated.initial.mean)) | \(number(repeated.final.mean)) | \(number(repeated.final.variance)) | \(number(repeated.final.min)) | \(number(repeated.final.max)) |
        | 比較 | \(number(control.initial.mean)) | \(number(control.final.mean)) | \(number(control.final.variance)) | \(number(control.final.min)) | \(number(control.final.max)) |

        - 同一条件の全状態ビット照合 \(reproducible ? "一致" : "不一致")
        - 基準と比較の観測場の二乗平均平方根差 \(number(rootMeanSquareChange))
        - モデルが指定した数値上の予測 \(comparisonPrediction.rawValue) → \(predictionAgrees ? "一致" : "不一致")
        - 実測時間 \(elapsedMilliseconds) ms。1試行あたりの演算重み \(maximumEvaluationCost)。

        これらの指標は保存したモデルと指定条件での結果。現実の現象や理論の妥当性、作品の面白さには別途検証が必要。
        """
    }
}

enum SimulationStudio {
    static var schema: Data? {
        func object(_ properties: [String: Any]) -> [String: Any] {
            ["type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false]
        }
        func array(_ items: [String: Any], _ min: Int, _ max: Int) -> [String: Any] {
            ["type": "array", "items": items, "minItems": min, "maxItems": max]
        }
        let string = ["type": "string"]
        let identifier = ["type": "string", "pattern": "^[a-z][a-z0-9_]{0,9}$"]
        let field: [String: Any] = ["type": "string", "enum": ["a", "b", "c"]]
        let number = ["type": "number"]
        let metadata = ["title", "question", "hypothesis", "model", "units", "assumptions", "limits",
                        "nextQuestion", "workTitle", "artDirection"]
        let nonempty: [String: Any] = ["type": "string", "minLength": 1]
        var properties = Dictionary(uniqueKeysWithValues: metadata.map { ($0, nonempty as Any) })
        properties["relatedIDs"] = array(string, 0, 8)
        properties["grid"] = ["type": "integer", "minimum": 12, "maximum": 40]
        properties["steps"] = ["type": "integer", "minimum": 1, "maximum": 120]
        properties["seed"] = ["type": "integer", "minimum": 0, "maximum": 4_294_967_295]
        properties["fields"] = array(object(["id": field, "initial": string, "advance": string]), 1, 3)
        properties["parameters"] = array(object(["id": identifier, "label": string, "min": number, "max": number, "value": number]), 1, 4)
        properties["comparison"] = object(["parameter": identifier, "value": number,
            "prediction": ["type": "string", "enum": ["meanHigher", "meanLower", "varianceHigher", "varianceLower", "spatialChange"]]])
        properties["observe"] = field
        return try? JSONSerialization.data(withJSONObject: object(properties), options: .sortedKeys)
    }

    static let instruction = """
    既存のプリセットから選ばず、状態の更新式を自分で設計する。未知の反応を手で触れて調べたくなる問いを一つ。
    JSONオブジェクト一個を返す。以下の項目を含めてください。
    title, question, hypothesis, model, units, assumptions, limits, nextQuestion, workTitle, artDirection は各短い日本語文字列。
    relatedIDs は渡された過去研究のIDの配列（関連がなければ空）。確認していない出典や実験結果は書かない。
    grid は12〜40の整数（迷ったら24）、steps は1〜120の整数（迷ったら32）、seed は0〜4294967295の整数。
    fields は1〜3個の { "id":"a", "initial":"計算式", "advance":"計算式" } の形式。最初のIDは必ず a、追加する場合は b、c の順。
    parameters は1〜4個の { "id":"rate", "label":"係数", "min":0, "max":0.2, "value":0.1 } の形式。idと数値は研究に合わせる。
    comparison は { "parameter":"rate", "value":0.18, "prediction":"varianceLower" } の形式。valueはパラメータ許容範囲内で基準と異なる値。変えたパラメーターは更新式で使う。
    prediction は meanHigher, meanLower, varianceHigher, varianceLower, spatialChange のいずれか（比較条件が基準条件に対してどうなるか）。
    observe は描画・測定するfieldのid。全idは小文字英字で始まる10文字以内、英小文字・数字・_のみ。
    フィールドIDは a, b, c のような短い名前を推奨。式とobserveの中も宣言した名前と完全に同じ綴りにする。パラメーターは式で実際に使う。
    式は一つの数値式のみ。初期式で使える名前はパラメータ、-1〜1の格子座標x,y、更新回t（初期は0）、pi、rand()。
    更新式では前ステップの各field名、left(a), right(a), up(a), down(a), lap(a)も使える。lap(a)は4近傍の和から中心の4倍を引いた値。
    利用可能な演算子は + - * / % < > <= >= == != と括弧。関数は abs, sin, cos, tanh, exp, log, sqrt, floor, min, max, pow, clamp(x,min,max), choose(condition,yes,no)。
    chooseは両方の枝を計算する。小数は0.001の形で書き、指数表記、配列、変数宣言、文、ループ、外部関数、任意のJavaScriptは使用しない。
    格子境界は周期的、更新は全場同期。同じシードで同じ初期化を行う。実行前に数式が有限で適度な値に留まるか確認すること。
    artDirectionに作品で関係が見える触り方と、モデルと表現の違いを書く。ドラッグでは観測する場の値か、対照条件のパラメーターを局所的に変えられる。別の操作が実装済みと書かない。
    """

    static func decode(_ response: String) throws -> StudioDesign {
        guard response.utf8.count <= 28_000 else { throw StudioFault.budget }
        let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        let json: String
        if text.hasPrefix("```"), text.hasSuffix("```"), let newline = text.firstIndex(of: "\n") {
            json = String(text[text.index(after: newline)..<text.index(text.endIndex, offsetBy: -3)])
        } else {
            json = text
        }
        var design = try JSONDecoder().decode(StudioDesign.self, from: Data(json.utf8))
        design.fields = design.fields.map { field in
            .init(id: field.id, initial: expression(field.initial, assigning: field.id),
                  advance: expression(field.advance, assigning: field.id))
        }
        do {
            _ = try StudioMachine(design)
        } catch StudioFault.formula {
            if design.fields.contains(where: { $0.advance.contains("?") || $0.initial.contains("?") }) {
                throw StudioDesignIssue(errorDescription: "三項演算子は使えません。式の条件選択は choose(条件, 成立時の値, 不成立時の値) と書いてください。")
            }
            let fields = design.fields.map(\.id).joined(separator: "、")
            let parameters = design.parameters.map(\.id).joined(separator: "、")
            throw StudioDesignIssue(errorDescription: "数式の構文と名前を見直してください。定義済みの場は「\(fields)」、パラメーターは「\(parameters)」。更新式の場名とlapなどの引数を宣言に合わせ、初期式では場を参照しないでください。")
        }
        return design
    }

    /// Old designs stay readable for verification. New experiments must at least
    /// have a dependency path from the varied input to a measured value.
    static func decodeProposal(_ response: String) throws -> StudioDesign {
        let design = try decode(response)
        if let issue = try StudioMachine(design).comparisonIssue {
            throw StudioDesignIssue(errorDescription: issue)
        }
        return design
    }

    /// A model may prefix its proposed expression with the field label. Only strip that label;
    /// the remaining expression must still pass the numerical grammar and has no assignment operation.
    private static func expression(_ raw: String, assigning field: String) -> String {
        let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespacesAndNewlines) == field else { return raw }
        let expression = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return expression.hasPrefix("=") ? raw : expression
    }

    static func run(_ design: StudioDesign) throws -> StudioReport {
        let machine = try StudioMachine(design)
        let clock = ContinuousClock()
        let started = clock.now
        let deadline = started.advanced(by: .seconds(5))
        let quantities = design.parameters.map(\.value)
        let (baseline, state) = try machine.run(quantities, deadline: deadline)
        let (repeated, _) = try machine.run(quantities, deadline: deadline)
        var compared = quantities
        compared[machine.comparison] = design.comparison.value
        let (control, other) = try machine.run(compared, deadline: deadline)
        let difference = zip(state, other).reduce(0.0) { total, cells in
            let delta = cells.0 - cells.1
            return total + delta * delta
        }
        let rmse = sqrt(difference / Double(state.count))
        let tolerance = 1e-9
        let prediction: Bool
        switch design.comparison.prediction {
        case .meanHigher: prediction = control.final.mean - baseline.final.mean > tolerance
        case .meanLower: prediction = baseline.final.mean - control.final.mean > tolerance
        case .varianceHigher: prediction = control.final.variance - baseline.final.variance > tolerance
        case .varianceLower: prediction = baseline.final.variance - control.final.variance > tolerance
        case .spatialChange: prediction = rmse > tolerance
        }
        let duration = clock.now - started
        return .init(observe: design.observe, seed: design.seed, grid: design.grid, steps: design.steps,
                     baseline: baseline, repeated: repeated, control: control, comparisonParameter: design.comparison.parameter,
                     baselineValue: quantities[machine.comparison], comparisonValue: design.comparison.value,
                     rootMeanSquareChange: rmse, comparisonPrediction: design.comparison.prediction,
                     reproducible: baseline.finalStateHash == repeated.finalStateHash,
                     predictionAgrees: prediction, maximumEvaluationCost: machine.cost,
                     elapsedMilliseconds: Int(duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000))
    }
}

struct StudioMachine {
    let design: StudioDesign
    let initial: [StudioFormula]
    let advance: [StudioFormula]
    let observe: Int
    let comparison: Int

    /// Inspect compiled expressions. A path is necessary but never proves
    /// measurable impact (e.g. multiplying a parameter by zero).
    var comparisonIssue: String? {
        func readsParameter(_ formula: StudioFormula) -> Bool {
            formula.instructions.contains {
                if case .parameter(let index) = $0 { return index == comparison }
                return false
            }
        }
        let direct = advance.map(readsParameter)
        let ancestors = advance.map { formula in
            formula.instructions.compactMap { instruction -> Int? in
                if case .sample(let index, _) = instruction { return index }
                return nil
            }
        }
        var affected = initial.map(readsParameter)
        for _ in 0..<design.steps {
            affected = advance.indices.map { field in
                direct[field] || ancestors[field].contains { affected[$0] }
            }
        }
        guard !affected[observe] else { return nil }
        let identity = advance[observe].instructions
        let detail: String
        if identity.count == 1, case .sample(let index, .center) = identity[0], index == observe {
            detail = "観測場の更新式は自分の値をそのまま返します。"
        } else { detail = "" }
        return "比較係数「\(design.comparison.parameter)」が指定時点の観測場「\(design.observe)」に届きません。\(detail)説明文だけでなく、fields の initial または advance に比較係数を使い、観測場につなげてください。"
    }

    var cost: Int {
        let cells = design.grid * design.grid
        return cells * (initial.reduce(0) { $0 + $1.cost } + design.steps * advance.reduce(0) { $0 + $1.cost })
    }

    init(_ design: StudioDesign) throws {
        let text = [design.title, design.question, design.hypothesis, design.model, design.units, design.assumptions,
                    design.limits, design.nextQuestion, design.workTitle, design.artDirection]
        let labels = ["title", "question", "hypothesis", "model", "units", "assumptions", "limits", "nextQuestion", "workTitle", "artDirection"]
        if let i = text.firstIndex(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw StudioDesignIssue(errorDescription: "\(labels[i]) が空です。すべての説明を記入してください。無次元量の単位は「無次元」としてください。")
        }
        let reserved = Set(StudioFormula.Math.allCases.map(\.rawValue) + ["x", "y", "t", "pi", "rand", "left", "right", "up", "down", "lap"])
        let parameters = design.parameters.map(\.id)
        let fields = design.fields.map(\.id)
        let identifiers = parameters + fields
        guard design.title.utf8.count <= 1_024,
              text.allSatisfy({ 1...2400 ~= $0.utf8.count && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              12...40 ~= design.grid, 1...120 ~= design.steps,
              1...3 ~= fields.count, 1...4 ~= parameters.count,
              (design.relatedIDs?.count ?? 0) <= 8, design.relatedIDs?.allSatisfy({ $0.utf8.count <= 80 }) ?? true else {
            throw StudioFault.invalid
        }
        if let name = identifiers.first(where: { !Self.validName($0) || reserved.contains($0) }) {
            throw StudioDesignIssue(errorDescription: "ID「\(String(name.prefix(20)))」を見直してください。英小文字で始まる10文字以内の名前を使い、関数名・座標名は避けてください。")
        }
        guard Set(identifiers).count == identifiers.count,
              let observe = fields.firstIndex(of: design.observe),
              let comparison = parameters.firstIndex(of: design.comparison.parameter) else {
            throw StudioDesignIssue(errorDescription: "IDは重複させず、observeには定義済みの場、comparison.parameterには定義済みのパラメーターを指定してください。")
        }
        guard design.parameters.allSatisfy({ parameter in
            1...160 ~= parameter.label.utf8.count && (-1e6...1e6).contains(parameter.min) && (-1e6...1e6).contains(parameter.max)
                && parameter.min < parameter.max && (parameter.min...parameter.max).contains(parameter.value)
        }) else { throw StudioFault.invalid }
        let distinct = design.parameters[comparison]
        guard (distinct.min...distinct.max).contains(design.comparison.value),
              abs(distinct.value - design.comparison.value) > 1e-9 else {
            throw StudioDesignIssue(errorDescription: "比較値は \(distinct.min)〜\(distinct.max) の範囲で基準の \(distinct.value) と異なる値にしてください。")
        }
        self.design = design
        self.observe = observe
        self.comparison = comparison
        initial = try design.fields.map { try .init($0.initial, parameters: parameters, fields: []) }
        advance = try design.fields.map { try .init($0.advance, parameters: parameters, fields: fields) }
        guard cost <= 5_000_000, advance.reduce(0, { $0 + $1.cost }) * design.grid * design.grid <= 95_000 else {
            throw StudioFault.budget
        }
    }

    private static func validName(_ text: String) -> Bool {
        guard 1...10 ~= text.utf8.count, let first = text.utf8.first, (97...122).contains(first) else { return false }
        return text.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
    }

    func run(_ quantities: [Double], deadline: ContinuousClock.Instant,
             recordMean: ((Double) -> Void)? = nil) throws -> (StudioReport.Run, [Double]) {
        let n = design.grid
        let cells = n * n
        var state = Array(repeating: Array(repeating: 0.0, count: cells), count: initial.count)
        var next = state
        var seed = design.seed
        var stack = Array(repeating: 0.0, count: 96)
        func pass(_ formulas: [StudioFormula], t: Int) throws {
            try Task.checkCancellation()
            guard ContinuousClock().now < deadline else { throw StudioFault.timeout }
            let denominator = Double(n - 1)
            for i in 0..<cells {
                let x = i % n
                let y = i / n
                let coordinates = StudioFormula.Coordinates(normalizedX: 2 * Double(x) / denominator - 1,
                    normalizedY: 2 * Double(y) / denominator - 1, step: Double(t), i: i, left: y * n + (x + n - 1) % n,
                    right: y * n + (x + 1) % n, up: ((y + n - 1) % n) * n + x, down: ((y + 1) % n) * n + x)
                for field in formulas.indices {
                    next[field][i] = try formulas[field].evaluate(coordinates, parameters: quantities, state: state,
                                                                  seed: &seed, stack: &stack)
                }
            }
            swap(&state, &next)
        }
        try pass(initial, t: 0)
        let starting = Self.metrics(state[observe])
        for t in 0..<design.steps {
            try pass(advance, t: t)
            if let recordMean { recordMean(Self.metrics(state[observe]).mean) }
        }
        var hash = SHA256()
        for field in state {
            for value in field {
                let bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: bits) { hash.update(bufferPointer: $0) }
            }
        }
        let fingerprint = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return (.init(initial: starting, final: Self.metrics(state[observe]), finalStateHash: fingerprint), state[observe])
    }

    private static func metrics(_ cells: [Double]) -> StudioReport.Metrics {
        let count = Double(cells.count)
        let mean = cells.reduce(0, +) / count
        let variance = cells.reduce(0.0) { total, value in total + (value - mean) * (value - mean) } / count
        return .init(mean: mean, variance: variance, min: cells.min() ?? 0, max: cells.max() ?? 0)
    }
}
