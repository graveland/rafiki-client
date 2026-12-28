import Foundation

extension NSAttributedString.Key {
    /// What a copied text has in place of these characters, a String. Left out when the
    /// selection holds only some of them.
    public static let chatCopy = NSAttributedString.Key("rafiki.chatCopy")
}

/// The plain text that copying a part of a drawn message gives.
public enum ChatCopy {
    /// What stands for the end of a block that has an empty line below it.
    public static let blockEnd = "\n\n"

    /// What stands for the marker of a list item.
    public static func marker(_ marker: String, depth: Int) -> String {
        let text =
            switch marker {
            case "☑": "- [x]"
            case "☐": "- [ ]"
            case let marker where marker.last == ".": marker
            default: "-"
            }
        return String(repeating: "    ", count: max(0, depth - 1)) + text + " "
    }

    public static func text(_ string: NSAttributedString, in range: NSRange) -> String {
        guard range.length > 0, NSMaxRange(range) <= string.length else { return "" }
        let source = string.string as NSString
        var copied = ""
        string.enumerateAttribute(.chatCopy, in: range) { value, part, _ in
            guard let replacement = value as? String else {
                copied += source.substring(with: part)
                return
            }
            var whole = NSRange()
            _ = string.attribute(
                .chatCopy, at: part.location, longestEffectiveRange: &whole,
                in: NSRange(location: 0, length: string.length))
            if whole == part { copied += replacement }
        }
        return copied
    }
}
