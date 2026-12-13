import Foundation

protocol ObservableObject {}
@propertyWrapper struct Published<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
@MainActor final class OscClient {
    enum ConnectionState { case disconnected, connected }
    var state: ConnectionState = .disconnected
    var onEvent: ((String) -> Void)?
    func connect(host: String) async { state = .connected }
    func disconnect() { state = .disconnected }
    func send(pad: Pad, state: String, queuePolicy: String? = nil) {}
    func send(pad: Pad, value: Int) {}
}
@main struct ProductionMidiChecks {
    @MainActor static func main() async {
        let keys = ["selected_profile_id", "midi_output_id", "osc_enabled"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        UserDefaults.standard.set(false, forKey: "osc_enabled")
        let store = MappingStore()
        await store.loadMappings()
        store.selectProfile("drumStackNotes")
        let pad = store.selectedProfile!.pads.first { $0.id == "drumkid_kick" }!
        store.midi.outputs = [MidiOutput(id: "a", name: "A", endpoint: 41, isLocalNetworkSession: false, hasStableId: true), MidiOutput(id: "b", name: "B", endpoint: 42, isLocalNetworkSession: false, hasStableId: true)]
        store.midi.selectedOutputId = "a"
        var calls: [String] = []
        store.midi.sendBoundary = { route, bytes in calls.append("\(route):\(bytes)"); return -50 }
        store.handlePadPress(pad)
        precondition(store.padStates[pad.id] != true, "failed press must remain retryable")
        precondition(store.safetyStatus?.contains("MIDI") == true, "failure must be visible")
        calls.removeAll()
        store.midi.sendBoundary = { route, bytes in calls.append("\(route):\(bytes)"); return 0 }
        store.handlePadPress(pad)
        store.midi.selectedOutputId = "b"
        store.midi.updateOutputs([MidiOutput(id: "b", name: "B", endpoint: 42, isLocalNetworkSession: false)])
        store.handlePadRelease(pad)
        precondition(store.padStates[pad.id] == true && store.midi.lockedOutputId == "a" && calls.count == 1, "missing identity must not send release elsewhere")
        store.midi.updateOutputs([MidiOutput(id: "a", name: "Fallback", endpoint: 99, isLocalNetworkSession: false)])
        store.handlePadRelease(pad)
        precondition(store.padStates[pad.id] == true && calls.count == 1, "index fallback must not qualify for rebinding")
        store.midi.updateOutputs([MidiOutput(id: "a", name: "Duplicate 1", endpoint: 99, isLocalNetworkSession: false, hasStableId: true), MidiOutput(id: "a", name: "Duplicate 2", endpoint: 100, isLocalNetworkSession: false, hasStableId: true)])
        store.handlePadRelease(pad)
        precondition(store.padStates[pad.id] == true && calls.count == 1, "ambiguous identity must not qualify for rebinding")
        store.midi.updateOutputs([MidiOutput(id: "a", name: "Changed", endpoint: 99, isLocalNetworkSession: false, hasStableId: true)])
        store.midi.sendBoundary = { route, bytes in calls.append("\(route):\(bytes)"); return -51 }
        store.handlePadRelease(pad)
        precondition(store.padStates[pad.id] == true && store.midi.lockedOutputId == "a", "failed reconnected release stays unresolved")
        store.midi.sendBoundary = { route, bytes in
            calls.append("\(route):\(bytes)")
            if case .destination(99) = route { return 0 }
            return -51
        }
        store.handlePadRelease(pad)
        precondition(store.padStates[pad.id] == false && store.midi.lockedOutputId == nil, "reconnected stable endpoint must accept release and unlock")
        precondition(calls.count == 3 && calls[0].hasPrefix("destination(41):") && calls[1...].allSatisfy { $0.hasPrefix("destination(99):") }, "release must rebind to the same stable identity")
        store.selectProfile("nwWrldInput")
        let toggle = store.selectedProfile!.pads.first { $0.id == "nw_track_1" }!
        store.midi.selectedOutputId = "a"
        store.midi.sendBoundary = { _, _ in -50 }
        store.handlePadTap(toggle)
        precondition(store.padStates[toggle.id] != true, "failed toggle must remain retryable")
        store.midi.sendBoundary = { _, _ in 0 }
        store.handlePadTap(toggle)
        precondition(store.padStates[toggle.id] == true, "retry should locally submit toggle")
        store.selectProfile("drumStackNotes")
        store.midi.outputs = [MidiOutput(id: "0", name: "Fallback", endpoint: 41, isLocalNetworkSession: false)]
        store.midi.selectedOutputId = "0"
        calls.removeAll()
        store.midi.sendBoundary = { route, bytes in calls.append("\(route):\(bytes)"); return 0 }
        store.handlePadPress(pad)
        store.midi.updateOutputs([MidiOutput(id: "0", name: "Fallback", endpoint: 41, isLocalNetworkSession: false)])
        store.handlePadRelease(pad)
        precondition(calls.count == 1 && store.padStates[pad.id] == true && store.midi.lockedOutputId == "0", "unverified index route cannot be reused after refresh")
        store.midi.selectedOutputId = "new"
        precondition(store.midi.selectedOutputId == "0", "route remains locked before confirmation")
        store.abandonHeldMidiControls()
        precondition(store.midi.lockedOutputId == nil && store.abandonedMidiPads.contains(pad.id), "confirmed abandon must unlock and preserve unresolved pad")
        precondition(store.padStates[pad.id] == true && calls.count == 1, "abandon must not claim or send release")
        store.midi.outputs = [MidiOutput(id: "new", name: "New", endpoint: 88, isLocalNetworkSession: false)]
        store.midi.selectedOutputId = "new"
        store.handlePadRelease(pad)
        store.handlePadPress(pad)
        precondition(calls.count == 1 && store.padStates[pad.id] == true, "late release or press must not reroute abandoned control")
        let other = store.selectedProfile!.pads.first { $0.id == "drumkid_snare" }!
        store.handlePadPress(other)
        store.handlePadRelease(other)
        precondition(calls.count == 3 && calls[1...].allSatisfy { $0.hasPrefix("destination(88):") }, "other controls remain usable after explicit selection")
        precondition(store.abandonedMidiPads.contains(pad.id), "unresolved state remains visible")
        let ui = try! String(contentsOfFile: "Sources/LiveRigControlApp/ContentView.swift", encoding: .utf8)
        precondition(ui.contains("Button(\"Abandon held MIDI route…\") { confirmingMidiAbandon = true }"), "recovery button must only request confirmation")
        precondition(ui.contains("Button(\"Cancel\", role: .cancel) {}") && ui.contains("Button(\"Abandon and unlock\", role: .destructive) { store.abandonHeldMidiControls() }"), "confirmation must have a non-mutating cancel and explicit destructive action")
        precondition(ui.contains("This action will NOT send a MIDI release. The external device may remain active.") && ui.contains("MIDI release not sent by abandon; external device may remain active."), "confirmation and persistent UI must warn about external state")
        print("MappingStore production MIDI checks passed")
    }
}
