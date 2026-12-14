import Foundation

/// A small expression language for model-authored update rules. There is no object,
/// statement, allocation, property access, recursion, or host call in the grammar.
struct StudioFormula {
    enum Sample: Int {
        case center, left, right, up, down, lap
    }

    enum Math: String, CaseIterable {
        case abs, sin, cos, tanh, exp, log, sqrt, floor, min, max, pow, clamp, choose

        var arity: Int {
            switch self {
            case .abs, .sin, .cos, .tanh, .exp, .log, .sqrt, .floor: 1
            case .min, .max, .pow: 2
            case .clamp, .choose: 3
            }
        }
    }

    enum Operator: String {
        case add = "+", subtract = "-", multiply = "*", divide = "/", remainder = "%"
        case less = "<", greater = ">", lessEqual = "<=", greaterEqual = ">=", equal = "==", notEqual = "!="

        var precedence: Int {
            switch self {
            case .less, .greater, .lessEqual, .greaterEqual, .equal, .notEqual: 1
            case .add, .subtract: 2
            case .multiply, .divide, .remainder: 3
            }
        }
    }

    enum Instruction {
        case number(Double), coordinate(Int), parameter(Int), sample(Int, Sample), random
        case negate, infixOp(Operator), math(Math)

        var cost: Int {
            switch self {
            case .sample(_, .lap): 5
            case .math, .random: 3
            default: 1
            }
        }

        var encoded: [Any] {
            switch self {
            case .number(let value): [0, value]
            case .coordinate(let coordinate): [1, coordinate]
            case .parameter(let index): [2, index]
            case .sample(let field, let sample): [3, field, sample.rawValue]
            case .random: [4]
            case .negate: [5]
            case .infixOp(let op): [6, op.rawValue]
            case .math(let function): [7, function.rawValue, function.arity]
            }
        }
    }

    struct Coordinates {
        let normalizedX: Double
        let normalizedY: Double
        let step: Double
        let i: Int
        let left: Int
        let right: Int
        let up: Int
        let down: Int
    }

    let instructions: [Instruction]
    var cost: Int { instructions.reduce(0) { $0 + $1.cost } }

    init(_ text: String, parameters: [String], fields: [String]) throws {
        var parser = try Parser(text, parameters: parameters, fields: fields)
        try parser.expression()
        guard parser.token == nil, !parser.instructions.isEmpty else { throw StudioFault.formula }
        instructions = parser.instructions
    }

    func evaluate(_ coordinates: Coordinates, parameters: [Double], state: [[Double]], seed: inout UInt32,
                  stack: inout [Double]) throws -> Double {
        var top = 0
        for instruction in instructions {
            let value: Double
            switch instruction {
            case .number(let literal): value = literal
            case .coordinate(let coordinate):
                switch coordinate {
                case 0: value = coordinates.normalizedX
                case 1: value = coordinates.normalizedY
                default: value = coordinates.step
                }
            case .parameter(let index): value = parameters[index]
            case .sample(let field, let sample):
                let cells = state[field]
                switch sample {
                case .center: value = cells[coordinates.i]
                case .left: value = cells[coordinates.left]
                case .right: value = cells[coordinates.right]
                case .up: value = cells[coordinates.up]
                case .down: value = cells[coordinates.down]
                case .lap:
                    value = cells[coordinates.left] + cells[coordinates.right] + cells[coordinates.up]
                        + cells[coordinates.down] - 4 * cells[coordinates.i]
                }
            case .random:
                seed = seed &* 1_664_525 &+ 1_013_904_223
                value = Double(seed) / 4_294_967_296
            case .negate:
                top -= 1
                value = -stack[top]
            case .infixOp(let op):
                top -= 2
                value = Self.apply(op, stack[top], stack[top + 1])
            case .math(let function):
                top -= function.arity
                let b = function.arity >= 2 ? stack[top + 1] : 0
                let c = function.arity == 3 ? stack[top + 2] : 0
                value = Self.apply(function, stack[top], b, c)
            }
            guard value.isFinite, abs(value) <= 1e9 else { throw StudioFault.unstable }
            stack[top] = value
            top += 1
        }
        return stack[0]
    }

    private static func apply(_ op: Operator, _ a: Double, _ b: Double) -> Double {
        switch op {
        case .add: a + b
        case .subtract: a - b
        case .multiply: a * b
        case .divide: a / b
        case .remainder: a.truncatingRemainder(dividingBy: b)
        case .less: a < b ? 1 : 0
        case .greater: a > b ? 1 : 0
        case .lessEqual: a <= b ? 1 : 0
        case .greaterEqual: a >= b ? 1 : 0
        case .equal: a == b ? 1 : 0
        case .notEqual: a != b ? 1 : 0
        }
    }

    private static func apply(_ fn: Math, _ a: Double, _ b: Double, _ c: Double) -> Double {
        switch fn {
        case .abs: abs(a)
        case .sin: sin(a)
        case .cos: cos(a)
        case .tanh: tanh(a)
        case .exp: exp(a)
        case .log: log(a)
        case .sqrt: sqrt(a)
        case .floor: floor(a)
        case .min: min(a, b)
        case .max: max(a, b)
        case .pow: pow(a, b)
        case .clamp: min(max(a, b), c)
        case .choose: a != 0 ? b : c
        }
    }

    private enum Token: Equatable {
        case number(Double), identifier(String), op(Operator), open, close, comma
    }

    private struct Parser {
        private let tokens: [Token]
        private let parameters: [String]
        private let fields: [String]
        private var position = 0
        var instructions: [Instruction] = []
        var token: Token? { position < tokens.count ? tokens[position] : nil }

        init(_ text: String, parameters: [String], fields: [String]) throws {
            tokens = try Self.tokenize(text)
            self.parameters = parameters
            self.fields = fields
        }

        mutating func expression(precedence: Int = 1, depth: Int = 0) throws {
            guard depth < 18, let token else { throw StudioFault.formula }
            position += 1
            switch token {
            case .number(let value): instructions.append(.number(value))
            case .identifier(let name): try identifier(name, depth: depth)
            case .op(.subtract):
                try expression(precedence: 4, depth: depth + 1)
                instructions.append(.negate)
            case .open:
                try expression(depth: depth + 1)
                try consume(.close)
            default: throw StudioFault.formula
            }
            while case .op(let op) = self.token, op.precedence >= precedence {
                position += 1
                try expression(precedence: op.precedence + 1, depth: depth + 1)
                instructions.append(.infixOp(op))
            }
            guard instructions.count <= 96 else { throw StudioFault.budget }
        }

        private mutating func identifier(_ name: String, depth: Int) throws {
            guard token == .open else {
                if let coordinate = ["x", "y", "t"].firstIndex(of: name) {
                    instructions.append(.coordinate(coordinate))
                } else if let index = parameters.firstIndex(of: name) {
                    instructions.append(.parameter(index))
                } else if let index = fields.firstIndex(of: name) {
                    instructions.append(.sample(index, .center))
                } else if name == "pi" {
                    instructions.append(.number(.pi))
                } else {
                    throw StudioFault.formula
                }
                return
            }
            position += 1
            if name == "rand" {
                instructions.append(.random)
            } else if let sample = ["left": Sample.left, "right": .right, "up": .up, "down": .down, "lap": .lap][name] {
                guard case .identifier(let field) = token, let index = fields.firstIndex(of: field) else {
                    throw StudioFault.formula
                }
                position += 1
                instructions.append(.sample(index, sample))
            } else if let function = Math(rawValue: name) {
                for index in 0..<function.arity {
                    if index > 0 { try consume(.comma) }
                    try expression(depth: depth + 1)
                }
                instructions.append(.math(function))
            } else {
                throw StudioFault.formula
            }
            try consume(.close)
        }

        private mutating func consume(_ expected: Token) throws {
            guard token == expected else { throw StudioFault.formula }
            position += 1
        }

        private static func tokenize(_ text: String) throws -> [Token] {
            let bytes = Array(text.utf8)
            guard 1...1200 ~= bytes.count else { throw StudioFault.formula }
            func isDigit(_ char: UInt8) -> Bool { (48...57).contains(char) }
            func isName(_ char: UInt8) -> Bool { (97...122).contains(char) || char == 95 }
            func span(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
            var at = 0
            var result: [Token] = []
            while at < bytes.count {
                let char = bytes[at]
                let start = at
                at += 1
                if char == 32 || char == 9 || char == 10 || char == 13 { continue }
                if isName(char) {
                    while at < bytes.count, isName(bytes[at]) || isDigit(bytes[at]) { at += 1 }
                    result.append(.identifier(span(start..<at)))
                } else if isDigit(char) || char == 46 {
                    while at < bytes.count, isDigit(bytes[at]) || bytes[at] == 46 { at += 1 }
                    guard let value = Double(span(start..<at)), value.isFinite, abs(value) <= 1e6 else {
                        throw StudioFault.formula
                    }
                    result.append(.number(value))
                } else {
                    switch char {
                    case 40: result.append(.open)
                    case 41: result.append(.close)
                    case 44: result.append(.comma)
                    default:
                        if at < bytes.count, bytes[at] == 61, [33, 60, 61, 62].contains(char) { at += 1 }
                        guard let op = Operator(rawValue: span(start..<at)) else { throw StudioFault.formula }
                        result.append(.op(op))
                    }
                }
                guard result.count <= 256 else { throw StudioFault.budget }
            }
            return result
        }
    }
}
