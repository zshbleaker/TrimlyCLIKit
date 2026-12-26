# Contributing

## Layout

```text
Package.swift
Sources/TrimlyCLIKit/     the library, one target and one dynamic product
  API/                    CLIClient, CLIServer, commands, errors
  Protocol/               the default protocol and its JSON rules
  Core/                   Connector and Service, for other protocols
  Exchange/               one checked exchange: handshake, request, progress, cancel
  Endpoint/               configuration, signature checks, ownership, launching
  Launch/                 NSWorkspace
  Transport/              frames, sockets, locks, limits
  TrimlyCLIKit.docc/      documentation
Tests/TransportTests/     frames, sockets, locks
Tests/TrimlyCLIKitTests/  everything above them, and the protocol samples
Examples/Notes/           an app and its tool, an Xcode project
Integration/              checks of built and signed apps
```

Every number the library enforces is in `Transport/Limits.swift`.

## Testing without signing

```sh
swift test
swift test --sanitize=address
swift test --sanitize=thread
Integration/check-package.py
```

The tests need no signing. They run client and server in one process over a real
socket, with a stand-in for the peer check that nothing public can reach. Pushes to
`main` run the ordinary tests and package check. Pull requests and manual CI
runs also run both sanitizers.

## Testing with signing

What the signature checks, Launch Services and the packaging do can only be seen
with signed processes:

```sh
cp Examples/Notes/Local.xcconfig.example Examples/Notes/Local.xcconfig
Integration/packaging-test.py
Integration/process-test.py
```

They need an "Apple Development" certificate and report `NOT RUN` with exit
status 2 without one. See [`Integration/README.md`](Integration/README.md). CI
does not run them, so run them yourself after a change to signatures, launching,
ownership or packaging, and say in the pull request whether you did. Never put a
certificate, a Team ID or `Local.xcconfig` into a commit or an issue.

## Changes

- A fix starts with a test that fails for the reason of the fault. Tests use Swift
  Testing.
- No test may show a window or a system alert, or open an app or a file through
  Launch Services.
- Code in `README.md` and the DocC articles is quoted from
  `Tests/TrimlyCLIKitTests/API/GettingStartedTests.swift`, and messages from
  `Tests/TrimlyCLIKitTests/Protocol/Samples`. A test compares them.

## API changes

Everything `public` is a promise from 1.0.0 on.

- Make something public only when a caller outside of the package needs it, give
  it a documentation comment that says what the caller must know, and use it in a
  test or the example. List it in `TrimlyCLIKit.docc/TrimlyCLIKit.md` if it is a
  new type.
- Removing or renaming, a new requirement of a public protocol without a default,
  and a new case of an enum that is not `@nonexhaustive` need a major version.
- Enums that may grow are `@nonexhaustive`, behind `#if hasAttribute` as long as
  the manifest allows a compiler without it.
- The messages of the default protocol have their own version. A change that makes
  a file in `Protocol/Samples` wrong needs a new protocol version, not a new file.
  A minor version only adds optional fields, codes and states.
- Codes of `CLIError` and of the app's service messages never change.
- Write the change into `CHANGELOG.md`, and say what a caller has to do.

## Style

- English. File headers say why the file exists. Comments are short and state what
  the code cannot show.
- Swift 6 language mode, no default actor isolation, no dependencies.
- AppKit only in `Launch/`. Security only in the files that check signatures.
- No `@unchecked Sendable` without a comment that says why it is safe.
- At most 10 Swift files in a directory, and under 1000 lines in a file.
- No `print`, signal handling or `exit` in the library.

The product stays a single dynamic library. `Integration/check-package.py` checks
that.

## Releasing

1. In `CHANGELOG.md`, put the changes under the new version and its date, and add
   the link to the release at the bottom. For 1.0.0, also take the note that
   nothing is released out of `README.md` and `SECURITY.md`.
2. Run `swift test`, `swift test --sanitize=thread` and the three scripts in
   `Integration/`.
3. Compare the public symbols with those of the last release.
4. Tag the commit with the bare version, such as `1.0.0`, and push the tag. A tag
   that has been pushed is never moved.
5. Make a GitHub release of the tag, with the changelog entries as its notes.
