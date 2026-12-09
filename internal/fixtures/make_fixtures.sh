#!/bin/sh
# Regenerates every committed fixture in this directory.
#
# Requires macOS with the Xcode command line tools; the fixtures come from
# Foundation's own NSKeyedArchiver, which is the ground truth the library is
# tested against. Re-running this on the same machine must produce identical
# bytes, and the script checks that before it exits.
#
# Nothing here is a third-party file: every archive is written by
# make_archives.swift, which is in this directory.

set -eu

cd "$(dirname "$0")"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "== compiling make_archives.swift"
swiftc -O -o "$WORK/make_archives" make_archives.swift

echo "== writing archives"
"$WORK/make_archives" "$WORK"

echo "== compiling the unarchiver used for expected values"
swiftc -O -o "$WORK/unarchive" unarchive.swift

echo "== checking reproducibility"
# Build the whole set a second time in a fresh directory and compare. A single
# run proves nothing: the failure this catches is ordered dictionary iteration,
# which varies between processes and would otherwise be committed unnoticed.
for f in "$WORK"/*.plist; do
    name=$(basename "$f")
    cp "$f" "$WORK/first-$name"
done
"$WORK/make_archives" "$WORK" > /dev/null
for f in "$WORK"/*.plist; do
    name=$(basename "$f")
    case "$name" in first-*) continue ;; esac
    if ! cmp -s "$f" "$WORK/first-$name"; then
        echo "NOT REPRODUCIBLE: $name differs between two runs" >&2
        exit 1
    fi
done
echo "   all archives identical across two runs"

echo "== installing into the repository"
for f in "$WORK"/*.plist; do
    name=$(basename "$f")
    case "$name" in first-*) continue ;; esac
    cp "$f" "$name"
done

echo "== recording expected values"
"$WORK/unarchive" . > expected.txt
echo "   wrote expected.txt"

echo
echo "done. $(ls ./*.plist | wc -l | tr -d ' ') archives."