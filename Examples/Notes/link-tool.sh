#!/bin/sh
# Puts the tool inside Notes.app into a folder of your PATH, as a symbolic link,
# and takes it out again. A link, not a copy: the tool finds its app, and the
# library it needs, from where its own file is.
#
#   ./link-tool.sh /Applications/Notes.app [folder]    default folder: ~/.local/bin
#   ./link-tool.sh --remove [folder]
set -eu

usage() {
    echo "usage: $0 <Notes.app> [folder]   |   $0 --remove [folder]" >&2
    exit 64
}

[ $# -ge 1 ] && [ $# -le 2 ] || usage
folder=${2:-$HOME/.local/bin}
link=$folder/notes

# Whether the link is one that this script made.
ours() {
    [ -L "$link" ] && case $(readlink "$link") in */Contents/Helpers/notes) true ;; *) false ;; esac
}

if [ -e "$link" ] || [ -L "$link" ]; then
    ours || { echo "$link is something else; left alone" >&2; exit 1; }
fi

if [ "$1" = --remove ]; then
    if ours; then rm "$link"; echo "removed $link"; else echo "no link at $link"; fi
    exit 0
fi

tool=$(cd "$1" 2>/dev/null && pwd)/Contents/Helpers/notes || usage
[ -x "$tool" ] || { echo "no tool at $1/Contents/Helpers/notes" >&2; exit 1; }
mkdir -p "$folder"
ln -sfn "$tool" "$link"
echo "$link -> $tool"
case :$PATH: in *:"$folder":*) ;; *) echo "note: $folder is not in your PATH" ;; esac
