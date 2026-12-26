import Foundation

public enum LengthUnit: String, Codable, CaseIterable, Sendable {
    case mm, cm, m, inch = "in", ft
    public var mm: Double { switch self { case .mm: 1; case .cm: 10; case .m: 1000; case .inch: 25.4; case .ft: 304.8 } }
}

/// A named value that dimensions can use, like Fusion's user parameters.
public struct Parameter: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var expr: String
    public var comment = ""
    public init(name: String, expr: String, comment: String = "") { self.name = name; self.expr = expr; self.comment = comment }
}

/// Works out expressions such as `width / 2 + 3 mm`. Lengths come out in mm, angles in degrees.
public struct Evaluator: Sendable {
    public var unit: LengthUnit
    public private(set) var values: [String: Double] = [:]
    public private(set) var problems: [String: String] = [:]
    public enum Kind: Sendable { case length, angle, number }

    public init(unit: LengthUnit = .mm, parameters: [Parameter] = []) {
        self.unit = unit
        var todo = parameters
        var progress = true
        while progress && !todo.isEmpty {
            progress = false
            for p in todo {
                guard let v = try? value(p.expr, .length) else { continue }
                values[p.name] = v; progress = true
                todo.removeAll { $0.id == p.id }
            }
        }
        for p in todo {
            do { _ = try value(p.expr, .length) } catch { problems[p.name] = error.localizedDescription }
        }
    }

    public func value(_ text: String, _ kind: Kind = .length) throws -> Double {
        var p = Parser(s: Array(text), env: self, kind: kind)
        let q = try p.sum()
        p.skip()
        guard p.i == p.s.count else { throw Failure("Can't read “\(text)”") }
        guard q.v.isFinite else { throw Failure("“\(text)” has no finite value") }
        // A bare number takes the document's unit; anything built from units or parameters is already in mm.
        return kind == .length && !q.hasUnit ? q.v * unit.mm : q.v
    }

    public static func validName(_ s: String) -> Bool {
        guard let f = s.first, f.isLetter || f == "_" else { return false }
        return s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
            && !["mm", "cm", "m", "in", "ft", "deg", "rad", "pi"].contains(s) && Parser.functions[s] == nil && s != "min" && s != "max"
    }

    struct Q { var v: Double; var hasUnit: Bool }
    struct Parser {
        let s: [Character]; let env: Evaluator; let kind: Kind; var i = 0
        /// Between the brackets of min and max a comma separates values; elsewhere it may be a decimal comma.
        var listing = 0
        static let functions: [String: @Sendable (Double) -> Double] = [
            "sin": { sin($0 * .pi / 180) }, "cos": { cos($0 * .pi / 180) }, "tan": { tan($0 * .pi / 180) },
            "asin": { asin($0) * 180 / .pi }, "acos": { acos($0) * 180 / .pi }, "atan": { atan($0) * 180 / .pi },
            "sqrt": { $0.squareRoot() }, "abs": { abs($0) }, "round": { $0.rounded() }, "floor": { floor($0) }, "ceil": { ceil($0) },
        ]
        init(s: [Character], env: Evaluator, kind: Kind) { self.s = s; self.env = env; self.kind = kind }
        mutating func skip() { while i < s.count, s[i].isWhitespace { i += 1 } }
        mutating func eat(_ c: Character) -> Bool { skip(); if i < s.count, s[i] == c { i += 1; return true }; return false }
        /// Adding a bare number to a length reads the number in the document's unit.
        func same(_ a: Q, _ b: Q) -> (Double, Double, Bool) {
            if a.hasUnit == b.hasUnit || kind != .length { return (a.v, b.v, a.hasUnit || b.hasUnit) }
            return (a.hasUnit ? a.v : a.v * env.unit.mm, b.hasUnit ? b.v : b.v * env.unit.mm, true)
        }
        mutating func sum() throws -> Q {
            var a = try product()
            while true {
                if eat("+") { let (x, y, u) = same(a, try product()); a = Q(v: x + y, hasUnit: u) }
                else if eat("-") || eat("−") { let (x, y, u) = same(a, try product()); a = Q(v: x - y, hasUnit: u) }
                else { return a }
            }
        }
        mutating func product() throws -> Q {
            var a = try power()
            while true {
                if eat("*") || eat("×") { let b = try power(); a = Q(v: a.v * b.v, hasUnit: a.hasUnit || b.hasUnit) }
                else if eat("/") || eat("÷") {
                    let b = try power()
                    guard b.v != 0 else { throw Failure("Division by zero") }
                    a = Q(v: a.v / b.v, hasUnit: a.hasUnit && !b.hasUnit)
                } else { return a }
            }
        }
        mutating func power() throws -> Q {
            let a = try unary()
            if eat("^") { let b = try power(); return Q(v: pow(a.v, b.v), hasUnit: a.hasUnit) }
            return a
        }
        mutating func unary() throws -> Q {
            if eat("-") || eat("−") { let q = try unary(); return Q(v: -q.v, hasUnit: q.hasUnit) }
            if eat("+") { return try unary() }
            return try atom()
        }
        mutating func word() -> String {
            let b = i
            while i < s.count, s[i].isLetter || s[i].isNumber || s[i] == "_" { i += 1 }
            return String(s[b..<i])
        }
        mutating func atom() throws -> Q {
            skip()
            guard i < s.count else { throw Failure("A value is missing") }
            if eat("(") {
                let q = try sum()
                guard eat(")") else { throw Failure("A bracket isn't closed") }
                return q
            }
            if s[i].isNumber || s[i] == "." || s[i] == "," && listing == 0 {
                let b = i
                while i < s.count, s[i].isNumber || s[i] == "." || s[i] == "," && listing == 0 { i += 1 }
                guard let v = Double(String(s[b..<i]).replacingOccurrences(of: ",", with: ".")) else { throw Failure("Can't read the number “\(String(s[b..<i]))”") }
                skip()
                if i < s.count, s[i] == "\"" { i += 1; return Q(v: v * 25.4, hasUnit: true) }
                if i < s.count, s[i] == "°" { i += 1; return Q(v: v, hasUnit: true) }
                let mark = i, w = word()
                if let u = LengthUnit(rawValue: w) { return Q(v: v * u.mm, hasUnit: true) }
                if w == "deg" { return Q(v: v, hasUnit: true) }
                if w == "rad" { return Q(v: v * 180 / .pi, hasUnit: true) }
                i = mark
                return Q(v: v, hasUnit: false)
            }
            let w = word()
            if w.isEmpty { throw Failure("Can't read “\(String(s))”") }
            if w == "pi" { return Q(v: .pi, hasUnit: false) }
            if w == "min" || w == "max" {
                guard eat("(") else { throw Failure("\(w) needs brackets") }
                listing += 1; defer { listing -= 1 }
                var a = try sum()
                while eat(",") || eat(";") { let (x, y, u) = same(a, try sum()); a = Q(v: w == "min" ? Swift.min(x, y) : Swift.max(x, y), hasUnit: u) }
                guard eat(")") else { throw Failure("A bracket isn't closed") }
                return a
            }
            if let f = Self.functions[w] {
                guard eat("(") else { throw Failure("\(w) needs brackets") }
                let q = try sum()
                guard eat(")") else { throw Failure("A bracket isn't closed") }
                return Q(v: f(q.v), hasUnit: q.hasUnit && ["abs", "round", "floor", "ceil"].contains(w))
            }
            if let v = env.values[w] { return Q(v: v, hasUnit: true) }
            throw Failure("There is no parameter called “\(w)”")
        }
    }
}
