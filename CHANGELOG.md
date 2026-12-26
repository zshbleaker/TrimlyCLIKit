# Changelog

All notable changes to this package are described here. It follows
[Semantic Versioning](https://semver.org). The default protocol has a version of
its own, which is named where it changes.

## [1.2.0] - 2026-12-27

Adds LaunchFolder to resolve relative paths for sandboxed tools and a launcher
template in Examples/Notes/notes.sh. The wire protocol remains at 1.1.

## [1.1.0] - 2026-12-25

Everything is an addition: code written for 1.0 compiles and behaves as before. The
default protocol is version 1.1, which works together with 1.0 in both directions.

### Added

- `CLIClient.send` and `start` take a `requestID`, which the handler sees as
  `CLIContext.requestID`. An app can recognize a request that is sent again. Without
  it every request has a new id, as before.
- `CLICommandError` can carry `details` of any encodable type, and
  `CLIError.details(as:)` reads them. Details that cannot be sent are left out; the
  error arrives all the same, and the app gets a `commandFailed` event. The error
  `output-too-large` has details too: `bytes` and `limit`.
- `CLICommand.isAnsweredWhileDisabled`, for a command that goes on working while
  `CLIServer.isEnabled` is false. False unless declared.
- `CLIServer.start(preparing:)` runs something whenever this copy of the app gets to
  serve, before the first command.
- `CLIContext.isToolWaiting` tells a cancelled handler whether the tool asked it to
  stop or went away.
- `CLIError.app`, what the app that answered said about itself.
- `CLIVersion.ofRunningTool()` is public, for a tool's `--version`.
- `notes status` in the Notes example.

### Changed

- `CLIError.underlyingError` is always set for `different-app-copy`, with the path of
  the other copy, and for a `protocol-version-mismatch` that the tool noticed, with
  both versions. It was nil when the app's own words gave it away.
- The default protocol is version 1.1. It adds the optional field `details` to an
  error, and a tool may send a request to an app that says it is disabled.

## [1.0.1] - 2026-12-25

### Fixed

- The package builds with Swift 6.3. That compiler refused a constant in 1.0.0
  that had the name of the function it was set from. Nothing else changes: not the
  public interface, not the behaviour, not the protocol. Callers have nothing to do.

## [1.0.0] - 2026-12-24

The first version.

### Added

- `TrimlyCLIKit`, one dynamic library that an app embeds once and that the app and
  its command-line tool both load.
- `CLICommand`, `CLIServer`, `CLIClient` and `CLIConfiguration`: typed commands
  with progress, cancellation and errors with stable codes, over protocol 1.0.
- Checks of both code signatures before anything is decoded, and of which copy of
  the app answers.
- Starting the app in the background when nobody serves, once for tools that run
  at the same time, and one owner of the endpoint among copies of the app.
- `Connector`, `Service` and `ExchangeCodec`, for a protocol of your own.
- DocC documentation, the Notes example and checks of built apps in
  `Integration/`.

### Requirements

- macOS 26 or later, a Swift 6.2 toolchain or later. Tested on macOS 27.3 with
  Xcode 27.3 only.

[1.1.0]: https://github.com/zshbleaker/TrimlyCLIKit/releases/tag/1.1.0
[1.0.1]: https://github.com/zshbleaker/TrimlyCLIKit/releases/tag/1.0.1
[1.0.0]: https://github.com/zshbleaker/TrimlyCLIKit/releases/tag/1.0.0
