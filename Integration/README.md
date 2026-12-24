# Integration checks

What a unit test cannot show: how a built and signed app carries the library,
and what its two processes do to each other. Plain Python 3, no packages. Run
them from anywhere.

| Script | What it proves |
|---|---|
| `check-package.py` | The package offers one library product, `TrimlyCLIKit`, and only as a dynamic library. |
| `check-bundle.py` | One built app, yours included: app and tool link the framework directly, find the one copy in `Contents/Frameworks`, contain none of its code, and all three are signed by one team. Reads only. |
| `packaging-test.py` | Builds `Examples/Notes` (Debug, into `build/packaging`), checks it, moves it, and asks the running app and tool which file they loaded. Then breaks copies one way at a time; `check-bundle.py` has to notice each. |
| `process-test.py` | Builds `Examples/Notes` with test hooks (into `build/process-test`) and tests real, signed processes. See below. |

`swift test` and `check-package.py` need no signing. `packaging-test.py` and
`process-test.py` do, and report `NOT RUN` with exit status 2 without it.
`support.py` and `process_lab.py` are what the scripts are built from.

## Signing values

```sh
cp Examples/Notes/Local.xcconfig.example Examples/Notes/Local.xcconfig
```

Fill in the Team ID of an "Apple Development" certificate in your keychain. Git
ignores the file. No provisioning profile is involved: the App Group starts with
the Team ID, and macOS grants such a group on the signature alone.

Running Notes leaves its sandbox containers behind, as any sandboxed app does:
`com.example.Notes` and `com.example.Notes.CLI` in `~/Library/Containers`, and
`<Team ID>.Notes` in `~/Library/Group Containers`.

## The process test

```sh
Integration/process-test.py             # everything, about a minute
Integration/process-test.py cold ticket # the checks whose name contains one of these
```

It makes three copies of the test app, `build/process-test/lane-a` to `lane-c`,
and signs each with identifiers and an App Group of its own, so that they run
side by side and never meet the Notes you run yourself.

| | |
|---|---|
| Accepted | Sandboxed app and tool, through a symbolic link and by name from the `PATH`, outside /Applications, in a path with spaces and non-ASCII characters, after the bundle was moved. |
| Turned away, nothing run or started | A tool under another identifier, ad hoc code, a peer signed by someone else, a process that writes and then `exec`s the right tool, a child that writes on a verified connection, the tool of another copy of the app, a server under another identifier, an unrelated server on the socket. |
| Starting | Cold start without window or Dock icon, four tools at once, `--no-launch`, a running app that does not serve, one that ends while it is waited for, an app that never answers, one the system cannot start, Ctrl-C during the start, stale socket, launch tickets that count and that do not. |
| Serving | A second copy takes over, idle exit, opening the background app, service switched off, main thread busy, an update under the running app. |
| Long commands | Progress, Ctrl-C once and twice, tool killed, tool stopped and continued, an answer over the limit, descriptors and memory after 300 calls. |

Run it while you work: it brings nothing to the front. The one check that opens
a window makes it fully transparent and leaves it open for a moment, during which
Notes has a Dock icon. The script watches the windows on screen and fails on any
other window of a test process, and on an alert, permission prompt or crash
report that appears during the run.

Only the processes it started from `build/process-test` are ended. It never
opens a file in a container itself, which would make macOS ask you for
permission: the test build of the tool does that for it (`notes test ...`).

What it needs from the app is in the `TestHooks` folders of the example, compiled
only with `NOTES_PROCESS_TEST`. The example you build yourself has none of it.

Not covered here: apps signed for the App Store or TestFlight, a second team, and
an ordinary start by a person, which would show a window.

The copies leave containers behind, the same ones on every run:
`com.example.notes-process-test-<a|b|c>.app` and `.cli` (`.cli.other` in a) in
`~/Library/Containers`, and `<Team ID>.NotesPT-<a|b|c>` in
`~/Library/Group Containers`.

## Checking your own app

```sh
Integration/check-bundle.py path/to/Your.app
```

The tool is the only executable in `Contents/Helpers`; name another one with
`--tool`. Check the app you ship. For a Debug build add `--debug-build`, because
Xcode puts two things into those only:

- `get-task-allow`, for the debugger.
- A runpath to `PackageFrameworks` in the build folder, **in front of** your own.
  On the build machine dyld therefore tries the library in the build folder
  first. The hardened runtime rejects it, as that copy has no team, and dyld goes
  on to the one in the app. Without the hardened runtime a Debug app and its tool
  run with the wrong copy, so keep `ENABLE_HARDENED_RUNTIME = YES` in Debug too.

Xcode also moves the code of a Debug app into `<App>.debug.dylib` unless
`ENABLE_DEBUG_DYLIB = NO`, as in Notes. Otherwise pass that file as
`--app-binary`.
