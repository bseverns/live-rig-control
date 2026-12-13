#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:?}/heat-routing.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/HeatRouting.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp Sources/LiveRigControlApp/Resources/mappings.json "$app/Resources/"
swiftc -parse-as-library Tests/MappingStoreRouting/main.swift \
  Sources/LiveRigControlApp/MappingStore.swift Sources/LiveRigControlApp/Models.swift \
  Sources/LiveRigControlApp/LogStore.swift Sources/LiveRigControlApp/OscHostStorage.swift \
  -o "$app/MacOS/HeatRouting"
"$app/MacOS/HeatRouting"
swiftc -parse-as-library Tests/MappingStoreRouting/ProductionMidi.swift \
  Sources/LiveRigControlApp/MappingStore.swift Sources/LiveRigControlApp/Models.swift \
  Sources/LiveRigControlApp/MidiManager.swift Sources/LiveRigControlApp/LogStore.swift \
  Sources/LiveRigControlApp/OscHostStorage.swift -o "$app/MacOS/ProductionMidi"
"$app/MacOS/ProductionMidi"
