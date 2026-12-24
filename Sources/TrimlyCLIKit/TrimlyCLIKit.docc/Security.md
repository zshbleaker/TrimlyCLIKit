# What is checked, and what that says

The trust boundary between an app and its tool.

## Overview

Trust starts from the running code's own signature and from values fixed at build
time. Knowing the path of the socket, being able to connect to it, running as the
same user or being able to read a file in the group container authorizes nothing.

## The checks

Each side checks the peer of the socket before it decodes anything from it, with
what the kernel says and never with what the peer sends:

1. The peer runs as the same user.
2. Its running code, identified by its audit token, is validly signed and meets:
   Apple's anchor, the expected signing identifier, and the team of the checking
   process.
3. The tool also checks that the app that answers is the copy it is embedded in.
   The app does not check where the tool runs from, nor its version.

Because a process can hand a socket to another program, or replace itself after
writing, the tool confirms the peer again when the welcome arrives and the app
when the request arrives. A request that was sent before the welcome is refused.

The team comes from the checking process's own signature. An unsigned or ad hoc
build has none and can neither serve nor connect. A failed check never falls back
to a weaker one, and there is no setting that turns it off.

## What a verified signature says

It says which executable is at the other end: your tool, or your app.

It does not say who started it, or why. A person, a shell script and an AI agent
all run the same signed tool, and every command of the app is open to them. Decide
in the handler what is allowed. Register commands that only read by default, let
the person switch writing on in the app, check permission on every request and
not only at launch, and do not expose arbitrary scripts, shell commands or file
access.

It also does not say that the executable is running the code you wrote in a
process nobody can touch. That rests on how you build:

- **Sign both with the hardened runtime**, and without
  `com.apple.security.cs.disable-library-validation` or
  `com.apple.security.cs.allow-dyld-environment-variables`. Otherwise another
  program of the same user can load its code into your signed tool. The library
  does not check the peer for this.
- Debug builds carry `get-task-allow`, which lets a debugger attach. They are
  signed by your team with your identifiers, so the app accepts them like the
  shipped tool.
- Any build of the tool your team signed with that identifier is accepted by the
  app, older ones too.

## App Store and TestFlight

For the App Store and TestFlight, Apple signs the app and the tool again with
certificates of its own, which do not name your team. The requirement therefore
accepts either your team in the certificate, or one of the two certificate
extensions that only Apple issues for those channels, and then compares the team
in the code directory. These two channels, and Developer ID, have not been tested.

## What the library reads and stores

It collects nothing and opens no network connection. It reads the code signatures
of the two processes, the app's bundle identifier and version, the tool's embedded
`Info.plist` and which copies of the app are running.

In `~/Library/Group Containers/<Team ID>.<suffix>/CLI/` it keeps a socket
(`v1.sock`), two lock files (`owner.lock`, `launch.lock`) and, while a tool starts
the app, `launch-ticket.json`: a random number, the time, the protocol's major
version and the path of the app. The ticket carries no command and grants nothing;
it only decides whether the first window is shown. The folder is private to the
user.

The package ships no privacy manifest; an app's own has to cover what the app
does.

## Logs

The library writes no log. ``ServerEvent`` and ``CLIServerEvent`` are callbacks
that carry no payload. Their errors, and ``CLIError/underlyingError``, can name
paths and details of a signature: think before you write them where others can
read.

## Reporting a problem

See `SECURITY.md` in the repository.
