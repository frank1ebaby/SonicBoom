// Turns agent text into something pleasant to hear. The core rules drop code blocks, markdown
// syntax, links and emoji, and collapse whitespace. On top of them (0.3.2):
// - every emoji, including multi-part ones (families, skin tones, keycaps, flags, ❤️), with no
//   invisible leftovers
// - code words: snake_case reads as words, ~ in paths stays
// - HTML tags, comments and entities; task checkboxes; footnote marks
// - box drawing, bullet dots, zero-width characters, and runs like !!! ---- ====

import Foundation

enum TextCleaner {
    static func clean(_ text: String) -> String {
        var result = apply(blockRules, to: text)
        result = decodeEntities(result)
        result = apply(markdownRules, to: result)
        result = dropEmojiAndSymbols(result)
        return apply(tidyRules, to: result).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Rules

    private typealias Rule = (NSRegularExpression, String)

    private static func rules(_ list: [(String, String, NSRegularExpression.Options)]) -> [Rule] {
        list.map { pattern, template, options in
            (try! NSRegularExpression(pattern: pattern, options: options), template)
        }
    }

    private static func apply(_ rules: [Rule], to text: String) -> String {
        var result = text
        for (regex, template) in rules {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return result
    }

    /// HTML tags that agents and markdown use. Only these are removed, so `List<String>` stays.
    private static let htmlTags = "a|abbr|b|big|blockquote|br|center|code|del|details|div|em|font|h[1-6]|hr|i|img|ins|kbd|li|mark|ol|p|pre|s|section|small|span|strike|strong|sub|summary|sup|table|tbody|td|th|thead|tr|u|ul"

    /// Whole blocks and links, before anything else touches their insides.
    private static let blockRules = rules([
        (#"```.*?```"#, " ", [.dotMatchesLineSeparators]),
        (#"~~~.*?~~~"#, " ", [.dotMatchesLineSeparators]),
        (#"<!--.*?-->"#, " ", [.dotMatchesLineSeparators]),          // HTML comments
        (#"!\[([^\]]*)\]\([^)]*\)"#, "$1", []),                       // images → alt text
        (#"\[([^\]]+)\]\([^)]*\)"#, "$1", []),                        // links → link text
        (#"https?://\S+"#, "link", []),
        (#"\[\^[^\]\s]+\]:?"#, "", []),                               // footnote marks
        ("</?(?:\(htmlTags))\\b[^<>]*/?>", " ", [.caseInsensitive]),  // HTML tags
    ])

    /// Markdown syntax, line by line.
    private static let markdownRules = rules([
        (#"`"#, "", []),
        (#"\*+"#, "", []),                                             // bold, italic
        (#"~~"#, "", []),                                              // strikethrough
        (#"~(?!/)"#, "", []),                                          // ~ kept in ~/path
        (#"(?<=[\p{L}\p{N}])_+(?=[\p{L}\p{N}])"#, " ", []),           // snake_case → snake case
        (#"_+"#, "", []),                                              // _italic_, __bold__
        (#"^\s{0,3}#{1,6}\s*"#, "", [.anchorsMatchLines]),            // headings
        (#"^\s{0,3}>\s?"#, "", [.anchorsMatchLines]),                 // quotes
        (#"^\s{0,3}[-*+]\s+"#, "", [.anchorsMatchLines]),             // bullets
        (#"^\s{0,3}\d+\.\s+"#, "", [.anchorsMatchLines]),             // numbered lists
        (#"^\s{0,3}\[[ xX]\]\s+"#, "", [.anchorsMatchLines]),         // task checkboxes
        (#"^\s*\|?[-:| ]+\|?\s*$"#, " ", [.anchorsMatchLines]),       // table rules, ---
        (#"\|"#, " ", []),
    ])

    /// Symbol runs and spacing, after emoji are gone.
    private static let tidyRules = rules([
        (#"([!?！？])\1+"#, "$1", []),                                  // !!! → !
        (#"\.{4,}"#, "...", []),
        (#"([-=#@^<>|\\/~_])\1+"#, " ", []),                          // ---- ==== #### @@@@
        (#"\(\s*\)"#, " ", []),                                        // () left by f() or an emoji
        (#"\s+"#, " ", []),
        (#"\s+([,.;:!?])(?=\s|$)"#, "$1", []),                         // "Done 🚀, ok" → "Done, ok"
        (#"\s+([，。、；：！？])"#, "$1", []),
        (#"(?<=\p{Han})\s+(?=\p{Han})"#, "", []),                      // no gaps inside Chinese
    ])

    // MARK: Entities

    private static let namedEntities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
    private static let entity = try! NSRegularExpression(pattern: #"&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]+);"#)

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var last = text.startIndex
        for match in entity.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let body = Range(match.range(at: 1), in: text) else { continue }
            let name = String(text[body])
            let decoded: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                decoded = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
            } else if name.hasPrefix("#") {
                decoded = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
            } else {
                decoded = namedEntities[name.lowercased()]
            }
            guard let decoded else { continue }   // unknown name: leave as typed
            result += text[last..<whole.lowerBound] + decoded
            last = whole.upperBound
        }
        return result + text[last...]
    }

    // MARK: Emoji and symbols

    /// Characters that join or style emoji; spoken text never needs them on their own.
    private static func isEmojiPart(_ v: Unicode.Scalar) -> Bool {
        switch v.value {
        case 0x200D, 0xFE0E, 0xFE0F, 0x20E3, 0x1F3FB...0x1F3FF, 0xE0020...0xE007F: return true
        default: return false
        }
    }

    /// One whole emoji, judged per user-visible character, so a family or a flag goes in one piece.
    private static func isEmoji(_ ch: Character) -> Bool {
        let scalars = ch.unicodeScalars
        for v in scalars {
            if v.properties.isEmojiPresentation { return true }
            switch v.value {
            case 0x1F000...0x1FAFF, 0x2600...0x27BF: return true     // symbols and pictographs, dingbats
            default: break
            }
            // Text-style emoji made colorful: ❤️, 1️⃣, ☺️ (a plain "1" or "©" stays).
            if scalars.count > 1 && isEmojiPart(v) && scalars.first!.properties.isEmoji { return true }
        }
        return false
    }

    /// Drawing and list symbols with nothing to say: read as a gap.
    private static func isSilentSymbol(_ v: Unicode.Scalar) -> Bool {
        switch v.value {
        case 0x2500...0x25FF,                        // box drawing, blocks, geometric shapes (■ □ ▪ ◦ ●)
             0x2022, 0x2023, 0x2043, 0x2219, 0x00B7, // bullets • ‣ ⁃ ∙ ·
             0xFE30...0xFE4F:                        // vertical forms ︵
            return true
        default: return false
        }
    }

    /// Invisible characters that only get in the way.
    private static func isInvisible(_ v: Unicode.Scalar) -> Bool {
        switch v.value {
        case 0x200B, 0x2060, 0xFEFF, 0x00AD: return true   // zero-width space, word joiner, BOM, soft hyphen
        default: return isEmojiPart(v)
        }
    }

    private static func dropEmojiAndSymbols(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for ch in text {
            if isEmoji(ch) { out.append(" "); continue }
            for v in ch.unicodeScalars {
                if isSilentSymbol(v) { out.append(" ") }
                else if !isInvisible(v) { out.append(v) }
            }
        }
        return String(out)
    }
}
