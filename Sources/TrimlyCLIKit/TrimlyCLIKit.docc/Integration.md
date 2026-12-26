# Adding a command-line tool to an app

The targets, settings and code an app and its tool need.

## Overview

The finished app looks like this:

```text
Notes.app/Contents/
  MacOS/Notes                           the app
  Helpers/notes                         the tool
  Frameworks/TrimlyCLIKit.framework     one copy, loaded by both
```

`Examples/Notes` in the repository is such a project. To build it, copy
`Local.xcconfig.example` to `Local.xcconfig`, fill in your Team ID and, if you
like, another identifier prefix.

In your own project, five values are yours to choose: the app's bundle
identifier, the tool's identifier, the group's suffix, the tool's name, and the
command names. Wherever this article says `com.example.Notes`,
`com.example.Notes.CLI`, `Notes` or `notes`, put your own.

## The tool target

1. Add a target of the kind macOS, Command Line Tool.
2. Set these build settings on it:

```text
PRODUCT_BUNDLE_IDENTIFIER = com.example.Notes.CLI
GENERATE_INFOPLIST_FILE = YES
CREATE_INFOPLIST_SECTION_IN_BINARY = YES
MARKETING_VERSION = (the app's)
CURRENT_PROJECT_VERSION = (the app's)
ENABLE_HARDENED_RUNTIME = YES
LD_RUNPATH_SEARCH_PATHS = @executable_path/../Frameworks
SKIP_INSTALL = YES
```

The runpath is written for the place the tool will have: from `Contents/Helpers`
it leads to `Contents/Frameworks`. `SKIP_INSTALL` keeps the bare tool out of an
archive.

## The package

Add `https://github.com/zshbleaker/TrimlyCLIKit` to the project, and the product
`TrimlyCLIKit` to both targets:

- the app: **Embed & Sign**. It is the only target that embeds it.
- the tool: **Do Not Embed**. It has no `Frameworks` folder of its own.

The app's runpath is `@executable_path/../Frameworks` as well.

## Putting the tool into the app

On the app target, add a Copy Files build phase with the destination **Wrapper**
and the subpath `Contents/Helpers`, add the tool to it with **Code Sign On Copy**,
and make the app depend on the tool target.

The tool only works from there. It finds its app from its own real path,
`…/X.app/Contents/Helpers/x`.

## Entitlements

App and tool get the same two:

```xml
<key>com.apple.security.app-sandbox</key>
<true/>
<key>com.apple.security.application-groups</key>
<array>
    <string>$(DEVELOPMENT_TEAM).Notes</string>
</array>
```

The group's name is the Team ID, a dot and the suffix you pass to
``CLIConfiguration/AppGroup/teamPrefixed(_:)``. macOS grants such a group on the
signature alone, so a tool without a provisioning profile can use it. Keep the
suffix short: the whole path of the socket may have 103 bytes, and the home
directory is part of it.

## Shared declarations

Put the configuration and the commands into files that are members of both
targets. Keep them free of the app's own types: each target compiles them into a
module of its own, and only encoded messages travel between the two.

```swift
let config = CLIConfiguration(
    appIdentifier: "com.example.Notes",
    cliIdentifier: "com.example.Notes.CLI",
    appGroup: .teamPrefixed("Notes")
)

struct ListNotes: CLICommand {
    static let name = "notes.list"
    struct Input: Codable, Sendable { let limit: Int }
    struct Note: Codable, Sendable { let id: String, title: String }
    typealias Output = [Note]
}

struct ExportNotes: CLICommand {
    static let name = "notes.export"
    struct Input: Codable, Sendable { let folder: String }
    struct Progress: Codable, Sendable { let done: Int, total: Int }
    struct Output: Codable, Sendable { let exported: Int, isComplete: Bool }
}
```

If a target has Default Actor Isolation set to `MainActor`, mark these
declarations `nonisolated`.

## The app

Call ``CLILaunch/prepare(_:)`` first thing in `main`, before SwiftUI or AppKit
builds a window, and keep the result:

```swift
let prepared = CLILaunch.prepare(config)
```

Do not call it in the host app of a unit test, which would take the endpoint from
the real app.

When ``PreparedHost/mode`` is ``LaunchMode/background``, the tool started the app.
The library only tells you; showing no window and no Dock icon until a person
opens the app is the app's work. So is quitting when nobody needs it
(``CLIServer/activity`` counts the connections).

Then make the server, register every command and start:

```swift
let server = CLIServer(prepared)
```

```swift
// A service on the main actor.
try server.handle(ExportNotes.self) { @MainActor input, context in
    await exporter.export(to: input.folder, context: context)
}
// An actor.
try server.handle(ListNotes.self) { input, context in
    try await notes.list(limit: input.limit)
}
try server.start()
```

Keep the server as long as the app runs: it stops when it is released. Call
``CLIServer/stop()`` when the app quits. ``CLIServer/isEnabled`` is for a switch in
the app's settings.

Only one copy of the app serves at a time. What only that copy may touch, such as a
journal of unfinished work, is taken up in ``CLIServer/start(preparing:)``. It runs
when this copy gets to serve, before the first command. That can be at once, or
hours later when another copy has quit:

```swift
try server.start(preparing: {
    // Until now another copy of the app may have been writing to it.
    await journal.closeUnfinishedEntries()
})
```

If it throws, the app does not serve, reports a
``ServerEvent/cannotServe(_:)`` and tries again after a while.

While the service is switched off, every command is refused with
`service-disabled`. A command that tells how things stand can be an exception:

```swift
struct ShowStatus: CLICommand {
    static let name = "notes.status"
    static let isAnsweredWhileDisabled = true
    struct Input: Codable, Sendable {}
    struct Output: Codable, Sendable { let isOn: Bool, noteCount: Int }
}
```

Every command is open to whoever may run the tool. Check in the handler what the
app allows, and register commands that change something only if you mean to.

To refuse with a code of your own, throw a ``CLICommandError``:

```swift
throw CLICommandError(
    code: "invalid-limit", message: "The limit must be at least 1.", recovery: "Leave it out to see all notes."
)
```

An error can carry a value beside its texts, for scripts and for the tool's own
logic. Declare its type next to the command:

```swift
/// Goes with the code `title-taken`.
struct TakenTitle: Codable, Sendable { let noteID: String }
```

```swift
throw CLICommandError(
    code: "title-taken", message: "There is a note with this title.",
    details: TakenTitle(noteID: "\(index + 1)")
)
```

## Errors in the tool's own words

The messages of the library are in English and name no product. A tool that writes
its own decides by ``CLIError/stage`` and ``CLIError/code``, and finds the values
for its sentence in the error:

```swift
switch error.code {
case "title-taken":
    if let taken = error.details(as: TakenTitle.self) { return "Note \(taken.noteID) has this title." }
case "app-version-mismatch":
    let tool = CLIVersion.ofRunningTool()?.description ?? "unknown"
    let app = error.app?.version?.description ?? "unknown"
    return "This tool is \(tool), the running app is \(app). Quit the app and try again."
case "different-app-copy":
    if case .differentAppInstance(let path)? = error.underlyingError as? TransportError {
        return "Quit the copy of the app at \(path) and try again."
    }
default: break
}
```

- ``CLIError/details(as:)``: what the app put into its ``CLICommandError``. For
  `output-too-large` it is the library's, an object with `bytes` and `limit`.
- ``CLIError/app``: what the app said about itself, in every error that came after
  it answered.
- ``CLIError/underlyingError``: a ``LaunchError`` with the time that ran out, a
  ``TransportError`` with the path of the other copy or the number of a system
  error, an ``ExchangeError`` or an ``EndpointError``.

## A long command

The handler reports where it stands and stops when it is cancelled:

```swift
func export(to folder: String, context: CLIContext<ExportNotes>) async -> ExportNotes.Output {
    while exported < total, !context.isCancelled {
        exported += 1
        context.report(.init(done: exported, total: total))
        await pause()
    }
    return .init(exported: exported, isComplete: exported == total)
}
```

The tool starts it, gets a ``CLICall``, and asks to stop on the first Ctrl-C while
it goes on waiting for the answer. The signal handling is the tool's own:

```swift
let call = try await client.start(ExportNotes.self, input: .init(folder: "/tmp")) { progress in
    terminal.append("\(progress.done) of \(progress.total)")
}
// The first Ctrl-C asks the app to stop. Its answer is still worth waiting for.
interrupts.onFirstInterrupt { call.requestCancellation() }
return try await call.value()
```

The handler's task is cancelled in two cases, and what it returns is only sent in
the first: the tool asked it to stop and waits, or the tool is gone. If the work
belongs to the app and is to go on without a tool, ask
``CLIContext/isToolWaiting`` which one it is:

```swift
await withTaskCancellationHandler {
    // Waits for the end also when this task is cancelled.
    await export.value
} onCancel: {
    if context.isToolWaiting { export.cancel() }
}
```

`export` is a `Task` of the app that cannot fail; waiting for the value of one goes
on when the waiting task is cancelled. Until the handler returns, the connection
counts in ``CLIServer/activity``, so an app that quits when it is idle stays.

A tool that waits for work without reports has to allow for the silence with
`replyTimeout`, which is set for each command.

A sandboxed app may not be allowed to open a path the tool names. Passing a path
grants no access.

## A command that is safe to repeat

When the connection is lost after a command was sent, nobody knows whether it was
carried out (``CLIError/Outcome/unknown``). A tool can choose the id of its request
and send the same one again:

```swift
let requestID = UUID()
do {
    return try await client.send(AddNote.self, input: .init(title: title), requestID: requestID)
} catch where error.outcome == .unknown {
    // The app knows this id if it did the work.
    return try await client.send(AddNote.self, input: .init(title: title), requestID: requestID)
}
```

The library runs the handler for every request it gets. Recognizing the id is the
handler's part, which has it as ``CLIContext/requestID``:

```swift
// Asked again, because the tool did not hear the answer.
if let note = added[requestID] { return note }
```

If a person or a script can choose the id, compare the input as well: the same id
may come with another one.

## The version

By default a tool only works with an app of the same `CFBundleShortVersionString`
and `CFBundleVersion` (``CLIVersionPolicy/sameBuild``). The library reads the
tool's from the `__TEXT,__info_plist` section of its executable. A tool that
prints its own version gets the same one from ``CLIVersion/ofRunningTool()``:
`Bundle.main` finds no `Info.plist` when the tool was started through a symbolic
link.

After an update the old app can still be running. The tool refuses it until it has
quit, mostly with `different-app-copy` or `app-rejected`: the files of the running
app were moved or are gone, and the signature is checked before the version. Tell
people to quit the app when they see one of these codes, as Notes does.

## Installing into the PATH

A sandboxed tool can start in its container before `main`. If it takes
relative paths, install the executable launcher from `Examples/Notes/notes.sh`
as `Contents/Resources/bin/notes` and link to that script. Keep the tool in
`Contents/Helpers/notes`. The script records the physical folder and PID,
then uses `exec`. Call `LaunchFolder.resolve` with `variable: "NOTES_START_FOLDER"`,
the process environment and PID, a missing-directory check, the current
directory, the container home and the user’s actual home. Reject relative
paths for `.gone` or `.unknown`. An inherited `PWD` can be stale.

```sh
ln -s "/Applications/Notes.app/Contents/Resources/bin/notes" /usr/local/bin/notes
```

To uninstall:

```sh
rm /usr/local/bin/notes
```

The folder may need `sudo`. The library creates and removes no link, and a
sandboxed app cannot write there on its own.

## Checking the build

`Integration/check-bundle.py` in the repository reads a built app and says whether
app and tool link the framework directly, find the one copy, contain none of its
code, and are signed by one team:

```sh
Integration/check-bundle.py --debug-build path/to/Notes.app
```

Leave out `--debug-build` for the app you ship. For Debug builds also set
`ENABLE_DEBUG_DYLIB = NO` on the app, or name the debug dylib with
`--app-binary`. Xcode puts its build folder in front of the runpaths of a Debug
build, so keep the hardened runtime on there too: it is what stops the copy in
that folder from being loaded.
