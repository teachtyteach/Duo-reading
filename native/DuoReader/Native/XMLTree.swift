import Foundation

/// A small XML tree, enough to read EPUB packages and chapters.
final class XNode {
    let name: String
    var attributes: [String: String]
    var children: [XNode] = []
    var text: String

    init(name: String, attributes: [String: String] = [:], text: String = "") {
        self.name = name
        self.attributes = attributes
        self.text = text
    }

    var isText: Bool { name == "#text" }

    func attr(_ key: String) -> String? {
        if let v = attributes[key] { return v }
        // Match "epub:type" when asked for "type", and the reverse.
        for (k, v) in attributes {
            if k.split(separator: ":").last.map(String.init) == key { return v }
        }
        return nil
    }

    /// All descendants with this element name, in document order.
    func all(_ element: String) -> [XNode] {
        var out: [XNode] = []
        func walk(_ n: XNode) {
            for c in n.children {
                if c.name == element { out.append(c) }
                walk(c)
            }
        }
        walk(self)
        return out
    }

    func first(_ element: String) -> XNode? {
        for c in children {
            if c.name == element { return c }
            if let f = c.first(element) { return f }
        }
        return nil
    }

    /// All text inside, joined.
    var innerText: String {
        if isText { return text }
        return children.map(\.innerText).joined()
    }

    static func parse(_ data: Data) -> XNode? {
        parse(data, strict: false)
    }

    /// With `strict`, a file that isn't valid XML gives nil, so the caller can fall back.
    static func parse(_ data: Data, strict: Bool) -> XNode? {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        let ok = parser.parse()
        if strict { return ok ? builder.root : nil }
        return ok || builder.root.children.count > 0 ? builder.root : nil
    }

    static func parse(_ string: String, strict: Bool = false) -> XNode? {
        var s = HTMLEntities.xmlSafe(string)
        // The text is UTF-8 now, whatever the file said.
        if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
        if s.hasPrefix("<?xml"), let end = s.range(of: "?>") {
            s.replaceSubrange(s.startIndex..<end.upperBound, with: "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        }
        return parse(Data(s.utf8), strict: strict)
    }

    private final class Builder: NSObject, XMLParserDelegate {
        let root = XNode(name: "#root")
        private var stack: [XNode] = []

        override init() {
            super.init()
            stack = [root]
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            let node = XNode(name: local.lowercased(), attributes: attributeDict)
            stack.last?.children.append(node)
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if stack.count > 1 { stack.removeLast() }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            append(string)
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            append(String(decoding: CDATABlock, as: UTF8.self))
        }

        private func append(_ string: String) {
            guard let parent = stack.last else { return }
            if let last = parent.children.last, last.isText {
                last.text += string
            } else {
                parent.children.append(XNode(name: "#text", text: string))
            }
        }
    }
}

/// HTML has named characters (like &nbsp;) that plain XML doesn't know.
enum HTMLEntities {
    static let table: [String: Int] = [
        "nbsp": 160, "iexcl": 161, "cent": 162, "pound": 163, "curren": 164, "yen": 165, "brvbar": 166, "sect": 167,
        "uml": 168, "copy": 169, "ordf": 170, "laquo": 171, "not": 172, "shy": 173, "reg": 174, "macr": 175, "deg": 176,
        "plusmn": 177, "sup2": 178, "sup3": 179, "acute": 180, "micro": 181, "para": 182, "middot": 183, "cedil": 184,
        "sup1": 185, "ordm": 186, "raquo": 187, "frac14": 188, "frac12": 189, "frac34": 190, "iquest": 191,
        "Agrave": 192, "Aacute": 193, "Acirc": 194, "Atilde": 195, "Auml": 196, "Aring": 197, "AElig": 198, "Ccedil": 199,
        "Egrave": 200, "Eacute": 201, "Ecirc": 202, "Euml": 203, "Igrave": 204, "Iacute": 205, "Icirc": 206, "Iuml": 207,
        "ETH": 208, "Ntilde": 209, "Ograve": 210, "Oacute": 211, "Ocirc": 212, "Otilde": 213, "Ouml": 214, "times": 215,
        "Oslash": 216, "Ugrave": 217, "Uacute": 218, "Ucirc": 219, "Uuml": 220, "Yacute": 221, "THORN": 222, "szlig": 223,
        "agrave": 224, "aacute": 225, "acirc": 226, "atilde": 227, "auml": 228, "aring": 229, "aelig": 230, "ccedil": 231,
        "egrave": 232, "eacute": 233, "ecirc": 234, "euml": 235, "igrave": 236, "iacute": 237, "icirc": 238, "iuml": 239,
        "eth": 240, "ntilde": 241, "ograve": 242, "oacute": 243, "ocirc": 244, "otilde": 245, "ouml": 246, "divide": 247,
        "oslash": 248, "ugrave": 249, "uacute": 250, "ucirc": 251, "uuml": 252, "yacute": 253, "thorn": 254, "yuml": 255,
        "OElig": 338, "oelig": 339, "Scaron": 352, "scaron": 353, "Yuml": 376, "fnof": 402, "circ": 710, "tilde": 732,
        "ensp": 8194, "emsp": 8195, "thinsp": 8201, "zwnj": 8204, "zwj": 8205, "lrm": 8206, "rlm": 8207,
        "ndash": 8211, "mdash": 8212, "lsquo": 8216, "rsquo": 8217, "sbquo": 8218, "ldquo": 8220, "rdquo": 8221,
        "bdquo": 8222, "dagger": 8224, "Dagger": 8225, "bull": 8226, "hellip": 8230, "permil": 8240, "prime": 8242,
        "Prime": 8243, "lsaquo": 8249, "rsaquo": 8250, "oline": 8254, "euro": 8364, "trade": 8482, "larr": 8592,
        "rarr": 8594, "minus": 8722
    ]

    private static let regex = try? NSRegularExpression(pattern: "&([A-Za-z][A-Za-z0-9]*);")

    /// Turns named HTML characters into numbered ones XML understands, and drops unknown ones.
    static func xmlSafe(_ s: String) -> String {
        guard let regex, s.contains("&") else { return s }
        let ns = s as NSString
        let out = NSMutableString(string: s)
        let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
        for m in matches.reversed() {
            let name = ns.substring(with: m.range(at: 1))
            switch name {
            case "amp", "lt", "gt", "quot", "apos":
                continue
            default:
                let replacement = table[name].map { "&#\($0);" } ?? ""
                out.replaceCharacters(in: m.range, with: replacement)
            }
        }
        return out as String
    }
}
