# TrimlyCLIKit

A Swift package for macOS apps that ship their own command-line tool: the tool
finds the app it is embedded in, starts it in the background when needed, and
calls into the running app, after each of them has checked the code signature of
the other.

The app keeps its database, its decisions and its state. The tool sends a typed
request and gets a typed answer that a script can use.

## Relative paths

A sandboxed tool can start in its container before `main`. If it takes
relative paths, install the executable launcher from `Examples/Notes/notes.sh`
as `Contents/Resources/bin/notes` and link to that script. Keep the tool in
`Contents/Helpers/notes`. The script records the physical folder and PID,
then uses `exec`. Call `LaunchFolder.resolve` with `variable: "NOTES_START_FOLDER"`,
the process environment and PID, a missing-directory check, the current
directory, the container home and the user’s actual home. Reject relative
paths for `.gone` or `.unknown`. An inherited `PWD` can be stale.

## Thirty seconds

In a file that both the app and the tool compile (every file here starts with
`import TrimlyCLIKit`):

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
```

In the app, first thing in `main`, before SwiftUI or AppKit builds a window:

```swift
let prepared = CLILaunch.prepare(config)
```

In the app, once it can answer. Keep `server` for as long as the app runs:

```swift
let server = CLIServer(prepared)
```

```swift
// An actor.
try server.handle(ListNotes.self) { input, context in
    try await notes.list(limit: input.limit)
}
try server.start()
```

In the tool:

```swift
let client = CLIClient(config)
let notes = try await client.send(ListNotes.self, input: .init(limit: 20))
```

These lines are quoted from
[`GettingStartedTests.swift`](Tests/TrimlyCLIKitTests/API/GettingStartedTests.swift),
and a test keeps them equal. [`Examples/Notes`](Examples/Notes) is an app and its
tool as an Xcode project.

## What you get

- **The right app.** The tool finds the app that contains it, also when it is
  started through a symbolic link. A copy of the app somewhere else is not used.
- **A start in the background.** If the app does not run, the tool asks macOS to
  open it and waits. Several tools started at once open it once. The app learns
  that it was started this way and can stay without a window.
- **Both ends checked.** Each side verifies the other's code signature: Apple's
  anchor, the same team and the expected identifier.
- **Typed commands**, with progress, cancellation and errors with stable codes and
  details of any type.
- **No silent repeat.** A request is sent at most once. If the connection fails
  after it was sent, the error says that the outcome is unknown. A tool can choose
  the id of its request, so that the app recognizes one that is sent again.
- **One owner.** When two copies of the app run, one serves, and the other takes
  over when it quits. Each can prepare for that at the moment it begins to serve.
- **A switch.** The app can turn its commands off. The tool is told so, and commands
  that only say how things stand can go on working.
- **A lower layer** for a protocol you already have: `Connector`, `Service` and
  `ExchangeCodec`.

The library takes over no signals, standard streams or exit status, and does not
quit your app.

## Requirements

- macOS 26 or later. Tested on macOS 27.3 only.
- A Swift 6.2 toolchain or later. Tested with Xcode 27.3 (Swift 6.4).

What it has been run with:

| | Tested | Not tested |
|---|---|---|
| macOS | 27.3 | 26.0 to 27.2 |
| Mac | Apple silicon | Intel |
| Configuration | Debug | Release, archived and exported apps |
| Signature | Apple Development, by hand, no provisioning profile | Developer ID, App Store, TestFlight |
| App and tool | sandboxed, hardened runtime | without the sandbox |

## Signing

Neither side works without a team signature. An unsigned or ad hoc build can
neither serve nor connect, and says so (`missing-team`).

- App and tool are signed by the same team.
- The app's signing identifier is its bundle identifier. The tool has an
  identifier of its own.
- Both have the hardened runtime. The library does not check this for you, and
  without it other code can be loaded into a process that passes the check. See
  the [security article](Sources/TrimlyCLIKit/TrimlyCLIKit.docc/Security.md).
- Both have the same App Group, named `<Team ID>.<suffix>`, in
  `com.apple.security.application-groups`.
- The tool carries its `Info.plist` inside its executable, with the same version
  and build number as the app.

## Minimal steps

1. Add the package `https://github.com/zshbleaker/TrimlyCLIKit` in Xcode and add
   the product `TrimlyCLIKit` to the app: **Embed & Sign**.
2. Add a macOS command-line tool target. Add the same product: **Do Not Embed**.
3. Copy the tool into `Contents/Helpers` of the app, with Code Sign On Copy.
4. Give both the sandbox and App Group entitlements.
5. Put the configuration and the commands in files that both targets compile.
6. Call `CLILaunch.prepare` first in `main`, register handlers, call `start`.
7. Build, then check the result with
   `Integration/check-bundle.py --debug-build path/to/Your.app`.

The [integration article](Sources/TrimlyCLIKit/TrimlyCLIKit.docc/Integration.md)
has every setting.

## Common failures

| Code | Meaning | Look at |
|---|---|---|
| (the process dies at launch) | dyld does not find the framework | embedding and runpath |
| `tool-not-in-app` | The tool does not run from `Contents/Helpers` | where the tool is; a copy in the `PATH` does not work, a link does |
| `missing-team` | No Team ID in the signature | signing settings |
| `app-group-unavailable` | The entitlement is missing or names another group | entitlements |
| `app-rejected`, `tool-rejected` | The other side's signature is not the expected one, or an update replaced the files of the running app | identifiers and team; quit the app |
| `different-app-copy` | Another copy of the app is serving, or an update moved the running one aside | quit it; `underlyingError` has its path |
| `app-version-mismatch` | The running app is of another build, which `error.app` names | quit the app, so that the new one starts |
| `app-not-running` | Not running, and starting it was not allowed | `LaunchPolicy` |
| `app-not-serving` | It runs and does not answer | whether it called `start()` |
| `app-start-timeout` | It was opened and did not answer in time | the app's own start |
| `service-disabled` | The app has switched its commands off | the app's setting |

[Troubleshooting](Sources/TrimlyCLIKit/TrimlyCLIKit.docc/Troubleshooting.md) goes
through them with commands.

## A dynamic library

The package offers one product, `TrimlyCLIKit`, and only as a dynamic library.
Your app embeds one `TrimlyCLIKit.framework`, and the app and the tool inside it
both load that file.

Keep it that way. Do not build a static variant into either of them and do not
give the tool a copy of its own: with one file, an update replaces the library for
both ends at once, and they cannot disagree about it.
`Integration/check-bundle.py` fails on a second copy and on library code inside
the app or the tool.

## Privacy

The library collects nothing and opens no network connection. It reads the code
signatures of the two processes, the app's bundle identifier and version, and
which copies of the app are running. In the App Group container it keeps a
socket, two lock files and a short-lived launch ticket, which holds the path of
the app. The package ships no privacy manifest.

## What it does not do

macOS only. One connection carries one request. There is one endpoint for each
app, for the app's own tool, signed by the same team, on the same Mac.

It is not for tools that are downloaded separately, plug-ins of other teams or
calls between machines. There is no daemon, no privileged helper, no general RPC,
no multiplexing, no streaming of large files, no event subscriptions and no MCP
forwarding. It does not parse arguments, install the tool into the `PATH`, keep
jobs across launches or show the user anything that asks for permission.

Anybody who may run your tool can call its commands, scripts and agents included.
What a command may do is for your app to decide.

## Documentation

The DocC catalog in `Sources/TrimlyCLIKit/TrimlyCLIKit.docc`:

- [Integration](Sources/TrimlyCLIKit/TrimlyCLIKit.docc/Integration.md)
- [Protocol](Sources/TrimlyCLIKit/TrimlyCLIKit.docc/Protocol.md)
- [A protocol of your own](Sources/TrimlyCLIKit/TrimlyCLIKit.docc/OwnProtocol.md)
- [Security](Sources/TrimlyCLIKit/TrimlyCLIKit.docc/Security.md)
- [Troubleshooting](Sources/TrimlyCLIKit/TrimlyCLIKit.docc/Troubleshooting.md)

Also [SECURITY.md](SECURITY.md), [CONTRIBUTING.md](CONTRIBUTING.md) and
[CHANGELOG.md](CHANGELOG.md).

## Used in Trimly

[Trimly](https://apps.apple.com/app/id6773276396) uses this library throughout,
and the library continues to change with that app.

## License

TrimlyCLIKit is under the MIT license, see [LICENSE](LICENSE). It has no
dependencies.
