//
//  Arguments.swift
//  notes
//
//  The command line, read by hand. The library has nothing to do with it: use
//  whatever parser you like in your own tool.
//

/// One run of the tool, as asked for.
struct Invocation {
    enum Command {
        case list(limit: Int?, json: Bool)
        case add(title: String)
        case export(count: Int)
        case status
        case doctor
        case version
        case help
    }

    struct Failure: Error {
        let message: String
    }

    let command: Command
    let noLaunch: Bool

    static let usage = """
        usage: notes list [--limit <n>] [--json]
               notes add <title>
               notes export <count>
               notes status
               notes doctor
               notes --version
        option: --no-launch   do not start Notes when it is not running
        """

    init(_ arguments: [String]) throws(Failure) {
        var words: [String] = []
        var noLaunch = false
        var json = false
        var limit: Int?
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            switch argument {
            case "--no-launch": noLaunch = true
            case "--json": json = true
            case "--limit":
                guard let value = rest.popFirst().flatMap(Int.init) else {
                    throw Failure(message: "--limit needs a number")
                }
                limit = value
            // Everything after it is a word, so that a title may start with a hyphen.
            case "--":
                words += rest
                rest = []
            case "--version", "--help": words.append(argument)
            case _ where argument.hasPrefix("-") && argument.count > 1:
                throw Failure(message: "unknown option \(argument)")
            default: words.append(argument)
            }
        }
        self.noLaunch = noLaunch

        let command: Command
        switch words.first {
        case "list" where words.count == 1: command = .list(limit: limit, json: json)
        case "add" where words.count == 2: command = .add(title: words[1])
        case "export" where words.count == 2:
            guard let count = Int(words[1]) else { throw Failure(message: "export needs a number") }
            command = .export(count: count)
        case "status" where words.count == 1: command = .status
        case "doctor" where words.count == 1: command = .doctor
        case "--version" where words.count == 1: command = .version
        case "--help" where words.count == 1: command = .help
        case nil: throw Failure(message: "no command")
        default: throw Failure(message: "cannot read “\(words.joined(separator: " "))”")
        }
        if case .list = command {} else if json || limit != nil {
            throw Failure(message: "--json and --limit belong to list")
        }
        self.command = command
    }
}
