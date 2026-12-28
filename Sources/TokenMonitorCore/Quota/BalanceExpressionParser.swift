// INPUT: Raw JSON Data, Magpie-style balancePath expressions, and optional secret strings for placeholder interpolation/redaction.
// OUTPUT: BalanceExpressionParser (bracket-aware multi-part splitting, strict div-by-zero across scalars & vectors, wildcards/filters/aggregators) and complete secret redaction.
// POS: Expression & templating utility in Sources/TokenMonitorCore/Quota/BalanceExpressionParser.swift.

import Foundation

public struct EvaluatedBalancePart: Equatable, Sendable {
    public let label, currencyCode, error: String?
    public let formattedText: String
    public let numericValue, percent: Double?
    public init(label: String?, formattedText: String, numericValue: Double? = nil, currencyCode: String? = nil, percent: Double? = nil, error: String? = nil) {
        self.label = label; self.formattedText = formattedText; self.numericValue = numericValue; self.currencyCode = currencyCode; self.percent = percent; self.error = error
    }
}

public enum BalanceExpressionError: Error, LocalizedError, Equatable, Sendable {
    case emptyPath, invalidJSON, parseError(String), evaluationError(String)
    public var errorDescription: String? {
        switch self { case .emptyPath: return "Empty balance path"; case .invalidJSON: return "Reply is not valid JSON"; case .parseError(let m), .evaluationError(let m): return m }
    }
}

public enum BalanceExpressionParser {
    private static let placeholderRegex = try? NSRegularExpression(pattern: #"\$?\{\{?\s*(?:key|api[_-]?key|token)\s*\}?\}"#, options: [.caseInsensitive])
    private static let urlAllowed: CharacterSet = { var cs = CharacterSet.urlQueryAllowed; cs.remove(charactersIn: "&=?+#/%"); return cs }()

    public static func interpolateKey(_ template: String, key: String, urlEscape: Bool) -> String {
        guard !key.isEmpty, let regex = placeholderRegex else { return template }
        let repl = urlEscape ? (key.addingPercentEncoding(withAllowedCharacters: urlAllowed) ?? key) : key
        return regex.stringByReplacingMatches(in: template, range: NSRange(template.startIndex..<template.endIndex, in: template), withTemplate: NSRegularExpression.escapedTemplate(for: repl))
    }

    public static func redactSecret(_ secret: String?, in message: String) -> String {
        guard let s = secret?.trimmingCharacters(in: .whitespacesAndNewlines), s.count >= 4 else { return message }
        var out = message.replacingOccurrences(of: s, with: "•••")
        if let enc = s.addingPercentEncoding(withAllowedCharacters: urlAllowed), enc != s {
            out = out.replacingOccurrences(of: enc, with: "•••")
            let plus = enc.replacingOccurrences(of: "%20", with: "+")
            if plus != enc { out = out.replacingOccurrences(of: plus, with: "•••") }
        }
        return out
    }

    public static func extractVendorError(data: Data, statusCode: Int, secretToRedact: String? = nil) -> String {
        var msg: String?
        if let r = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            msg = ((r["error"] as? [String: Any])?["message"] as? String) ?? (r["error"] as? String) ?? (r["message"] as? String) ?? (r["msg"] as? String)
        }
        let m = msg?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = m.isEmpty ? "HTTP \(statusCode)" : "HTTP \(statusCode): \(m.count > 160 ? String(m.prefix(160)) + "…" : m)"
        return redactSecret(secretToRedact, in: raw)
    }

    private static func topLevelIndices(of target: Character, in s: String, stopAtFirst: Bool = false) -> [String.Index] {
        var out: [String.Index] = [], b = 0, p = 0
        for i in s.indices {
            switch s[i] {
            case "[": b += 1; case "]": b = max(0, b - 1)
            case "(": p += 1; case ")": p = max(0, p - 1)
            case target where b == 0 && p == 0:
                out.append(i); if stopAtFirst { return out }
            default: break
            }
        }
        return out
    }

    private static func splitTopLevel(_ s: String, delimiter: Character) -> [String] {
        var out: [String] = [], start = s.startIndex
        for i in topLevelIndices(of: delimiter, in: s) { out.append(String(s[start..<i])); start = s.index(after: i) }
        out.append(String(s[start...]))
        return out
    }

    public static func evaluate(data: Data, expression: String) throws -> [EvaluatedBalancePart] {
        guard let reply = try? JSONSerialization.jsonObject(with: data) else { throw BalanceExpressionError.invalidJSON }
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BalanceExpressionError.emptyPath }
        let segments = splitTopLevel(trimmed, delimiter: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !segments.isEmpty else { throw BalanceExpressionError.emptyPath }
        if segments.count == 1 && topLevelIndices(of: ":", in: segments[0], stopAtFirst: true).isEmpty {
            return [try evaluateOne(reply: reply, rawExpr: segments[0], label: nil)]
        }
        var parts: [EvaluatedBalancePart] = [], firstError: Error?, anyOK = false
        for seg in segments {
            let colon = topLevelIndices(of: ":", in: seg, stopAtFirst: true).first
            let rawLbl = colon.map { String(seg[..<$0]).trimmingCharacters(in: .whitespacesAndNewlines) }
            let label = (rawLbl?.isEmpty == false) ? rawLbl : nil
            let exprText = colon.map { String(seg[seg.index(after: $0)...]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? seg
            do { parts.append(try evaluateOne(reply: reply, rawExpr: exprText, label: label)); anyOK = true }
            catch { if firstError == nil { firstError = error }; parts.append(EvaluatedBalancePart(label: label, formattedText: "—", error: error.localizedDescription)) }
        }
        if !anyOK, let firstError { throw firstError }
        return parts
    }

    private static func evaluateOne(reply: Any, rawExpr: String, label: String?) throws -> EvaluatedBalancePart {
        var expr = rawExpr.trimmingCharacters(in: .whitespacesAndNewlines), sign = "", currencyCode: String? = nil
        for (sym, code) in [("$", "USD"), ("¥", "CNY"), ("€", "EUR"), ("£", "GBP")] where expr.hasPrefix(sym) {
            sign = sym; currencyCode = code; expr = String(expr.dropFirst(sym.count)).trimmingCharacters(in: .whitespacesAndNewlines); break
        }
        let isPct = expr.hasSuffix("%")
        if isPct { expr = String(expr.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !expr.isEmpty else { throw BalanceExpressionError.emptyPath }

        var engine = ExprEngine(source: expr, reply: reply)
        if engine.isLonePath {
            let rawVal = try engine.resolveSingle(path: expr)
            if let num = ProviderRegistry.doubleValue(rawVal) { return buildPart(label: label, sign: sign, code: currencyCode, value: num, isPct: isPct) }
            if let str = rawVal as? String, !str.isEmpty, !isPct { return EvaluatedBalancePart(label: label, formattedText: sign + str, currencyCode: currencyCode) }
            throw BalanceExpressionError.evaluationError("\"\(expr)\" is not a numeric amount")
        }
        let num = try engine.evaluateNumber()
        guard num.isFinite else { throw BalanceExpressionError.evaluationError("Expression divides by zero") }
        return buildPart(label: label, sign: sign, code: currencyCode, value: num, isPct: isPct)
    }

    private static func buildPart(label: String?, sign: String, code: String?, value: Double, isPct: Bool) -> EvaluatedBalancePart {
        if isPct {
            let pct = value * 100.0, raw = String(format: "%.1f", pct)
            return EvaluatedBalancePart(label: label, formattedText: "\(sign)\(raw.hasSuffix(".0") ? String(raw.dropLast(2)) : raw)%", numericValue: value, currencyCode: code, percent: max(0, min(100, pct)))
        }
        return EvaluatedBalancePart(label: label, formattedText: String(format: "%@%.2f", sign, value), numericValue: value, currencyCode: code)
    }
}

private struct ExprValue { var scalar: Double = 0; var list: [Double] = []; var isMany = false; var rawItems: [Any?]? = nil }
private struct PathFilter { let fieldPath: [String]; let negated: Bool; let expected: String }

private struct PathSegment {
    let key: String; let filters: [PathFilter]
    var spreads: Bool { key == "*" || !filters.isEmpty }

    func step(_ value: Any) -> [Any?] {
        let base: Any?
        if key == "*" { base = Self.collectItems(value) } else if key.isEmpty { base = value } else { base = Self.child(of: value, key: key) }
        if filters.isEmpty { return (key == "*" ? (base as? [Any?]) : nil) ?? [base] }
        let cands = (base as? [Any?]) ?? (base as? [Any]).map { $0.map(Optional.some) } ?? [base]
        return cands.filter { $0.map(passes) ?? false }
    }

    private func passes(_ item: Any) -> Bool {
        for f in filters {
            var cur: Any? = item
            for k in f.fieldPath { guard let u = cur else { break }; cur = Self.child(of: u, key: k) }
            let got = (cur as? String) ?? (cur as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() ? ($0.boolValue ? "true" : "false") : $0.stringValue } ?? ""
            if (cur != nil && got == f.expected) == f.negated { return false }
        }
        return true
    }

    private static func child(of v: Any, key: String) -> Any? {
        if let d = v as? [String: Any] { return d[key] }
        if let a = v as? [Any], let i = Int(key), i >= 0, i < a.count { return a[i] }
        return nil
    }
    private static func collectItems(_ v: Any) -> [Any?] {
        if let a = v as? [Any] { return a.map(Optional.some) }
        if let d = v as? [String: Any] { return d.keys.sorted().map { d[$0] } }
        return []
    }
}

private struct ExprEngine {
    let chars: [Character]; var idx = 0; let reply: Any
    init(source: String, reply: Any) { self.chars = Array(source); self.reply = reply }
    var isLonePath: Bool { chars.first.map { !$0.isNumber } == true && !chars.contains { "+-*/() [".contains($0) } }

    mutating func evaluateNumber() throws -> Double {
        let v = try parseBin(ops: "+-", next: { try $0.parseBin(ops: "*/", next: { try $0.parseUnary() }) })
        skipSpaces()
        if idx < chars.count { throw BalanceExpressionError.parseError("Unexpected token \"\(String(chars[idx...]))\"") }
        if v.isMany { throw BalanceExpressionError.evaluationError("Expression evaluates to multiple values; wrap in sum(), max(), min(), or count()") }
        return v.scalar
    }

    mutating func resolveSingle(path: String) throws -> Any? {
        let (values, isMany) = try resolveAll(path: path)
        if isMany { throw BalanceExpressionError.evaluationError("\"\(path)\" yields multiple values; wrap in sum(), max(), min(), or count()") }
        return values.first ?? nil
    }

    private mutating func skipSpaces() { while idx < chars.count && chars[idx] == " " { idx += 1 } }

    private mutating func parseBin(ops: String, next: (inout ExprEngine) throws -> ExprValue) throws -> ExprValue {
        var left = try next(&self)
        while true {
            skipSpaces()
            guard idx < chars.count, ops.contains(chars[idx]) else { break }
            let op = chars[idx]; idx += 1
            left = try applyBinary(left, try next(&self), op: op)
        }
        return left
    }

    private mutating func parseUnary() throws -> ExprValue {
        skipSpaces()
        guard idx < chars.count else { throw BalanceExpressionError.parseError("Unexpected end of expression") }
        let ch = chars[idx]
        if ch == "-" { idx += 1; return try applyBinary(ExprValue(scalar: 0), try parseUnary(), op: "-") }
        if ch == "(" {
            idx += 1
            let inner = try parseBin(ops: "+-", next: { try $0.parseBin(ops: "*/", next: { try $0.parseUnary() }) })
            skipSpaces()
            guard idx < chars.count, chars[idx] == ")" else { throw BalanceExpressionError.parseError("Missing closing parenthesis") }
            idx += 1; return inner
        }
        if ch.isNumber || ch == "." {
            let start = idx
            while idx < chars.count && (chars[idx].isNumber || chars[idx] == ".") { idx += 1 }
            let raw = String(chars[start..<idx])
            guard let n = Double(raw) else { throw BalanceExpressionError.parseError("Invalid number \"\(raw)\"") }
            return ExprValue(scalar: n)
        }
        let start = idx
        while idx < chars.count {
            let c = chars[idx]
            if c == "[" {
                var close = idx + 1; while close < chars.count && chars[close] != "]" { close += 1 }
                guard close < chars.count else { throw BalanceExpressionError.parseError("Missing closing bracket ]") }
                idx = close + 1; continue
            }
            if c == "*" && (idx == start || chars[idx - 1] == ".") { idx += 1; continue }
            if "+-*/() ".contains(c) { break }
            idx += 1
        }
        guard idx > start else { throw BalanceExpressionError.parseError("Unexpected character \"\(ch)\"") }
        let token = String(chars[start..<idx])
        if ["sum", "max", "min", "count"].contains(token), idx < chars.count, chars[idx] == "(" {
            idx += 1
            let inner = try parseBin(ops: "+-", next: { try $0.parseBin(ops: "*/", next: { try $0.parseUnary() }) })
            skipSpaces()
            guard idx < chars.count, chars[idx] == ")" else { throw BalanceExpressionError.parseError("Missing closing parenthesis in \(token)()") }
            idx += 1; return try applyAggregator(token, value: inner)
        }
        let (values, isMany) = try resolveAll(path: token)
        if !isMany {
            guard let raw = values.first ?? nil, let num = ProviderRegistry.doubleValue(raw) else { throw BalanceExpressionError.evaluationError("\"\(token)\" is not a number") }
            return ExprValue(scalar: num)
        }
        return ExprValue(list: values.map { $0.flatMap(ProviderRegistry.doubleValue) ?? .nan }, isMany: true, rawItems: values)
    }

    private func applyAggregator(_ name: String, value: ExprValue) throws -> ExprValue {
        if name == "count", let raw = value.rawItems { return ExprValue(scalar: Double(raw.reduce(0) { $0 + ($1 == nil ? 0 : 1) })) }
        let valid = (value.isMany ? value.list : [value.scalar]).filter { !$0.isNaN }
        switch name {
        case "sum": return ExprValue(scalar: valid.reduce(0.0, +))
        case "count": return ExprValue(scalar: Double(valid.count))
        case "max": guard let m = valid.max() else { throw BalanceExpressionError.evaluationError("max() received no valid values") }; return ExprValue(scalar: m)
        case "min": guard let m = valid.min() else { throw BalanceExpressionError.evaluationError("min() received no valid values") }; return ExprValue(scalar: m)
        default: throw BalanceExpressionError.parseError("Unknown function \(name)")
        }
    }

    private func applyBinary(_ lhs: ExprValue, _ rhs: ExprValue, op: Character) throws -> ExprValue {
        func compute(_ a: Double, _ b: Double) throws -> Double {
            switch op { case "+": return a + b; case "-": return a - b; case "*": return a * b
            default: if b == 0 { throw BalanceExpressionError.evaluationError("Division by zero") }; return a / b }
        }
        if !lhs.isMany && !rhs.isMany { return ExprValue(scalar: try compute(lhs.scalar, rhs.scalar)) }
        if lhs.isMany && rhs.isMany && lhs.list.count != rhs.list.count { throw BalanceExpressionError.evaluationError("Mismatched list lengths in expression") }
        let n = max(lhs.list.count, rhs.list.count)
        return ExprValue(list: try (0..<n).map { try compute(lhs.isMany ? lhs.list[$0] : lhs.scalar, rhs.isMany ? rhs.list[$0] : rhs.scalar) }, isMany: true)
    }

    private func resolveAll(path: String) throws -> ([Any?], Bool) {
        var cur: [Any?] = [reply], isMany = false
        for seg in try parseSegments(path) {
            cur = cur.flatMap { $0.map(seg.step) ?? [nil] }
            isMany = isMany || seg.spreads
            if !isMany && (cur.count != 1 || cur[0] == nil) { throw BalanceExpressionError.evaluationError("Nothing at \"\(path)\" in reply") }
        }
        return (cur, isMany)
    }

    private func parseSegments(_ path: String) throws -> [PathSegment] {
        var result: [PathSegment] = []; let arr = Array(path); var pos = 0
        while true {
            var end = pos
            while end < arr.count && arr[end] != "." {
                if arr[end] == "[" {
                    var cl = end + 1; while cl < arr.count && arr[cl] != "]" { cl += 1 }
                    guard cl < arr.count else { throw BalanceExpressionError.parseError("Missing closing ] in path") }
                    end = cl
                }
                end += 1
            }
            result.append(try parseOneSegment(String(arr[pos..<end]), fullPath: path))
            if end == arr.count { break }
            pos = end + 1
        }
        return result
    }

    private func parseOneSegment(_ raw: String, fullPath: String) throws -> PathSegment {
        guard let br = raw.firstIndex(of: "[") else {
            guard !raw.isEmpty else { throw BalanceExpressionError.evaluationError("Empty segment in \"\(fullPath)\"") }
            return PathSegment(key: raw, filters: [])
        }
        var rest = String(raw[br...]), filters: [PathFilter] = []
        while rest.hasPrefix("[") {
            rest.removeFirst()
            guard let cl = rest.firstIndex(of: "]") else { throw BalanceExpressionError.parseError("Missing closing ]") }
            let body = String(rest[..<cl]); rest = String(rest[rest.index(after: cl)...])
            guard let eq = body.firstIndex(of: "=") else { throw BalanceExpressionError.parseError("Invalid filter [\(body)]") }
            var left = String(body[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let neg = left.hasSuffix("!"); if neg { left = String(left.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
            let exp = String(body[body.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            guard !left.isEmpty else { throw BalanceExpressionError.parseError("Empty filter field in [\(body)]") }
            filters.append(PathFilter(fieldPath: left.split(separator: ".").map(String.init), negated: neg, expected: exp))
        }
        return PathSegment(key: String(raw[..<br]), filters: filters)
    }
}
