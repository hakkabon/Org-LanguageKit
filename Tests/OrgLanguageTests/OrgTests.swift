import Foundation
import Testing
import IncrementalParsing
import LanguageTooling
@testable import OrgLanguage

struct OrgTests {
    @Test func commonProfileHasSafePreviewAndNativeTokens() async throws {
        let text = "#+TITLE: Notes 😀\n#+AUTHOR: Uffe\n\n* TODO A *bold* heading\n:PROPERTIES:\n:ID: section-one\n:END:\n\nText /italic/ with ~code~ and =literal= and [[https://example.test][a link]].\n\n- [ ] Pending\n- [X] Finished\n- [-] Partial\n\n1. First\n2. Second\n\n#+begin_src swift\nlet x = \"<script>\"\n* not a heading\n#+end_src\n\n#+begin_example\n*not bold*\n#+end_example\n"
        let session = OrgSession()
        let result = try await session.analyze(.init(text: text, revision: .init(1)), change: nil)
        #expect(result.diagnostics.isEmpty)
        #expect(result.tokens.contains { $0.classification == "keyword" && $0.range.length == 4 })
        let html = try await session.html(for: text)
        #expect(html.contains("Notes 😀</h1>"))
        #expect(html.contains("org-todo\">TODO</span>"))
        #expect(html.contains("<strong>bold</strong>"))
        #expect(html.contains("<em>italic</em>"))
        #expect(html.contains("<code>code</code>"))
        #expect(html.contains("<code>literal</code>"))
        #expect(html.contains("href=\"https://example.test\""))
        #expect(html.contains("☐ Pending") && html.contains("☑ Finished") && html.contains("◩ Partial"))
        #expect(html.contains("<ol>"))
        #expect(html.contains("&lt;script&gt;"))
        #expect(html.contains("* not a heading"))
        #expect(html.contains("*not bold*"))
        #expect(!html.contains("section-one"))
        #expect(!html.contains("#+AUTHOR"))
    }
    @Test func recoveryRepairsAreLinkedAndApplicable() async throws {
        let samples = ["Text *unfinished\n", "Text /unfinished\n", "Text ~unfinished\n", "Text =unfinished\n", "[[https://example.test][unfinished\n", "#+begin_src swift\nlet x = 1\n", "#+begin_example\nliteral\n", ":PROPERTIES:\n:ID: one\n"]
        for source in samples {
            let result = try await OrgSession().analyze(.init(text: source, revision: .init(1)), change: nil)
            #expect(!result.recoveryEdits.isEmpty, "\(source)")
            var fixed = source
            for repair in result.recoveryEdits.sorted(by: { $0.range.location > $1.range.location }) {
                #expect(result.diagnostics.contains { $0.id == repair.diagnosticID })
                if case .insert(let literal, let offset) = repair.action {
                    #expect(OrgProvider.recoveryReplacement(for: repair.action) == literal)
                    fixed = (fixed as NSString).replacingCharacters(in: .init(location: offset, length: 0), with: literal)
                }
            }
            let checked = try await OrgSession().analyze(.init(text: fixed, revision: .init(2)), change: nil)
            #expect(checked.diagnostics.isEmpty, "\(fixed): \(checked.diagnostics)")
        }
    }
    @Test func unmatchedBlocksRecoverBeforeHeadingsButMatchedBodiesStayOpaque() async throws {
        for opener in ["#+begin_src swift", "#+begin_example", ":PROPERTIES:"] {
            let source = opener + "\ntext\n* TODO Surviving section\nBody\n"
            let session = OrgSession()
            let result = try await session.analyze(.init(text: source, revision: .init(1)), change: nil)
            #expect(!result.recoveryEdits.isEmpty)
            #expect(try await session.html(for: source).contains("Surviving section</h1>"))
        }
        let matched = "#+BEGIN_SRC text\r\n:PROPERTIES:\r\n#+end_example\r\n* TODO not a heading\r\n[[bad *markup\r\n#+END_SRC\r\n"
        let session = OrgSession()
        #expect(try await session.analyze(.init(text: matched, revision: .init(1)), change: nil).diagnostics.isEmpty)
        let html = try await session.html(for: matched)
        #expect(!html.contains("<h1"))
        #expect(html.contains("[[bad *markup"))
    }
    @Test func unsupportedConstructsAreLiteralAndNeverExecute() async throws {
        let source = "#+INCLUDE: /etc/passwd\n#+CALL: run()\n| table | row |\n[[file:/etc/passwd][local]]\n[[javascript:alert(1)][unsafe]]\n<script>alert(1)</script>\n"
        let session = OrgSession()
        let result = try await session.analyze(.init(text: source, revision: .init(1)), change: nil)
        #expect(result.diagnostics.allSatisfy { $0.severity == .information })
        #expect(result.recoveryEdits.isEmpty)
        let html = try await session.html(for: source)
        #expect(html.contains("#+INCLUDE: /etc/passwd"))
        #expect(!html.contains("href="))
        #expect(html.contains("&lt;script&gt;"))
    }
    @Test func plainIdentifiersURLsAndOpaqueInlineTextDoNotProduceFalseRepairs() async throws {
        let source = "my_var and 2*3 and x=1 and https://example.test/a/b\n~*opaque /text*~ and =[[literal]]= then *bold*\nA wrapped paragraph\ncontinues here\n"
        let session = OrgSession()
        let result = try await session.analyze(.init(text: source, revision: .init(1)), change: nil)
        #expect(result.diagnostics.isEmpty)
        let html = try await session.html(for: source)
        #expect(html.contains("<code>*opaque /text*</code>"))
        #expect(html.contains("<code>[[literal]]</code>"))
        #expect(html.contains("<strong>bold</strong>"))
        #expect(html.contains("A wrapped paragraph\ncontinues here</p>"))
    }
    @Test func nativeLexicalAndParserReuseIsMeasured() async throws {
        let session = OrgSession()
        let first = SourceSnapshot(text: "* Heading\n\nOne paragraph\n\nAnother paragraph\n", revision: .init(1))
        _ = try await session.analyze(first, change: nil)
        let range = (first.text as NSString).range(of: "One")
        let change = try SourceEdit(baseRevision: first.revision, range: .init(location: range.location, length: range.length), replacement: "Changed").applying(to: first)
        let result = try await session.analyze(change.after, change: change)
        #expect(result.evidence(for: "lexing")?.strategy == .incremental)
        #expect(result.evidence(for: "parsing")?.strategy == .incremental)
    }
    @Test func unicodeSpellingAndProtocolPreviewRetainExactRanges() async throws {
        let provider = OrgProvider()
        #expect(provider.descriptor.capabilities.contains(.preview))
        let session = provider.makeToolingSession()
        let first = SourceSnapshot(text: "*é*\r\n", revision: .init(1))
        _ = try await session.analyze(first, change: nil)
        let change = try SourceEdit(baseRevision: first.revision, range: .init(location: 0, length: first.utf16Count), replacement: "*e\u{0301}*\r\n").applying(to: first)
        let result = try await session.analyze(change.after, change: change)
        let fresh = try await OrgSession().analyze(change.after, change: nil)
        #expect(result.tokens == fresh.tokens)
        let html = try #require(try await session.previewHTML(change.after))
        #expect(html.utf8.elementsEqual("<p data-source-line=\"1\"><strong>e\u{0301}</strong></p>".utf8))
    }
    @Test func seededEditsMatchFreshAnalysisAndPreview() async throws {
        var snapshot = SourceSnapshot(text: "* TODO Title 😀\r\n:PROPERTIES:\r\n:ID: one\r\n:END:\r\n\r\n- [ ] Item\r\n\r\n#+begin_src swift\r\nlet x = 1\r\n#+end_src\r\n\r\nA *bold* paragraph\r\n", revision: .init(1))
        let session = OrgSession()
        _ = try await session.analyze(snapshot, change: nil)
        var seed: UInt64 = 0x0A670
        func next(_ limit: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1; return Int((seed >> 16) % UInt64(limit)) }
        let additions = ["", "x", "😀", "\r\n", "\n", "#+end_src\n", "*", "/", "~", "=", "[[", "]]", "][", ":END:\n"]
        for _ in 0..<100 {
            let boundaries = Array(snapshot.text.indices) + [snapshot.text.endIndex]
            let start = next(boundaries.count), end = min(boundaries.count - 1, start + next(3))
            let lower = boundaries[start].utf16Offset(in: snapshot.text), upper = boundaries[end].utf16Offset(in: snapshot.text)
            let change = try SourceEdit(baseRevision: snapshot.revision, range: .init(location: lower, length: upper - lower), replacement: additions[next(additions.count)]).applying(to: snapshot)
            let incremental = try await session.analyze(change.after, change: change)
            let freshSession = OrgSession()
            let fresh = try await freshSession.analyze(change.after, change: nil)
            #expect(incremental.tokens == fresh.tokens)
            #expect(incremental.diagnostics == fresh.diagnostics)
            #expect(incremental.recoveryEdits == fresh.recoveryEdits)
            #expect(try await session.html(for: change.after.text) == freshSession.html(for: change.after.text))
            #expect(incremental.tokens.allSatisfy { $0.range.location >= 0 && $0.range.upperBound <= change.after.utf16Count })
            snapshot = change.after
        }
    }
}


extension OrgTests {
    @Test func completeOpaqueSpansDoNotLexTheirContentsAsLinksOrMarkup() async throws {
        let source = "Text ~[[unfinished link~ and =[[another unfinished link= and *bold*\nInline <script>literal</script> is escaped.\n"
        let session = OrgSession()
        let result = try await session.analyze(.init(text: source, revision: .init(1)), change: nil)
        #expect(result.diagnostics.isEmpty)
        #expect(result.recoveryEdits.isEmpty)
        let html = try await session.html(for: source)
        #expect(html.contains("<code>[[unfinished link</code>"))
        #expect(html.contains("<code>[[another unfinished link</code>"))
        #expect(html.contains("&lt;script&gt;literal&lt;/script&gt;"))
    }
}
