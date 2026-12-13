#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:?}/osc-transport.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library Tests/OscTransport/main.swift Sources/LiveRigControlApp/OscClient.swift Sources/LiveRigControlApp/Models.swift -o "$work/check"
"$work/check"
