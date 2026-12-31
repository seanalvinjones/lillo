import Foundation

/// Language models add em dashes that nobody dictated, and ignore requests not to.
/// Everything Lillo writes passes through here, so none reach the page.
public enum PlainPunctuation {
    /// Order matters: each rule leaves less for the general one at the end.
    private static let rules: [(NSRegularExpression, String)] = [
        // Number ranges: 10—20 becomes 10-20.
        (#"(?<=\d)[—―](?=\d)"#, "-"),
        // A dash that opens a line is a bullet.
        (#"(?m)^([ \t]*)(?:[—―]+|–(?=[ \t]))[ \t]*"#, "$1- "),
        // Nothing follows on this line, or closing punctuation does.
        (#"[ \t]*(?:[—―]+|(?<=[ \t])–)[ \t]*(?=$|[\r\n]|[.,;:!?)\]”])"#, ""),
        // The words before it are already punctuated or just opened.
        (#"(?<=[.,;:!?])[ \t]*(?:[—―]+|(?<=[ \t])–(?=[ \t]))[ \t]*"#, " "),
        (#"(?<=[(\[“])[—―]+[ \t]*"#, ""),
        // An en dash between spaces is an em dash by another name; 9–5 is left alone.
        (#"[ \t]*[—―]+[ \t]*|[ \t]+–[ \t]+"#, ", ")
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    public static func clean(_ text: String) -> String {
        guard text.contains(where: { "—―–".contains($0) }) else { return text }
        return rules.reduce(text) { value, rule in
            rule.0.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: rule.1)
        }
    }
}
