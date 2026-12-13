import Foundation

// Compile the production MappingStore and Models; stub only transport boundaries.
protocol ObservableObject {}
@propertyWrapper struct Published<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
@MainActor final class MidiManager {
    enum SendResult: Equatable { case accepted, unavailable, failed(Int32) }
    var onEvent: ((String) -> Void)?
    var events: [String] = []
    var selectedOutputId = "A"
    var lockedOutputId: String?
    var routeAvailable = true
    func setup() {}
    func sendNote(channel: Int, note: Int, onVelocity: Int, offVelocity: Int, isOn: Bool) -> SendResult { events.append("note:\(note):\(isOn)"); return .accepted }
    func sendCC(channel: Int, cc: Int, value: Int) -> SendResult { events.append("cc:\(cc):\(value)"); return .accepted }
    func sendProgramChange(channel: Int, program: Int, bankMsb: Int?, bankLsb: Int?) -> SendResult { .accepted }
    func sendRealtime(_ message: String) -> SendResult { .accepted }
}
@MainActor final class OscClient {
    enum ConnectionState { case disconnected, connected }
    var state: ConnectionState = .connected
    var connectedHost = "host-a"
    var onEvent: ((String) -> Void)?
    var events: [String] = []
    func connect(host: String) async { state = .connected }
    func disconnect() { state = .disconnected }
    func send(pad: Pad, state: String, queuePolicy: String? = nil) { events.append("\(pad.id):\(state)") }
    func send(pad: Pad, value: Int) {}
}

@main struct RoutingTest {
    @MainActor static func main() async {
        UserDefaults.standard.removeObject(forKey: "osc_enabled")
        let store = MappingStore()
        store.logs.isEnabled = true
        await store.loadMappings()
        store.selectProfile("heat")
        guard let profile = store.selectedProfile else { fatalError("HEAT mapping missing") }
        func pad(_ id: String) -> Pad { profile.pads.first { $0.id == id }! }
        let scene = pad("heat_cue_payday"), clip = pad("heat_clip_01")
        let blackout = pad("heat_blackout"), effect = pad("heat_effect_feedback")
        for enabled in [true, false] {
            store.oscEnabled = enabled
            store.handlePadPress(scene)
            store.handlePadRelease(scene)
            store.handlePadPress(effect)
            store.handlePadRelease(effect)
            store.handlePadTap(clip)
            store.handlePadTap(blackout)
            precondition(store.osc.events.isEmpty && store.midi.events.isEmpty, "unverified HEAT control must not transmit")
            precondition([scene, clip, blackout, effect].allSatisfy { store.padStates[$0.id] != true }, "blocked commands must not claim active")
        }
        store.padStates[clip.id] = true
        store.padStates[blackout.id] = true
        store.padStates[effect.id] = true
        store.handlePadTap(pad("heat_clip_02"))
        store.handlePadTap(blackout)
        store.handlePadRelease(effect)
        precondition(store.padStates[clip.id] == true && store.padStates[blackout.id] == true && store.padStates[effect.id] == true, "unresolved state must not be cleared")
        precondition(store.osc.events.isEmpty && store.midi.events.isEmpty, "blocked release must not switch route")
        let alias = store.profiles.first { $0.id == "msvp" }!.pads.first { $0.id == "vid_state_blackout" }!
        store.oscEnabled = true
        store.handlePadTap(alias)
        precondition(!store.osc.events.contains("vid_state_blackout:on") && store.padStates[alias.id] != true, "HEAT context must block the shared OSC alias")
        store.safeBlackout()
        precondition(!store.osc.events.contains("vid_state_blackout:on"), "safe blackout must not bypass HEAT block via OSC alias")
        precondition(!store.midi.events.contains("note:63:true") && !store.osc.events.contains("heat_blackout:on"), "safe blackout must not send unverified HEAT route")
        precondition(store.logs.entries.contains { $0.message.contains("HEAT") && $0.message.contains("unresolved") }, "operator must receive unresolved status")
        precondition(!store.logs.entries.contains { $0.message == "Safe blackout executed" }, "partial blackout must not claim success")
        precondition(store.safetyStatus?.contains("incomplete") == true, "incomplete blackout must be visible")
        store.selectProfile("msvp")
        store.oscEnabled = true
        store.handlePadTap(alias)
        precondition(!store.osc.events.contains("vid_state_blackout:on") && store.padStates[alias.id] != true, "MSVP alias reaches the same unresolved blackout endpoint")
        let otherScene = store.selectedProfile!.pads.first { $0.id == "vid_scene_intro" }!
        store.handlePadTap(otherScene)
        precondition(store.osc.events.contains("vid_scene_intro:on"), "unrelated profile must still route")
        print("MappingStore HEAT fail-closed checks passed")
    }
}
