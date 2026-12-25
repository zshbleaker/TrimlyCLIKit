# Changelog

All notable changes to this package are described here. It follows
[Semantic Versioning](https://semver.org). The default protocol has a version of
its own, which is named where it changes.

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

[1.0.1]: https://github.com/zshbleaker/TrimlyCLIKit/releases/tag/1.0.1
[1.0.0]: https://github.com/zshbleaker/TrimlyCLIKit/releases/tag/1.0.0
