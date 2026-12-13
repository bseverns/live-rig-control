#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:?}/midi-transport.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library Tests/MidiTransport/main.swift Sources/LiveRigControlApp/MidiManager.swift -o "$work/check"
"$work/check"
