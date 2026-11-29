import Foundation

/// A language as tokei names and counts it.
nonisolated struct Dialect: Sendable {
    let name: String
    let syntax: Syntax
}

/// The languages tokei counts (the table is tokei 15's, for the ones a code editor meets), found by file name,
/// extension or, for a file with no extension, `#!` line. A file none of them claims is not counted in a project.
nonisolated enum Dialects {
    private typealias D = Syntax.Delimiter

    private static let quote = D("\"")
    private static let apostrophe = D("'")
    private static let tripleQuote = D("\"\"\"", multiline: true)
    private static let tripleApostrophe = D("'''", multiline: true)

    // MARK: Syntaxes

    private static let cLine = ["//"]
    private static let cBlock = [("/*", "*/")]

    /// C, C++, Objective-C, Go and Rust: `'x'` is a character, and a lone `'` is not a string.
    private static let cStyle = Syntax(line: cLine, block: cBlock, strings: [quote], charLiterals: true)
    private static let go = Syntax(line: cLine, block: cBlock, strings: [quote, D("`", escapes: false, multiline: true)],
                                   charLiterals: true)
    private static let rust = Syntax(
        line: cLine, block: cBlock, nested: true,
        strings: [D("r##\"", "\"##", escapes: false, multiline: true), D("r#\"", "\"#", escapes: false, multiline: true),
                  D("\"", multiline: true)],
        charLiterals: true)
    /// tokei reads `"` as a string that runs on past the line and has no raw strings, so `##""x"##` confuses it. Counted
    /// the same here, so the two tables agree.
    private static let swift = Syntax(line: cLine, block: cBlock, nested: true,
                                      strings: [D("\"", multiline: true)])
    private static let java = Syntax(line: cLine, block: cBlock, strings: [tripleQuote, quote, apostrophe])
    private static let kotlin = Syntax(line: cLine, block: cBlock, nested: true,
                                       strings: [tripleQuote, quote, apostrophe])
    private static let scala = Syntax(line: cLine, block: cBlock, nested: true, strings: [tripleQuote, quote])
    private static let dart = Syntax(line: cLine, block: cBlock, nested: true,
                                     strings: [tripleQuote, tripleApostrophe, quote, apostrophe])
    private static let csharp = Syntax(line: cLine, block: cBlock,
                                       strings: [D("@\"", escapes: false, multiline: true), quote, apostrophe])
    private static let javaScript = Syntax(line: cLine, block: cBlock,
                                           strings: [quote, apostrophe, D("`", multiline: true)])
    private static let php = Syntax(line: ["//", "#"], block: cBlock,
                                    strings: [D("\"", multiline: true), D("'", multiline: true)])
    private static let slashLine = Syntax(line: cLine, block: cBlock, strings: [quote, apostrophe])
    private static let xcconfig = Syntax(line: cLine)

    private static let shell = Syntax(line: ["#"], strings: [D("\"", multiline: true),
                                                              D("'", escapes: false, multiline: true)])
    /// Python's docstrings are code to tokei, so `"""` is only a string here.
    private static let python = Syntax(line: ["#"], strings: [tripleQuote, tripleApostrophe, quote, apostrophe])
    private static let ruby = Syntax(line: ["#"], block: [("=begin", "=end")],
                                     strings: [D("\"", multiline: true), D("'", multiline: true)])
    private static let hashLine = Syntax(line: ["#"], strings: [quote, apostrophe])
    private static let toml = Syntax(line: ["#"], strings: [tripleQuote, tripleApostrophe, quote,
                                                            D("'", escapes: false)])
    private static let cmake = Syntax(line: ["#"], block: [("#[[", "]]")], strings: [D("\"", multiline: true)])
    private static let ini = Syntax(line: [";", "#"])
    private static let lua = Syntax(line: ["--"], block: [("--[[", "]]")], strings: [quote, apostrophe])
    private static let sql = Syntax(line: ["--"], block: cBlock,
                                    strings: [D("'", multiline: true), quote])
    private static let haskell = Syntax(line: ["--"], block: [("{-", "-}")], nested: true, strings: [quote])
    /// tokei reads `"` and `'` in markup as strings that run on, so an apostrophe in text ("What's new") makes it
    /// count the lines up to the next quote as code. Counted the same here, so the two tables agree.
    private static let markup = Syntax(block: [("<!--", "-->")],
                                       strings: [D("\"", escapes: false, multiline: true),
                                                 D("'", escapes: false, multiline: true)])
    private static let css = Syntax(block: cBlock, strings: [quote, apostrophe])
    private static let none = Syntax()
    private static let prose = Syntax(prose: true)

    // MARK: Tables

    private static func table(_ rows: [(String, Syntax, [String])]) -> [String: Dialect] {
        var table: [String: Dialect] = [:]
        for (name, syntax, keys) in rows {
            for key in keys { table[key] = Dialect(name: name, syntax: syntax) }
        }
        return table
    }

    private static let byExtension = table([
        ("Swift", swift, ["swift"]),
        ("C", cStyle, ["c", "ec", "pgc"]),
        ("C Header", cStyle, ["h"]),
        ("C++", cStyle, ["cc", "cpp", "cxx", "c++", "pcc", "tpp"]),
        ("C++ Header", cStyle, ["hh", "hpp", "hxx", "inl", "ipp"]),
        ("Objective-C", cStyle, ["m"]),
        ("Objective-C++", cStyle, ["mm"]),
        ("Go", go, ["go"]),
        ("Rust", rust, ["rs"]),
        ("Zig", Syntax(line: cLine, strings: [quote]), ["zig"]),
        ("Java", java, ["java"]),
        ("Kotlin", kotlin, ["kt", "kts"]),
        ("Scala", scala, ["sc", "scala"]),
        ("Dart", dart, ["dart"]),
        ("C#", csharp, ["cs", "csx"]),
        ("JavaScript", javaScript, ["js", "mjs", "cjs"]),
        ("JSX", javaScript, ["jsx"]),
        ("TypeScript", javaScript, ["ts", "mts", "cts"]),
        ("TSX", javaScript, ["tsx"]),
        ("PHP", php, ["php"]),
        ("Protocol Buffers", slashLine, ["proto"]),
        ("Sass", slashLine, ["sass", "scss"]),
        ("LESS", slashLine, ["less"]),
        ("CSS", css, ["css"]),
        ("Xcode Config", xcconfig, ["xcconfig"]),
        ("Shell", shell, ["sh"]),
        ("BASH", shell, ["bash"]),
        ("Zsh", shell, ["zsh"]),
        ("Fish", shell, ["fish"]),
        ("Python", python, ["py", "pyw", "pyi"]),
        ("Ruby", ruby, ["rb"]),
        ("Rakefile", ruby, ["rake"]),
        ("Perl", hashLine, ["pl", "pm"]),
        ("Elixir", hashLine, ["ex", "exs"]),
        ("GraphQL", hashLine, ["gql", "graphql"]),
        ("YAML", hashLine, ["yaml", "yml"]),
        ("TOML", toml, ["toml"]),
        ("Just", hashLine, ["just"]),
        ("Makefile", hashLine, ["mak", "mk"]),
        ("Dockerfile", hashLine, ["dockerfile"]),
        ("CMake", cmake, ["cmake"]),
        ("INI", ini, ["ini"]),
        ("Lua", lua, ["lua", "luau"]),
        ("SQL", sql, ["sql"]),
        ("Haskell", haskell, ["hs"]),
        ("HTML", markup, ["html", "htm"]),
        ("XML", markup, ["xml"]),
        ("SVG", markup, ["svg"]),
        ("JSON", none, ["json"]),
        ("Markdown", prose, ["md", "markdown"]),
        ("MDX", prose, ["mdx"]),
        ("Plain Text", prose, ["txt", "text"]),
    ])

    /// Names tokei counts whole (lowercased). Others, like `Dockerfile.dev`, it does not.
    private static let byFilename: [String: Dialect] = [
        "justfile": Dialect(name: "Just", syntax: hashLine),
        "makefile": Dialect(name: "Makefile", syntax: hashLine),
        "gnumakefile": Dialect(name: "Makefile", syntax: hashLine),
        "dockerfile": Dialect(name: "Dockerfile", syntax: hashLine),
        "rakefile": Dialect(name: "Rakefile", syntax: ruby),
        "cmakelists.txt": Dialect(name: "CMake", syntax: cmake),
    ]

    private static let byInterpreter = table([
        ("Shell", shell, ["sh"]),
        ("BASH", shell, ["bash"]),
        ("Zsh", shell, ["zsh"]),
        ("Fish", shell, ["fish"]),
        ("Python", python, ["python", "python2", "python3"]),
        ("Ruby", ruby, ["ruby"]),
        ("Perl", hashLine, ["perl"]),
    ])

    /// What the editor's own language list adds for a single file: a name and the comment markers it knows.
    /// A project count never uses it, because tokei does not count those files.
    private static func editorFallback(_ url: URL) -> Dialect {
        guard let language = SyntaxLanguage(url: url) else { return Dialect(name: "Plain Text", syntax: prose) }
        var syntax = Syntax(line: language.lineComment.map { [$0] } ?? [],
                            block: language.blockComment.map { [($0.open, $0.close)] } ?? [],
                            strings: [quote, apostrophe])
        if language == .markdown { syntax = prose }
        return Dialect(name: language.displayName, syntax: syntax)
    }

    // MARK: Lookup

    /// The dialect tokei counts `url` as, or nil. A file with no extension may name its language in its first line.
    static func detect(url: URL, firstLine: () -> [UInt8]) -> Dialect? {
        let name = url.lastPathComponent.lowercased()
        if let dialect = byFilename[name] { return dialect }
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty { return byExtension[ext] }
        return interpreter(of: firstLine()).flatMap { byInterpreter[$0] }
    }

    /// The dialect to show for one open file: tokei's, else the editor's, else plain text.
    static func forFile(url: URL, firstLine: () -> [UInt8]) -> Dialect {
        detect(url: url, firstLine: firstLine) ?? editorFallback(url)
    }

    /// `#!/bin/bash` and `#!/usr/bin/env python3` name `bash` and `python3`.
    private static func interpreter(of line: [UInt8]) -> String? {
        guard line.starts(with: [UInt8(ascii: "#"), UInt8(ascii: "!")]) else { return nil }
        let words = String(decoding: line.dropFirst(2), as: UTF8.self)
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
        guard var program = words.first else { return nil }
        if program.split(separator: "/").last == "env" {
            guard let next = words.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return nil }
            program = next
        }
        return program.split(separator: "/").last.map(String.init)
    }
}
