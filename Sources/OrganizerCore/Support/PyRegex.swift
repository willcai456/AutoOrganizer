import Foundation

/// Thin wrapper over NSRegularExpression (ICU) with Python-`re`-like helpers.
/// ICU and Python 3 agree on Unicode-aware `\w`, `\b`, and `\d` for the patterns used here.
public struct PyRegex: @unchecked Sendable {
    public let regex: NSRegularExpression

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: NSRegularExpression] = [:]

    /// Compiled patterns are cached: helpers build PyRegex inline, and a library scan
    /// evaluates them tens of thousands of times.
    public init(_ pattern: String, ignoreCase: Bool = false) {
        let key = (ignoreCase ? "i:" : "s:") + pattern
        Self.cacheLock.lock(); defer { Self.cacheLock.unlock() }
        if let cached = Self.cache[key] { regex = cached; return }
        var options: NSRegularExpression.Options = []
        if ignoreCase { options.insert(.caseInsensitive) }
        // Patterns are compile-time constants; a failure is a programming error.
        regex = try! NSRegularExpression(pattern: pattern, options: options)
        Self.cache[key] = regex
    }

    public struct Match {
        let result: NSTextCheckingResult
        let source: NSString

        public var range: NSRange { result.range }
        public var string: String { source.substring(with: result.range) }

        public func group(_ index: Int) -> String? {
            guard index < result.numberOfRanges else { return nil }
            let r = result.range(at: index)
            return r.location == NSNotFound ? nil : source.substring(with: r)
        }

        public func group(_ name: String) -> String? {
            let r = result.range(withName: name)
            return r.location == NSNotFound ? nil : source.substring(with: r)
        }

        /// Text before the match start (like `s[:m.start()]`).
        public var prefix: String { source.substring(to: result.range.location) }
    }

    public func search(_ s: String) -> Match? {
        let ns = s as NSString
        guard let r = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return Match(result: r, source: ns)
    }

    /// Python `re.match`: anchored at the start.
    public func match(_ s: String) -> Match? {
        let ns = s as NSString
        guard let r = regex.firstMatch(in: s, options: .anchored, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return Match(result: r, source: ns)
    }

    public func fullMatch(_ s: String) -> Bool {
        guard let m = match(s) else { return false }
        return m.range.length == (s as NSString).length
    }

    public func matches(_ s: String) -> Bool { search(s) != nil }

    public func findAll(_ s: String) -> [String] {
        let ns = s as NSString
        return regex.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    public func sub(_ template: String, in s: String) -> String {
        let ns = s as NSString
        return regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length),
                                              withTemplate: NSRegularExpression.escapedTemplate(for: template))
    }
}

extension String {
    /// Approximation of Python's `str.casefold()`.
    public var casefolded: String { folding(options: [.caseInsensitive], locale: nil).lowercased() }

    /// Python `str.strip(chars)`.
    public func stripping(_ chars: String) -> String {
        let set = Set(chars)
        var scalars = Substring(self)
        while let f = scalars.first, set.contains(f) { scalars.removeFirst() }
        while let l = scalars.last, set.contains(l) { scalars.removeLast() }
        return String(scalars)
    }

    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Collapse runs of whitespace into one space and trim.
    public var collapsedWhitespace: String {
        PyRegex(#"\s+"#).sub(" ", in: self).trimmed
    }

    public var containsHan: Bool { PyRegex(#"[\x{3400}-\x{9fff}]"#).matches(self) }
}
