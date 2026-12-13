import Foundation
import CoreMIDI

@main
struct MidiTransportChecks {
    @MainActor static func main() {
        let savedSelection = UserDefaults.standard.object(forKey: "midi_output_id")
        defer {
            if let savedSelection { UserDefaults.standard.set(savedSelection, forKey: "midi_output_id") }
            else { UserDefaults.standard.removeObject(forKey: "midi_output_id") }
        }
        let midi = MidiManager()
        midi.virtualSource = 42
        defer { midi.virtualSource = 0 }
        var events: [String] = []
        midi.onEvent = { events.append($0) }
        var calls: [String] = []
        midi.outputs = [MidiOutput(id: "a", name: "A", endpoint: 41, isLocalNetworkSession: false)]
        midi.selectedOutputId = "a"
        midi.sendBoundary = { route, bytes in
            calls.append("\(route):\(bytes)")
            return -50
        }
        let result = midi.sendPacket(bytes: [0x90, 60, 100])
        precondition(result == .failed(-50), "local failure must reach caller")
        precondition(events.contains("MIDI send failed: -50"), "local failure must reach operator")
        precondition(calls == ["destination(41):[144, 60, 100]"], "selected destination must not also publish to virtual source")
        calls.removeAll()
        precondition(midi.sendNote(channel: 1, note: 60, onVelocity: 100, offVelocity: 0, isOn: true) == .failed(-50))
        precondition(calls == ["destination(41):[144, 60, 100]"], "note path must use the same boundary")
        precondition(midi.sendCC(channel: 1, cc: 2, value: 3) == .failed(-50))
        precondition(midi.sendRealtime("start") == .failed(-50))
        precondition(midi.sendRealtime("invalid") == .unavailable)
        calls.removeAll()
        precondition(midi.sendProgramChange(channel: 1, program: 4, bankMsb: 1, bankLsb: 2) == .failed(-50))
        precondition(calls.count == 1, "stop bank sequence on first failure")
        calls.removeAll()
        midi.sendBoundary = { route, bytes in
            calls.append("\(route):\(bytes)")
            return calls.count == 2 ? -51 : 0
        }
        precondition(midi.sendProgramChange(channel: 1, program: 4, bankMsb: 1, bankLsb: 2) == .failed(-51))
        precondition(calls.count == 2, "failed LSB must prevent program send")
        calls.removeAll()
        midi.outputs.append(MidiOutput(id: "b", name: "B", endpoint: 42, isLocalNetworkSession: false))
        midi.sendBoundary = { route, bytes in
            calls.append("\(route):\(bytes)")
            midi.selectedOutputId = "b"
            return 0
        }
        precondition(midi.sendProgramChange(channel: 1, program: 4, bankMsb: 1, bankLsb: 2) == .accepted)
        precondition(calls.count == 3 && calls.allSatisfy { $0.hasPrefix("destination(41):") }, "bank sequence must pin destination")
        midi.sendBoundary = { route, bytes in calls.append("\(route):\(bytes)"); return -50 }
        calls.removeAll()
        midi.selectedOutputId = "missing"
        precondition(midi.sendPacket(bytes: [0x80, 60, 0]) == .unavailable, "missing selected endpoint must not silently change route")
        precondition(calls.isEmpty)
        midi.selectedOutputId = MidiManager.virtualOutputId
        midi.updateOutputs([MidiOutput(id: "b", name: "B", endpoint: 42, isLocalNetworkSession: false)])
        precondition(midi.selectedOutputId == MidiManager.virtualOutputId, "refresh must retain explicit virtual source")
        precondition(midi.sendPacket(bytes: [0x80, 60, 0]) == .failed(-50))
        precondition(calls == ["virtualSource(42):[128, 60, 0]"], "virtual source must be separate")
        calls.removeAll()
        midi.selectedOutputId = "missing"
        midi.updateOutputs([MidiOutput(id: "b", name: "B", endpoint: 42, isLocalNetworkSession: false)])
        precondition(midi.selectedOutputId == "missing" && midi.sendPacket(bytes: [1]) == .unavailable, "refresh must not silently select a different endpoint")
        midi.selectedOutputId = ""
        midi.isVirtualSourceActive = true
        midi.updateOutputs([])
        precondition(midi.selectedOutputId == MidiManager.virtualOutputId, "virtual-only setup must have a selectable route")
        midi.selectedOutputId = MidiManager.virtualOutputId
        midi.sendBoundary = { _, _ in 0 }
        precondition(midi.sendPacket(bytes: [0x80, 60, 0]) == .accepted)
        precondition(events.contains { $0.contains("delivery unconfirmed") })
        print("MidiManager transport boundary checks passed")
    }
}
