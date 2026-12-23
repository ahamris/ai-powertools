import Foundation

/// Language of the app: the first of the user's languages that we have, otherwise English.
let appLanguage = Bundle.main.preferredLocalizations.first ?? "en"

/// The English text is the key; translations are in <language>.lproj. Inserted values become {0}, {1}, …
struct LocalizedText: ExpressibleByStringInterpolation {
    var key = "", values: [String] = []
    init(stringLiteral s: String) { key = s }
    init(stringInterpolation i: StringInterpolation) { key = i.s; values = i.w }
    struct StringInterpolation: StringInterpolationProtocol {
        var s = "", w: [String] = []
        init(literalCapacity: Int, interpolationCount: Int) {}
        mutating func appendLiteral(_ l: String) { s += l }
        mutating func appendInterpolation<T>(_ v: T) { s += "{\(w.count)}"; w.append("\(v)") }
    }
}
func L(_ t: LocalizedText) -> String { fillIn(Bundle.main.localizedString(forKey: t.key, value: t.key, table: nil), t.values) }
/// Fill in all at once, so an inserted value that contains {0} is not replaced again.
func fillIn(_ s: String, _ w: [String]) -> String {
    guard !w.isEmpty else { return s }
    var out = "", rest = s[...]
    while let a = rest.firstIndex(of: "{") {
        out += rest[..<a]
        if let b = rest[a...].firstIndex(of: "}"), let n = Int(rest[rest.index(after: a)..<b]), w.indices.contains(n) { out += w[n]; rest = rest[rest.index(after: b)...] }
        else { out += "{"; rest = rest[rest.index(after: a)...] }
    }
    return out + rest
}
func languageTest() -> [(String, Bool)] { [("language: fill in values", fillIn("{1} of {0}{x}", ["{1}", "b"]) == "b of {1}{x}")] }
