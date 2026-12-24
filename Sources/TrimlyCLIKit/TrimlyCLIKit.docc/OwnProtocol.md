# Using a protocol of your own

The lower layer, for an app whose tool already speaks something else.

## Overview

`CLIClient` and `CLIServer` are built on three public pieces, and you can use them
directly: ``Connector`` in the tool, ``Service`` in the app, and an
``ExchangeCodec`` that both compile. The library still does everything around the
messages: finding the app, starting it, checking both signatures, the limits, the
timeouts, request ids, cancellation and the rule that nothing is sent twice. The
codec only says what a message looks like.

Use one protocol for one endpoint. A tool of the default protocol and an app of
yours, or the other way round, do not understand each other.

## Configuration

An ``EndpointConfiguration`` names both identifiers, the group's suffix, the
folder and files in the group container, and the major version of your protocol.
Both sides compile equal values. ``EndpointConfiguration/validate()`` can check
them in a unit test.

## The app

Prepare the host first in `main`, then make a ``Service`` when the app can answer:

```swift
private func makeService<Codec: ExchangeCodec>(
    _ configuration: EndpointConfiguration, codec: Codec,
    welcome: Codec.Welcome, answer: @escaping @Sendable (Codec.Request) async -> Codec.Reply
) -> Service<Codec> {
    // First thing in `main`.
    let host = PreparedHost.prepare(configuration)
    // When the app can answer.
    let service = Service(host: host, codec: codec) {
        ExchangeHandlers<Codec>(welcome: { _ in welcome }, handle: { request, context in await answer(request) })
    }
    service.start()
    return service
}
```

The closure that makes the ``ExchangeHandlers`` runs only while this process owns
the endpoint, so it can take up what a second copy of the app must leave alone.

``ExchangeHandlers`` has four parts:

- `quickWelcome` answers without waiting, off the main actor. A tool waits 2
  seconds for the welcome, so give it here when you can.
- `welcome` is for when `quickWelcome` had nothing.
- `handle` does the work and always returns a reply. ``RequestContext`` carries
  progress and cancellation.
- `cancel` says what a cancel means for a request: ``CancelDisposition``.

## The tool

```swift
private func call<Codec: ExchangeCodec>(
    _ configuration: EndpointConfiguration, codec: Codec, hello: Codec.Hello, request: Codec.Request
) async throws -> Codec.Reply {
    let connector = try Connector(configuration, codec: codec)
    let session = try await connector.connect(hello)
    return try await session.perform(request)
}
```

A ``ClientSession`` carries one request. ``ClientSession/cancel()`` asks the app
to stop it and keeps waiting, ``ClientSession/close()`` gives up. ``Connector``
throws a ``LaunchError``, ``TransportError`` or ``ExchangeError``, and whatever
the codec throws, unchanged.

## The codec

``ExchangeCodec`` turns your messages into bytes and back and answers questions
about decoded ones. It is only given payloads from a verified peer, within the
limits on length and nesting.

- ``ExchangeCodec/requestID(of:)`` ties progress, cancel and reply to a request.
- ``ExchangeCodec/decodeServerMessage(_:in:)`` sorts what the app sends into a
  ``ServerMessage`` for the ``ExchangePhase``.
- ``ExchangeCodec/validate(_:appPath:)`` throws your own error for an app this
  tool must not use: another copy, another version, a service that is off.
  Compare the path the app reports with `appPath`; that is what tells two copies
  apart.
- ``ExchangeCodec/prepared(_:at:)`` can stamp a request just before it is sent,
  which may be long after it was made.
- ``ExchangeCodec/refusal(for:)`` builds the answer to a peer that is turned away
  (``RefusalReason``). It may reach a peer that was not verified, so put nothing
  private into it.
- ``ExchangeCodec/oversizedReply(for:bytes:limit:)`` replaces a reply over 1 MiB.

``ExchangeCodec/decodeHello(_:)`` has to succeed for another major version of your
protocol, or the tool is told that its message is unreadable instead of what is
wrong.
