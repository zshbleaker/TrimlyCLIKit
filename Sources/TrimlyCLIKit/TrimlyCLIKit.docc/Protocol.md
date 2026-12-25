# The default protocol

What the tool and the app say to each other with `CLIClient` and `CLIServer`.

## Overview

One connection carries one request. Every message is a frame: four bytes with the
length, big endian, then that many bytes of JSON in UTF-8.

```text
tool → app   handshake   service, protocol, client
app → tool   handshake   service, protocol, instance, state, commands, app
tool → app   request     id, operation, input
app → tool   event       id, sequence, progress      any number of times
tool → app   cancel      id                          at most once
app → tool   result      id, output                  or
app → tool   error       id, error                   exactly one of the two
```

An app that turns the tool away before it knows the request sends an `error`
without an `id`. Nothing that fails the signature check is decoded.

The hello and a request:

```json
{"client":{"build":"42","version":"1.2"},"protocol":{"major":1,"minor":1},"service":"TrimlyCLIKit","type":"handshake"}
{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","input":{"limit":20},"operation":"notes.list","type":"request"}
```

The app's welcome, a progress report, a result and an error of a command:

```json
{"app":{"build":"42","path":"/Applications/Notes.app","version":"1.2"},"commands":["notes.export","notes.list"],"instance":"11111111-2222-3333-4444-555555555555","protocol":{"major":1,"minor":1},"service":"TrimlyCLIKit","state":"ready","type":"handshake"}
{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","progress":{"done":3,"total":10},"sequence":2,"type":"event"}
{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","output":[{"id":"n1","title":"Käse/Brot"}],"type":"result"}
{"error":{"code":"note-not-found","message":"There is no such note.","recovery":"Run “notes list”.","source":"command"},"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","type":"error"}
```

An error can carry details, here of a command and of the library:

```json
{"error":{"code":"ambiguous-title","details":{"candidates":["n1","n7"]},"message":"Two notes have this title.","recovery":"Name one by its id.","source":"command"},"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","type":"error"}
{"error":{"code":"output-too-large","details":{"bytes":2097152,"limit":1048576},"message":"The command's output is too large to send (2097152 bytes; the limit is 1048576).","source":"service"},"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","type":"error"}
```

These are the files in `Tests/TrimlyCLIKitTests/Protocol/Samples`, which the
tests compare byte for byte.

## States

The welcome says `ready` or `disabled`. A disabled app still says what it is and
which commands it has (``CLIClient/appInfo()``), and answers every request with
`service-disabled`, except for a command that is declared to be
``CLICommand/isAnsweredWhileDisabled``.

The welcome does not say which commands those are. The tool has the same
declaration: for any other command it stops at the welcome, and for such a one it
sends the request. The app then goes by its own declaration, so an app that knows
no exception, one of protocol 1.0 included, still answers `service-disabled`.

A tool also understands `starting` and waits; this version of the app never sends
it, because it only listens once it is ready.

## Values

| Swift | JSON |
|---|---|
| `Date` | string, ISO 8601 in UTC with milliseconds; finer parts are rounded; years 1 to 9999 |
| `Data` | string, Base64 |
| `URL`, `UUID` | string |
| integers | number with all digits; other readers may round beyond 2^53 |
| floating point | number; NaN and infinity cannot be sent |
| `nil` | in a property, no key; `null` is read the same way; in an array, `null` |

Unknown fields are ignored. Keys are sorted and slashes are not escaped. A type's
own `encode(to:)` and `init(from:)` decide over all of this.

A command's `Input`, `Output` and `Progress`, and the details of its errors, are
yours. Their compatibility
between builds is yours too.

## Limits

| What | Limit | Beyond it |
|---|---|---|
| Message | 1 MiB | a request is not sent; a result is replaced by `output-too-large`; an error is sent without its details; a progress report is left out |
| Nesting | 32 levels, of which a result and a request need 1 and an error 2 | the same, with `unsendable-input` and `unsendable-output` |
| Connections at once | 16 | `too-many-connections` |
| Command name | 100 bytes of letters, digits, `.`, `-`, `_` | refused when registered |
| Path of the socket | 103 bytes | `socket-path-too-long` |

| Waiting for | Time |
|---|---|
| the welcome (tool) | 2 s |
| the next message of the app (tool) | 60 s, or `replyTimeout`; every message starts it again |
| the hello (app) | 5 s |
| the request (app) | 30 s |
| a handler (app) | 7 days, after which the connection is dropped |
| the app to start (tool) | 30 s, or ``LaunchPolicy/startupTimeout`` |

A handler that works for longer than a minute has to report progress, or the tool
has to pass a larger `replyTimeout`.

## Progress and cancellation

Only the newest report waits while the one before is being written, so `sequence`
can skip numbers and a report has to say where things stand, not what changed. A
slow reader does not stop the command.

A cancel names the request of its own connection, never another one. The app
cancels the handler's task and still sends what the handler returns: a result if
the work was done after all, or an error. A tool that goes away instead cancels
the task and gets nothing. Neither undoes work that was already committed. The
handler tells the two apart with ``CLIContext/isToolWaiting``.

## Compatibility

The protocol is version 1.1, and its number has nothing to do with the version of
the package.

| Protocol | Since package | Adds |
|---|---|---|
| 1.0 | 1.0.0 | |
| 1.1 | 1.1.0 | `details` in an error; a tool may send a request to an app that is `disabled` |

Peers of 1.0 and 1.1 work together. A tool of 1.0 does not see the details. An app
of 1.0 sends none and makes no exception while it is disabled.

- Another major version is refused, with `protocol-version-mismatch`.
- A newer minor version only adds optional fields, codes and states. An older peer
  ignores the fields and fails on codes and states it does not know.
- `type`, `service` and `protocol` of a handshake and the whole `error` message
  keep their form in every major version, so that two majors can tell each other
  what is wrong.
- An unknown command fails with `unknown-command`.

Apart from the protocol, ``CLIVersionPolicy`` says which builds of the app a tool
accepts. The default is the same version and build.

## Errors

The tool gets one type, ``CLIError``, with a ``CLIError/Stage``, a stable
``CLIError/code``, a message and an ``CLIError/Outcome``. The list of codes is at
``CLIError/code``. A newer app can send a code an older tool does not know; it
arrives unchanged.

The app's own errors are ``CLICommandError``, which can have details of any type
that can be encoded. ``CLIError/details(as:)`` reads them. Anything else a handler
throws reaches the tool as `command-failed`, with nothing said about it.

``CLIError/message`` is in English. A tool with words of its own finds the values it
needs in ``CLIError/app``, ``CLIError/underlyingError`` and the details.

## Unknown outcome, and who repeats

The library sends a request at most once. It never reconnects and sends it again,
and a start of the app happens before the request, never after.

So when the connection is lost after the request left, the error's outcome is
``CLIError/Outcome/unknown``: the app may have done all of it, part of it or
nothing. What to do then is the business of whoever called:

- ``CLIError/Outcome/notRun``: trying again cannot do anything twice.
- ``CLIError/Outcome/ended``: the command ran to an end. Look at the code.
- ``CLIError/Outcome/unknown``: ask the app what happened, or make the command
  safe to repeat: choose the request's id yourself
  (``CLIClient/start(_:input:requestID:replyTimeout:onProgress:)``) and send the
  same one again. The handler sees it as ``CLIContext/requestID`` and can return to
  the work it has begun. The library remembers no ids; a handler that does not look
  at them runs again.
