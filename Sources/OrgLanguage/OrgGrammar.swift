import Foundation
import Grammar
import IncrementalParsing
import LanguageTooling
import Lexer
import LL_Parsing
import Parser

/// This adapter only loads executable grammar artifacts and projects their
/// native trees/recovery data. It contains no predictive parsing algorithm.
final class OrgGrammar {
    let parser: LLParser
    let terminals: [String: Terminal]
    let specification: LexicalSpecification
    init(_ resource: String) {
        do {
            // SwiftPM builds use a command-line resource layout. Installed Apple apps
            // carry package bundles in their resource directory instead.
            let packaged = Bundle.main.resourceURL?.appendingPathComponent("Org-LanguageKit_OrgLanguage.bundle")
            let resources = packaged.flatMap(Bundle.init(url:)) ?? Bundle.module
            let url = resources.url(forResource: resource, withExtension: "grammar")!
            let reader = GrammarParser(grammar: try String(contentsOf: url, encoding: .utf8), reportsDiagnostics: false)
            let syntax = reader.parse()
            precondition(reader.diagnostics.isEmpty, "Invalid bundled \(resource) grammar: \(reader.diagnostics)")
            let lowered = StandardNotation().rewriteToStandardNotation(syntax: syntax)
            let grammar = Grammar(productions: lowered.0, start: .init(name: lowered.start), lexicalTokens: lowered.lexical)
            parser = LLParser(grammar: grammar)
            terminals = grammar.lexicalTokens
            specification = reader.lexicalSpecification
        } catch { preconditionFailure("Cannot load bundled Org grammar: \(error)") }
    }
    func makeLexer() -> GrammarIncrementalTokenizer {
        do { return RestartAndConvergeTokenizer(scanner: try GrammarDrivenLexer(specification: specification, restartPolicy: .lineStart)) }
        catch { preconditionFailure("Invalid bundled lexical definition: \(error)") }
    }
    func boundary(_ scope: String, _ opening: String, _ closing: String, sync: [String] = []) -> LLRecoveryBoundary {
        .init(scope: .init(name: scope), opening: terminals[opening]!, closing: terminals[closing]!,
              synchronization: sync.compactMap { terminals[$0] } + [.meta(.eof)])
    }
    func diagnostics(_ result: LLParseResult, source: String, prefix: String) -> [LanguageProviderDiagnostic] {
        result.diagnostics.enumerated().map { index, diagnostic in
            let range = diagnostic.range.map { NSRange($0, in: source) } ?? NSRange(location: source.utf16.count, length: 0)
            let labels = ["STAR": "'*'", "SLASH": "'/'", "TILDE": "'~'", "EQUAL": "'='", "CLOSE": "']]'",
                          "END_SRC": "'#+end_src'", "END_EXAMPLE": "'#+end_example'", "END_PROPS": "':END:'",
                          "TEXT": "text", "HEADING": "a heading", "PROPERTY": "a property"]
            let expected = diagnostic.expected.map { terminal in
                labels[terminals.first(where: { $0.value == terminal })?.key ?? ""] ?? "valid content"
            }
            return .init(id: "\(prefix).\(index)", severity: .warning,
                message: "Incomplete Org construct; expected " + expected.joined(separator: ", "),
                range: .init(location: range.location, length: range.length), expected: expected)
        }
    }
    func repairs(_ result: LLParseResult, stream: OrgTokenStream, source: String, prefix: String) -> [LanguageProviderRecoveryEdit] {
        let literals = ["END_SRC": "#+end_src", "END_EXAMPLE": "#+end_example", "END_PROPS": ":END:",
                        "STAR": "*", "SLASH": "/", "TILDE": "~", "EQUAL": "=", "CLOSE": "]]"]
        return result.recoveryEdits.compactMap { repair in
            guard case .insert(let terminal, let position) = repair, stream.tokens.indices.contains(position),
                  let category = terminals.first(where: { $0.value == terminal })?.key,
                  var spelling = literals[category] else { return nil }
            let offset = stream.tokens[position].range.lowerBound
            let index = result.diagnostics.firstIndex { issue in
                let location = issue.range.map { NSRange($0, in: source).location } ?? source.utf16.count
                return location == offset && issue.expected.contains(terminal)
            }
            guard let index else { return nil }
            if ["END_SRC", "END_EXAMPLE", "END_PROPS"].contains(category) {
                let text = source as NSString
                let newline = source.contains("\r\n") ? "\r\n" : "\n"
                let needsBreak = offset > 0 && ![10, 13].contains(text.character(at: offset - 1))
                spelling = (needsBreak ? newline : "") + spelling + newline
            }
            return .init(action: .insert(terminal: spelling, atUTF16Offset: offset), diagnosticID: "\(prefix).\(index)")
        }
    }

    /// Iterative traversal avoids adding a host recursion limit to LL's trees.
    /// A selected rule is a projection unit: do not also emit its descendants.
    static func nodes(named name: String, in tree: ParseTree?, source: String) -> [(String, Range<Int>)] {
        var stack = tree.map { [$0] } ?? []
        var result: [(String, Range<Int>)] = []
        while let node = stack.popLast() {
            guard case .node(let rule, let children) = node else { continue }
            if rule.name == name {
                var leaves = children
                var start: Int?, end: Int?
                while let child = leaves.popLast() {
                    switch child {
                    case .node(_, let nested): leaves += nested
                    case .leaf(let range):
                        guard !range.isEmpty else { continue }
                        let ns = NSRange(range, in: source)
                        start = min(start ?? ns.location, ns.location)
                        end = max(end ?? NSMaxRange(ns), NSMaxRange(ns))
                    case .empty: break
                    }
                }
                if let start, let end {
                    let kind = children.compactMap { child -> String? in
                        if case .node(let kind, _) = child { return kind.name }; return nil
                    }.first ?? name
                    result.append((kind, start..<end))
                }
            } else { stack += children.reversed() }
        }
        return result
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    func projectInline(_ source: String) -> InlineProjection {
        var lexer = makeLexer()
        let lexed = lexer.tokenize(snapshot: .init(text: source, revision: .init(1)), change: nil)
        let stream = OrgTokenStream(source: source, tokens: lexed.output.tokens, terminals: terminals)
        var session = LLParseSession()
        let parsed = session.parse(parser: parser, stream: stream, boundaries: [
            boundary("Strong", "STAR", "STAR"), boundary("Emphasis", "SLASH", "SLASH"),
            boundary("OpenCode", "TILDE", "TILDE"), boundary("OpenVerbatim", "EQUAL", "EQUAL"),
            boundary("Link", "LINK_START", "CLOSE")])
        let text = source as NSString
        var html = "", cursor = 0
        var tokens: [LanguageProviderToken] = []
        var notices: [LanguageProviderDiagnostic] = []
        for (kind, range) in Self.nodes(named: "Part", in: parsed.tree, source: source) {
            if range.lowerBound > cursor { html += Self.escape(text.substring(with: NSRange(location: cursor, length: range.lowerBound - cursor))) }
            let raw = text.substring(with: NSRange(location: range.lowerBound, length: range.count))
            var body = raw
            if ["Strong", "Emphasis", "Code", "Verbatim"].contains(kind) {
                let marker: Character = kind == "Strong" ? "*" : kind == "Emphasis" ? "/" : kind == "Code" ? "~" : "="
                body = String(raw.dropFirst())
                if body.last == marker { body.removeLast() }
                let tag = kind == "Strong" ? "strong" : kind == "Emphasis" ? "em" : "code"
                html += "<\(tag)>\(Self.escape(body))</\(tag)>"
                tokens.append(.init(range: .init(range.lowerBound, range.upperBound), classification: kind == "Strong" ? "strong" : kind == "Emphasis" ? "emphasis" : "code"))
            } else if kind == "Link" {
                var content = String(raw.dropFirst(2))
                if content.hasSuffix("]]") { content.removeLast(2) }
                let fields = content.components(separatedBy: "][")
                let target = fields[0], label = fields.count > 1 ? fields.dropFirst().joined(separator: "][") : target
                if let url = URL(string: target), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil {
                    html += "<a href=\"\(Self.escape(target))\">\(Self.escape(label.isEmpty ? target : label))</a>"
                } else {
                    // File/internal links remain source text until a shared,
                    // explicitly scoped document-resolution policy is added.
                    html += Self.escape(raw)
                    notices.append(.init(id: "profile.link.\(range.lowerBound)", severity: .information,
                        message: "Only HTTP(S) links are resolved by the initial Org profile", range: .init(range.lowerBound, range.upperBound)))
                }
                tokens.append(.init(range: .init(range.lowerBound, range.upperBound), classification: "link"))
            } else { html += Self.escape(raw) }
            cursor = range.upperBound
        }
        if cursor < text.length { html += Self.escape(text.substring(from: cursor)) }
        return .init(html: html, tokens: tokens, diagnostics: diagnostics(parsed, source: source, prefix: "syntax") + notices,
                     repairs: repairs(parsed, stream: stream, source: source, prefix: "syntax"))
    }
}

struct InlineProjection {
    let html: String
    let tokens: [LanguageProviderToken]
    let diagnostics: [LanguageProviderDiagnostic]
    let repairs: [LanguageProviderRecoveryEdit]
}

struct OrgTokenStream: TokenStream {
    let source: String
    let tokens: [GrammarLexicalToken]
    let terminals: [String: Terminal]
    private let categories: [String]

    init(source: String, tokens: [GrammarLexicalToken], terminals: [String: Terminal]) {
        self.source = source; self.tokens = tokens; self.terminals = terminals
        let endings = ["BEGIN_SRC": "END_SRC", "BEGIN_EXAMPLE": "END_EXAMPLE", "PROPERTIES": "END_PROPS"]
        var remaining = Dictionary(uniqueKeysWithValues: endings.values.map { ending in
            (ending, tokens.filter { $0.kind == ending }.count)
        })
        var block: String?
        var inline: String?
        categories = tokens.map { token in
            let kind = token.kind
            if ["HEADING", "TODO_HEADING"].contains(kind), let end = block, remaining[end] == 0 { block = nil }
            if remaining[kind] != nil { remaining[kind]! -= 1 }
            if let end = block {
                if kind == end { block = nil; return kind }
                if ["HEADING", "TODO_HEADING", "BLANK"].contains(kind) { return kind }
                if end == "END_PROPS" && kind == "PROPERTY" { return kind }
                return "TEXT"
            }
            if let ending = endings[kind] { block = ending; return kind }
            // Opaque inline content must not affect another delimiter's native
            // pairing index. Grammar still consumes the exact original ranges.
            if let end = inline {
                if kind == end { inline = nil; return kind }
                if end == "CLOSE" && kind == "SEPARATOR" { return kind }
                return kind == "NEWLINE" ? kind : "TEXT"
            }
            if kind == "TILDE" || kind == "EQUAL" { inline = kind }
            if kind == "LINK_START" { inline = "CLOSE" }
            return kind
        }
    }

    var count: Int { tokens.count }
    func terminal(at position: Int) -> (terminal: Terminal, range: Range<String.Index>) {
        let token = tokens[position]
        return (token.isEndOfInput ? .meta(.eof) : terminals[categories[position]]!,
            String.Index(utf16Offset: token.range.lowerBound, in: source)..<String.Index(utf16Offset: token.range.upperBound, in: source))
    }
}
