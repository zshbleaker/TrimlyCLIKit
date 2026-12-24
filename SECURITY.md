# Security

## What the library protects

An app and its own command-line tool talk over a Unix domain socket in an App
Group container. Before either decodes anything, it checks the running code of
the other: same user, Apple's anchor, the same team and the expected signing
identifier. The tool also checks that the app is the one it is embedded in.
Neither the path of the socket nor being the same user authorizes anything.

A passed check says which executable is at the other end, not who runs it:
scripts and agents can run your tool. It also rests on both being signed with the
hardened runtime, which the library does not check. The
[security article](Sources/TrimlyCLIKit/TrimlyCLIKit.docc/Security.md) has the
details.

## Supported versions

Nothing has been released yet. After 1.0.0, fixes go into the newest version of
the newest major version.

## Reporting a vulnerability

Please report it privately, through GitHub: open the repository's **Security**
tab and choose **Report a vulnerability**. Do not open a public issue or pull
request for it.

Include what an attacker needs, what they get, the version or commit, the macOS
version, how the app and tool were signed, and steps to reproduce. Remove Team
IDs, certificates, user names and paths of your own from logs and attachments.

The report is answered in the private advisory, where a fix is prepared and, when
it is released, published with credit to the reporter unless they prefer not to be
named. This is a small project and promises no response time.
