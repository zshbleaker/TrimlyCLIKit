# Finding out why a command fails

From a process that does not load to a command the app refuses.

## Overview

Go through these in order. In the commands, set two variables first:

```sh
APP=/Applications/Notes.app
TOOL="$APP/Contents/Helpers/notes"
```

The tool's error has a stage and a code (``CLIError``). Print both, and
``CLIError/underlyingError`` while you are looking. `Integration/check-bundle.py
"$APP"` in the repository checks most of the first section for you.

## Does the process load?

A process that dies at once with the message `Library not loaded`, naming
`@rpath/TrimlyCLIKit.framework/…`, never reached your code. No command of the tool
can report this.

```sh
ls "$APP/Contents/Frameworks/TrimlyCLIKit.framework"
otool -L "$TOOL" | grep TrimlyCLIKit
otool -l "$TOOL" | grep -A2 LC_RPATH
codesign --verify --deep --strict --verbose=2 "$APP"
```

- The framework is missing: the app target does not **Embed & Sign** it.
- The tool has no `@executable_path/../Frameworks` runpath: set
  `LD_RUNPATH_SEARCH_PATHS`.
- A signature error naming the library: the tool or the app loads a copy of
  another team.

## Container and place

| Code | Cause |
|---|---|
| `tool-not-in-app` | The tool is not run from `Contents/Helpers` of an app. A link to it works, a copy does not. |
| `invalid-configuration` | A value of the configuration has characters it may not have. |
| `app-group-unavailable` | The group is not in this process's entitlements. |
| `endpoint-directory-unavailable` | What is at the folder's place is not a folder of this user. |
| `socket-path-too-long` | Shorten the group's suffix. The path may have 103 bytes, and it starts with your home directory. |

```sh
codesign -d --entitlements - --xml "$APP"
codesign -d --entitlements - --xml "$TOOL"
```

Both must list the same `<Team ID>.<suffix>`.

## Identity

| Code | Cause |
|---|---|
| `missing-team` | Unsigned or ad hoc. |
| `unexpected-app` | The app around the tool has another bundle identifier than the configuration says. |
| `app-rejected`, `tool-rejected` | The other side's signing identifier or team is not the expected one, or another program used its end of the socket. For `app-rejected` also: an update replaced the files of the app while it ran. Quit it. |
| `different-app-copy` | A copy of the app somewhere else serves the endpoint, or an update moved the running app aside. The ``CLIError/underlyingError`` has its path. |

```sh
codesign -dv "$APP" 2>&1 | grep -E 'Identifier|TeamIdentifier|flags'
codesign -dv "$TOOL" 2>&1 | grep -E 'Identifier|TeamIdentifier|flags'
pgrep -fl 'Notes.app/Contents/MacOS/'
```

The last line shows which copies are running. Quit the others.

## Launch

| Code | Cause |
|---|---|
| `app-not-running` | Starting was not allowed by the ``LaunchPolicy``. |
| `app-not-serving` | The app runs and does not listen. It did not call ``CLIServer/start()``, could not bind, or is quitting. |
| `app-still-starting` | It answers and is not ready. |
| `app-start-timeout` | Opened, but silent for the whole time. Start it from Finder and see whether it comes up. |
| `app-open-failed` | macOS did not open it. The message is the system's. |
| `other-launch-timeout` | Another tool holds the launch lock. |
| `launch-ticket-not-writable` | The group folder cannot be written. |

In the app, look at ``PreparedHost/unavailabilityReason`` and log the
``CLIServerEvent`` values: `cannotServe` says why the socket was not opened.

```sh
ls -l ~/Library/"Group Containers"/*.Notes/CLI/
lsof -U | grep CLI/v1.sock
```

The second line shows the process that listens. macOS may ask before Terminal
reads another app's container.

## Version

`app-version-mismatch` means that the app and the tool inside it carry different
numbers. The app's are in ``CLIError/app``. An update under a running app shows up earlier, as `different-app-copy` or
`app-rejected`. Compare the two:

```sh
defaults read "$APP/Contents/Info" CFBundleShortVersionString
defaults read "$APP/Contents/Info" CFBundleVersion
otool -P "$TOOL"
```

`missing-tool-version` means the last command shows no version: set
`CREATE_INFOPLIST_SECTION_IN_BINARY = YES` on the tool.

`protocol-version-mismatch` and `unknown-service` mean that app and tool were
built from different protocols.

## The app said no

| Code | Cause |
|---|---|
| `service-disabled` | ``CLIServer/isEnabled`` is false, and the command is not ``CLICommand/isAnsweredWhileDisabled``. |
| `unknown-command` | No handler is registered for the name. ``CLIClient/appInfo()`` lists what there is. |
| `invalid-input`, `unreadable-output` | App and tool declare the command's types differently. |
| `command-failed` | The handler threw something that is not a ``CLICommandError``. The app's `commandFailed` event has it. |
| `input-too-large`, `output-too-large` | Over 1 MiB. Send less, or a path. |
| `too-many-connections` | 16 commands are running. |
| `timeout` | The app was silent for longer than `replyTimeout`. Report progress or allow more. |

Any other code with the stage `remote` is the app's own. If its details do not
arrive (``CLIError/details(as:)`` is nil), they were too large or could not be
encoded, which the app's `commandFailed` event says, or the two sides declare
another type.

With `disconnected` or `timeout` after the request was sent, check
``CLIError/outcome`` before trying again.
