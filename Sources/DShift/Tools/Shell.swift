import Foundation
import os

/// Decides which shell commands memory search may run. The gate matters because the model also reads screen
/// content, which may contain injected instructions. Allowed: a pipeline of allowlisted read-only programs with
/// allowlisted flags, relative paths, and no redirection, substitution, or chaining.
///
/// The model's text never reaches bash. It is split into words here, each word is checked, and the command is rebuilt
/// with every word quoted. Checking the original string and then letting bash parse it again is unsafe, because any
/// difference between the two parsers (`.""./`, `-ex""ec`, a CRLF) becomes a way around the checks.
enum ShellPolicy {
    private struct Program {
        /// Single-letter flags that take no value and can be combined, as in `-rni`.
        var letters = ""
        /// Single-letter flags followed by a value, as in `-A3` or `-A 3`. Only for programs that accept `-A3`: `tree`
        /// would read the rest of the word as more flags, so its flags are whole words.
        var valueLetters = ""
        /// Whole-word flags, compared without any `=value`.
        var words: Set<String> = []
        var allowsNumericFlag = false
        /// False when the program matches patterns itself, so `find . -name *.md` means what it looks like.
        var expandsGlobs = true
    }

    private static let grep = Program(
        letters: "acEFGHhIiLlnoPqrsvwxR", valueLetters: "ABCem",
        words: [
            "--ignore-case", "--line-number", "--recursive", "--include", "--exclude", "--exclude-dir", "--count",
            "--word-regexp", "--fixed-strings", "--extended-regexp", "--files-with-matches", "--context",
            "--after-context", "--before-context", "--max-count", "--invert-match", "--only-matching", "--color",
            "--regexp", "--no-filename", "--with-filename",
        ], allowsNumericFlag: true)

    private static let programs: [String: Program] = [
        "rg": Program(
            letters: "cFHhIilNnoPpqSsUuvwx.", valueLetters: "ABCegmtTd",
            words: [
                "--ignore-case", "--smart-case", "--case-sensitive", "--line-number", "--no-line-number", "--files",
                "--files-with-matches", "--files-without-match", "--glob", "--iglob", "--type", "--hidden",
                "--no-ignore", "--heading", "--no-heading", "--count", "--count-matches", "--word-regexp",
                "--fixed-strings", "--context", "--after-context", "--before-context", "--max-count", "--max-depth",
                "--sort", "--sortr", "--color", "--only-matching", "--invert-match", "--multiline", "--regexp",
                "--no-filename", "--with-filename", "--column", "--trim", "--no-messages",
            ]),
        "grep": grep, "egrep": grep, "fgrep": grep,
        "find": Program(
            words: [
                "-name", "-iname", "-path", "-ipath", "-type", "-maxdepth", "-mindepth", "-size", "-mtime", "-mmin",
                "-newer", "-print", "-print0", "-not", "-o", "-or", "-a", "-and", "-empty", "-prune", "-ls",
            ], allowsNumericFlag: true, expandsGlobs: false),
        "ls": Program(letters: "1AaCFGghlmnopRrSsTtuUx"),
        "cat": Program(letters: "benstv"),
        "head": Program(letters: "q", valueLetters: "nc", allowsNumericFlag: true),
        "tail": Program(letters: "qr", valueLetters: "nc", allowsNumericFlag: true),
        "wc": Program(letters: "clmwL"),
        "tree": Program(
            letters: "aCDdfhinpst", words: ["-L", "-P", "-I", "--noreport", "--dirsfirst", "--prune"]),
        "file": Program(letters: "bhI"),
        "stat": Program(letters: "lnqrsx", valueLetters: "ft"),
    ]
    private static let forbidden = Set(";&`$<>\\(){}".unicodeScalars)
    private static let globs = Set("*?[]".unicodeScalars)

    static func isReadOnlyWithinFolder(_ command: String) -> Bool { sanitized(command) != nil }

    /// The command rebuilt for bash, or nil if any part of it isn't allowed.
    static func sanitized(_ command: String) -> String? {
        guard let pipeline = parse(command) else { return nil }
        var stages: [String] = []
        for words in pipeline {
            guard let name = words.first, !name.hasGlob, let program = programs[name.text] else { return nil }
            var isPattern = false
            for word in words.dropFirst() {
                guard isInsideFolder(word), isPattern || isAllowedFlag(word.text, for: program) else { return nil }
                isPattern = !isPattern && takesPatternNext(word.text, program)
            }
            stages.append(words.map { $0.quoted(expandingGlobs: program.expandsGlobs) }.joined(separator: " "))
        }
        return stages.joined(separator: " | ")
    }

    /// One argument after quote removal. Glob characters stay marked, since only unquoted ones may expand.
    private struct Word {
        var scalars: [(scalar: Unicode.Scalar, isGlob: Bool)] = []

        var text: String { String(String.UnicodeScalarView(scalars.map(\.scalar))) }
        var hasGlob: Bool { scalars.contains(where: \.isGlob) }

        /// Everything but live globs in single quotes. A leading glob gets `./`, so it can't expand to a file whose
        /// name looks like a flag. Flags never expand.
        func quoted(expandingGlobs: Bool) -> String {
            let expands = expandingGlobs && scalars.first?.scalar != "-"
            var result = expands && scalars.first?.isGlob == true ? "./" : ""
            for (scalar, isGlob) in scalars {
                if scalar == "'" {
                    result += "\"'\""
                } else if isGlob && expands {
                    result.unicodeScalars.append(scalar)
                } else {
                    result += "'\(scalar)'"
                }
            }
            return result.isEmpty ? "''" : result.replacingOccurrences(of: "''", with: "")
        }
    }

    private static func parse(_ command: String) -> [[Word]]? {
        var pipeline: [[Word]] = [[]]
        var word: Word?
        var quote: Unicode.Scalar?
        // Scalars, not Characters: "\r\n" and a symbol with a combining mark are each a single Character that doesn't
        // equal the byte bash acts on.
        var previous: Unicode.Scalar = " "
        for scalar in command.unicodeScalars {
            // A mark on a symbol would also hide that symbol from the String checks below.
            let isMarkOnSymbol =
                scalar.properties.isGraphemeExtend && previous.isASCII && !previous.properties.isAlphabetic
            previous = scalar
            guard !isMarkOnSymbol, !forbidden.contains(scalar), scalar.value >= 0x20, scalar.value != 0x7F,
                scalar == " " || !scalar.properties.isWhitespace
            else { return nil }
            if let open = quote {
                if scalar == open { quote = nil } else { word?.scalars.append((scalar, false)) }
            } else if scalar == "'" || scalar == "\"" {
                quote = scalar
                word = word ?? Word()
            } else if scalar == " " || scalar == "|" {
                if let finished = word { pipeline[pipeline.count - 1].append(finished) }
                word = nil
                if scalar == "|" { pipeline.append([]) }
            } else {
                word = word ?? Word()
                word?.scalars.append((scalar, globs.contains(scalar)))
            }
        }
        guard quote == nil else { return nil }
        if let word { pipeline[pipeline.count - 1].append(word) }
        return pipeline
    }

    /// True for `-e` and `--regexp`, whose next word is a pattern even if it starts with a dash, as list items do.
    private static func takesPatternNext(_ text: String, _ program: Program) -> Bool {
        if text == "--regexp" { return true }
        guard program.valueLetters.contains("e"), text.hasPrefix("-"), !text.hasPrefix("--") else { return false }
        return text.last == "e" && text.dropFirst().dropLast().allSatisfy(program.letters.contains)
    }

    private static func isInsideFolder(_ word: Word) -> Bool {
        let text = word.text
        // "://" keeps a refused or failed command from echoing a link the model made up, which web_fetch would open.
        guard !text.hasPrefix("/"), !text.contains("~"), !text.contains(".."), !text.contains("=/"),
            !text.contains(":/")
        else { return false }
        // An unquoted `.?` or `.*` expands to `..`.
        for component in word.scalars.split(whereSeparator: { $0.scalar == "/" })
        where component.first?.scalar == "." && component.contains(where: \.isGlob) {
            return false
        }
        return true
    }

    private static func isAllowedFlag(_ text: String, for program: Program) -> Bool {
        // `tail` reads `+1f` as flags.
        guard !text.hasPrefix("+") else { return false }
        guard text.hasPrefix("-"), text != "-", text != "--" else { return true }
        guard !text.contains("/") else { return false }
        if program.words.contains(String(text.prefix { $0 != "=" })) { return true }
        if program.allowsNumericFlag, text.dropFirst().allSatisfy(\.isNumber) { return true }
        for letter in text.dropFirst() {
            if program.valueLetters.contains(letter) { return true }
            if !program.letters.contains(letter) { return false }
        }
        return true
    }
}

enum ShellRunner {
    private static let timeout: TimeInterval = 20
    private static let maxOutputChars = 30_000
    /// Enough for `maxOutputChars` of any UTF-8 text.
    private static let maxOutputBytes = maxOutputChars * 4

    /// Runs a `ShellPolicy.sanitized` command with bash in `directory`, merging stdout and stderr, and appends the exit
    /// status. Cancelling the calling task kills it.
    static func run(_ command: String, in directory: URL) async -> String {
        let process = Process()
        let isCancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await Task.detached {
                execute(process, command, in: directory, isCancelled: { isCancelled.withLock { $0 } })
            }.value
        } onCancel: {
            isCancelled.withLock { $0 = true }
            killTree(process)
        }
    }

    private static func execute(_ process: Process, _ command: String, in directory: URL, isCancelled: () -> Bool)
        -> String
    {
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["--noprofile", "--norc", "-c", command]
        process.currentDirectoryURL = directory
        // Only what the programs need: no API keys, and no BASH_ENV or RIPGREP_CONFIG_PATH to change what runs.
        process.environment = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(),
            "LANG": "en_US.UTF-8",
        ]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return "Failed to start bash: \(error.localizedDescription)"
        }
        // A cancel that came before the launch had nothing to kill.
        if isCancelled() { killTree(process) }
        let killer = DispatchWorkItem { killTree(process) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        var data = Data()
        while data.count < maxOutputBytes {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        let isOverLimit = data.count >= maxOutputBytes
        if isOverLimit { killTree(process) }
        process.waitUntilExit()
        killer.cancel()

        var output = String(decoding: data, as: UTF8.self)
        if isOverLimit || output.count > maxOutputChars {
            output = String(output.prefix(maxOutputChars)) + "\n(output truncated)"
        }
        let status =
            if isOverLimit {
                "stopped at the output limit"
            } else if process.terminationReason == .uncaughtSignal {
                "killed: timed out after \(Int(timeout))s or cancelled"
            } else {
                "exit \(process.terminationStatus)"
            }
        return (output.isEmpty ? "(no output)" : output) + "\n[\(status)]"
    }

    /// The whole tree, because a surviving child would hold the pipe open and block the read forever.
    private static func killTree(_ process: Process) {
        guard process.isRunning else { return }
        let root = process.processIdentifier
        (CodexProcessTree.descendants(of: root) + [root]).forEach { kill($0, SIGKILL) }
    }
}
