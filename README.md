# Org-LanguageKit

A grammar-native Org authoring profile for Swift language-service consumers. Uses Grammar, Lexer, LL-Parsing, IncrementalParsing and Language-Tooling; has no editor/UI dependency. Swift 6.1, macOS 13 and iOS 16.

## Initial profile

- Star headings of any depth; the fixed TODO/DONE states.
- `#+TITLE`, `#+AUTHOR`, `#+DATE` and `#+LANGUAGE` metadata.
- Flat bullet/numbered lists and `[ ]`, `[X]`, `[-]` checkbox states.
- `:PROPERTIES:` drawers containing property fields, closed by `:END:`.
- Single-line, single-level `*bold*`, `/italic/`, `~code~` and `=verbatim=`.
- Bracket links with optional labels; only HTTP(S) destinations become preview links.
- `#+begin_src`/`#+end_src` and `#+begin_example`/`#+end_example` blocks. Contents stay opaque to markup. Header arguments remain source data and are never executed.
- Line comments; wrapped paragraph lines share one preview paragraph.

This is not a full Emacs Org implementation. Agenda/scheduling, custom TODO workflows, tables, nested lists, citations, footnotes, internal/file link resolution, nested inline styles and Babel execution are deferred. Recognized unsupported directives/tables/nested bullets and unresolved link schemes receive information notices and remain literal. Property drawers and ordinary metadata remain editable but are omitted from preview; malformed drawer contents remain visible as literal text.

## Grammar and recovery ownership

`Resources/Org.grammar` and `OrgInline.grammar` hold the executable lexical and BNF definitions. Grammar reads them; Lexer owns restart/convergence; LL-Parsing builds the native trees, reuses accepted rules, and produces delimiter recovery. The kit projects those trees into tokens, linked diagnostic/fix data and escaped HTML. It does not implement another lexer or predictive parser.

Matched source/example blocks preserve headings and markup inside them. An unmatched block/drawer can recover before a following heading. Fixes insert literal inline closers, `#+end_src`, `#+end_example` or `:END:`; category words and speculative deletions are never offered as fixes. CRLF documents retain CRLF repairs.

`OrgProvider` supplies source services through the common provider interface. `OrgSession.html(for:)` and the provider's `previewHTML` serve preview/export from the same grammar projection. ModEdit initially uses source editing plus preview; hybrid rendered editing is deferred.

Native block lexer/parser state survives edits. Inline projections are reused by exact UTF-8 content, avoiding stale UTF-16 ranges for canonically equivalent Unicode spellings. Current-document traversal and output projection remain document-wide work; reuse metrics do not imply sublinear total latency or persistent public CST identities.

## Validation

Run `swift test --jobs 2`. Tests cover the supported profile, literal recovery fixes, opaque content, unsupported constructs, Unicode/CRLF boundaries, native reuse evidence and a seeded 100-edit incremental-versus-fresh campaign. Small authoring/recovery documents are in `Tests/Fixtures`.
