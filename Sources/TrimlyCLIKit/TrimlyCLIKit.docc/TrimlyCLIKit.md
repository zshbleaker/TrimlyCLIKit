# ``TrimlyCLIKit``

Call a macOS app from the command-line tool it ships.

## Overview

The tool finds the app it is embedded in, starts it in the background when nobody
serves it, checks its code signature and sends it one request. The app checks the
tool the same way, answers with its own services and keeps its state.

A command is declared once, in a file that the app and the tool both compile:

```swift
struct ListNotes: CLICommand {
    static let name = "notes.list"
    struct Input: Codable, Sendable { let limit: Int }
    struct Note: Codable, Sendable { let id: String, title: String }
    typealias Output = [Note]
}
```

The app answers it:

```swift
// An actor.
try server.handle(ListNotes.self) { input, context in
    try await notes.list(limit: input.limit)
}
try server.start()
```

The tool asks:

```swift
let client = CLIClient(config)
let notes = try await client.send(ListNotes.self, input: .init(limit: 20))
```

The package is one dynamic library, which the app embeds once and both processes
load.

## Topics

### Essentials

- <doc:Integration>
- <doc:Security>
- <doc:Troubleshooting>

### Describing an app and its commands

- ``CLIConfiguration``
- ``CLIConfiguration/AppGroup``
- ``CLIVersionPolicy``
- ``CLICommand``

### In the app

- ``CLILaunch``
- ``PreparedHost``
- ``LaunchMode``
- ``CLIServer``
- ``CLIContext``
- ``CLICommandError``
- ``ConnectionActivity``
- ``CLIServerError``
- ``CLIServerEvent``
- ``ServerEvent``
- ``ConnectionStage``

### In the tool

- ``CLIClient``
- ``CLICall``
- ``CLIAppInfo``
- ``CLIVersion``
- ``CLIError``
- ``CLIError/Stage``
- ``CLIError/Outcome``

### Starting the app

- ``LaunchPolicy``
- ``LaunchStage``
- ``LaunchActions``
- ``WorkspaceLaunchActions``
- ``RunningApp``
- ``LaunchError``

### The default protocol

- <doc:Protocol>

### A protocol of your own

- <doc:OwnProtocol>
- ``EndpointConfiguration``
- ``EndpointConfiguration/Field``
- ``ResolvedEndpoint``
- ``CodeIdentity``
- ``Connector``
- ``ClientSession``
- ``Service``
- ``ExchangeCodec``
- ``ExchangePhase``
- ``ServerMessage``
- ``ExchangeHandlers``
- ``RequestContext``
- ``CancelDisposition``
- ``RefusalReason``

### Errors below the command layer

- ``EndpointError``
- ``TransportError``
- ``FrameError``
- ``ExchangeError``
