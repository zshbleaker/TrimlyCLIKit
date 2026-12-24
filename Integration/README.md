# Integration checks

What a unit test cannot show: how a built and signed app carries the library.
Plain Python 3, no packages. Run them from anywhere.

| Script | What it proves |
|---|---|
| `check-package.py` | The package offers one library product, `TrimlyCLIKit`, and only as a dynamic library. |
| `check-bundle.py` | One built app, yours included: app and tool link the framework directly, find the one copy in `Contents/Frameworks`, contain none of its code, and all three are signed by one team. Reads only. |
| `packaging-test.py` | Builds `Examples/Notes` (Debug, into `build/packaging`), checks it, moves it, and asks the running app and tool which file they loaded. Then breaks copies one way at a time; `check-bundle.py` has to notice each. |

`swift test` and `check-package.py` need no signing. `packaging-test.py` does,
and reports `NOT RUN` with exit status 2 without it.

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
