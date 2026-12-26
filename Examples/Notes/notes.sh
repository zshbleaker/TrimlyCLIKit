#!/bin/sh
# What a link to `notes` on a PATH leads to (in the app: Resources/bin/notes).
# The tool is sandboxed, and the system moves it into its container before `main`,
# so it cannot tell which folder it was run in. This script is not sandboxed: it
# notes the folder with its own process ID, and becomes the tool. `exec` keeps the
# ID, so a value the tool inherits from anywhere else names another process.

# The app, through any links to this file. System tools by their full paths.
self=$(/bin/realpath "$0") || exit 1

# `$( )` drops newlines at the end, and a folder's name may end in one: the `x`
# keeps them, and goes with the one `pwd` adds. Empty if the folder is deleted.
folder=$(/bin/pwd -P 2>/dev/null && echo x)

export NOTES_START_FOLDER="$$:${folder%??}"
exec "${self%/Resources/bin/notes}/Helpers/notes" "$@"
