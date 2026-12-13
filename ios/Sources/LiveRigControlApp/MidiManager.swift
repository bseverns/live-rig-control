import AVFoundation
import CoreMIDI
import Darwin
import Foundation

@MainActor
final class MidiManager: ObservableObject {
    private static let selectedOutputKey = "midi_output_id"
    private static let virtualSourceDisplayName = "LiveRigControl"
    static let virtualOutputId = "virtual-source"

    @Published var outputs: [MidiOutput] = []
    @Published var isVirtualSourceActive = false
    @Published var virtualSourceName = MidiManager.virtualSourceDisplayName
    // ponytail: one selected route stays fixed until every held control releases.
    @Published var lockedOutputId: String? {
        didSet {
            if lockedOutputId == nil {
                lockedRoute = nil
                lockedStableId = nil
            } else if oldValue == nil {
                lockedRoute = unlockedRoute()
                let matches = outputs.filter { $0.id == lockedOutputId }
                if matches.count == 1 && matches[0].hasStableId { lockedStableId = matches[0].id }
            }
        }
    }
    private var lockedRoute: SendRoute?
    private var lockedStableId: String?
    @Published var selectedOutputId: String = UserDefaults.standard.string(forKey: MidiManager.selectedOutputKey) ?? "" {
        didSet {
            if let lockedOutputId, selectedOutputId != lockedOutputId {
                selectedOutputId = lockedOutputId
                onEvent?("MIDI output cannot change while a control is held")
            }
            UserDefaults.standard.set(selectedOutputId, forKey: MidiManager.selectedOutputKey)
        }
    }
    var onEvent: ((String) -> Void)?
    enum SendRoute { case destination(MIDIEndpointRef), virtualSource(MIDIEndpointRef) }
    enum SendResult: Equatable { case accepted, unavailable, failed(OSStatus) }
    var sendBoundary: ((SendRoute, [UInt8]) -> OSStatus)?

    private var client = MIDIClientRef()
    private var outPort = MIDIPortRef()
    var virtualSource = MIDIEndpointRef()
    private var networkSessionObserver: NSObjectProtocol?
    private var networkContactsObserver: NSObjectProtocol?

    func setup() {
        configureAudioSession()
        #if targetEnvironment(simulator)
        outputs = []
        selectedOutputId = ""
        isVirtualSourceActive = false
        onEvent?("MIDI unavailable in iOS Simulator")
        #else
        configureNetworkSession()
        startObservingNetworkSession()

        let clientStatus = MIDIClientCreate(
            "LiveRigControl" as CFString,
            midiNotify,
            UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            &client
        )
        guard clientStatus == noErr else {
            onEvent?("MIDI client create failed: \(clientStatus)")
            return
        }

        let sourceStatus = MIDISourceCreate(
            client,
            MidiManager.virtualSourceDisplayName as CFString,
            &virtualSource
        )
        guard sourceStatus == noErr else {
            onEvent?("MIDI virtual source create failed: \(sourceStatus)")
            return
        }
        isVirtualSourceActive = true
        virtualSourceName = MidiManager.endpointName(virtualSource, fallback: MidiManager.virtualSourceDisplayName)
        onEvent?("MIDI virtual source: \(virtualSourceName)")

        let portStatus = MIDIOutputPortCreate(client, "Out" as CFString, &outPort)
        if portStatus != noErr {
            onEvent?("MIDI output port create failed: \(portStatus)")
        }

        refreshOutputs()
        #endif
    }

    func refreshOutputs() {
        #if targetEnvironment(simulator)
        outputs = []
        selectedOutputId = ""
        #else
        var results: [MidiOutput] = []
        let count = MIDIGetNumberOfDestinations()
        let localNetworkDestinationId = MidiManager.endpointId(
            MIDINetworkSession.default().destinationEndpoint()
        )

        for index in 0..<count {
            let endpoint = MIDIGetDestination(index)
            let name = MidiManager.endpointName(endpoint, fallback: "Output \(index + 1)")
            let stableId = MidiManager.endpointId(endpoint)
            let id = stableId ?? "\(index)"
            let output = MidiOutput(
                id: id,
                name: name,
                endpoint: endpoint,
                isLocalNetworkSession: stableId != nil && stableId == localNetworkDestinationId,
                hasStableId: stableId != nil
            )
            results.append(output)
        }

        updateOutputs(results)
        let outputNames = outputs.map(\.name).joined(separator: ", ")
        if outputNames.isEmpty {
            onEvent?("MIDI outputs: 0")
        } else {
            onEvent?("MIDI outputs: \(outputs.count) [\(outputNames)]")
        }
        if let selected = outputs.first(where: { $0.id == selectedOutputId }) {
            onEvent?("MIDI selected output: \(selected.name)")
        }
        #endif
    }

    func updateOutputs(_ results: [MidiOutput]) {
        outputs = results
        if let lockedStableId {
            let matches = results.filter { $0.id == lockedStableId }
            // ponytail: rebind only a unique CoreMIDI identity, never an index fallback.
            lockedRoute = matches.count == 1 && matches[0].hasStableId ? .destination(matches[0].endpoint) : nil
        } else if lockedOutputId != nil, case .destination = lockedRoute {
            // Index-based identities cannot prove a destination survived a refresh.
            lockedRoute = nil
        }
        if selectedOutputId.isEmpty {
            selectedOutputId = outputs.first(where: { !$0.isLocalNetworkSession })?.id ?? outputs.first?.id ?? (isVirtualSourceActive ? Self.virtualOutputId : "")
        }
    }

    @discardableResult
    func sendNote(channel: Int, note: Int, onVelocity: Int, offVelocity: Int, isOn: Bool) -> SendResult {
        let safeChannel = clampChannel(channel)
        let safeNote = clampDataByte(note)
        let rawVelocity = isOn ? onVelocity : offVelocity
        let safeVelocity = clampDataByte(rawVelocity)
        logClampIfNeeded(label: "channel", original: channel, clamped: safeChannel)
        logClampIfNeeded(label: "note", original: note, clamped: safeNote)
        logClampIfNeeded(label: "velocity", original: rawVelocity, clamped: safeVelocity)
        let status: UInt8 = (isOn ? 0x90 : 0x80) + UInt8(safeChannel - 1)
        let bytes: [UInt8] = [status, UInt8(safeNote), UInt8(safeVelocity)]
        return sendPacket(bytes: bytes)
    }

    @discardableResult
    func sendCC(channel: Int, cc: Int, value: Int) -> SendResult {
        let safeChannel = clampChannel(channel)
        let safeCc = clampDataByte(cc)
        let safeValue = clampDataByte(value)
        logClampIfNeeded(label: "channel", original: channel, clamped: safeChannel)
        logClampIfNeeded(label: "cc", original: cc, clamped: safeCc)
        logClampIfNeeded(label: "value", original: value, clamped: safeValue)
        let status: UInt8 = 0xB0 + UInt8(safeChannel - 1)
        let bytes: [UInt8] = [status, UInt8(safeCc), UInt8(safeValue)]
        return sendPacket(bytes: bytes)
    }

    @discardableResult
    func sendProgramChange(channel: Int, program: Int, bankMsb: Int?, bankLsb: Int?) -> SendResult {
        guard let route = selectedRoute() else { return .unavailable }
        let safeChannel = clampChannel(channel)
        let safeProgram = clampDataByte(program)
        logClampIfNeeded(label: "channel", original: channel, clamped: safeChannel)
        logClampIfNeeded(label: "program", original: program, clamped: safeProgram)
        if let bankMsb {
            let safeMsb = clampDataByte(bankMsb)
            logClampIfNeeded(label: "bankMsb", original: bankMsb, clamped: safeMsb)
            let status: UInt8 = 0xB0 + UInt8(safeChannel - 1)
            let result = sendPacket(bytes: [status, 0x00, UInt8(safeMsb)], route: route)
            guard result == .accepted else { return result }
        }
        if let bankLsb {
            let safeLsb = clampDataByte(bankLsb)
            logClampIfNeeded(label: "bankLsb", original: bankLsb, clamped: safeLsb)
            let status: UInt8 = 0xB0 + UInt8(safeChannel - 1)
            let result = sendPacket(bytes: [status, 0x20, UInt8(safeLsb)], route: route)
            guard result == .accepted else { return result }
        }
        let status: UInt8 = 0xC0 + UInt8(safeChannel - 1)
        return sendPacket(bytes: [status, UInt8(safeProgram)], route: route)
    }

    @discardableResult
    func sendRealtime(_ message: String) -> SendResult {
        let status: UInt8?
        switch message {
        case "start":
            status = 0xFA
        case "continue":
            status = 0xFB
        case "stop":
            status = 0xFC
        default:
            status = nil
        }
        guard let status else { return .unavailable }
        return sendPacket(bytes: [status])
    }

    @discardableResult
    func sendPacket(bytes: [UInt8]) -> SendResult {
        guard let route = selectedRoute() else { return .unavailable }
        return sendPacket(bytes: bytes, route: route)
    }

    private func selectedRoute() -> SendRoute? {
        if lockedOutputId != nil { return lockedRoute }
        return unlockedRoute()
    }

    private func unlockedRoute() -> SendRoute? {
        if !selectedOutputId.isEmpty && selectedOutputId != Self.virtualOutputId {
            guard let output = outputs.first(where: { $0.id == selectedOutputId }) else {
                onEvent?("MIDI selected output unavailable")
                return nil
            }
            return .destination(output.endpoint)
        } else if virtualSource != 0 {
            return .virtualSource(virtualSource)
        } else {
            onEvent?("MIDI no output selected")
            return nil
        }
    }

    private func sendPacket(bytes: [UInt8], route: SendRoute) -> SendResult {
        let status: OSStatus
        if let sendBoundary {
            status = sendBoundary(route, bytes)
        } else {
            #if targetEnvironment(simulator)
            onEvent?("MIDI send ignored in simulator")
            return .unavailable
            #else
            if case .destination = route, outPort == 0 {
                onEvent?("MIDI output port unavailable")
                return .unavailable
            }
            guard !bytes.isEmpty else { return .unavailable }
            var packetList = MIDIPacketList()
            status = bytes.withUnsafeBytes { buffer in
                let packet = MIDIPacketListInit(&packetList)
                let added: UnsafeMutablePointer<MIDIPacket>? = MIDIPacketListAdd(
                    &packetList, MemoryLayout<MIDIPacketList>.size, packet,
                    MIDITimeStamp(mach_absolute_time()), buffer.count,
                    buffer.bindMemory(to: UInt8.self).baseAddress!
                )
                guard added != nil else { return OSStatus(-50) }
                switch route {
                case .destination(let endpoint): return MIDISend(outPort, endpoint, &packetList)
                case .virtualSource(let endpoint): return MIDIReceived(endpoint, &packetList)
                }
            }
            #endif
        }
        if status != noErr {
            onEvent?("MIDI send failed: \(status)")
            return .failed(status)
        }
        onEvent?("MIDI locally accepted \(bytes.count) byte(s); delivery unconfirmed")
        return .accepted
    }

    deinit {
        if let networkSessionObserver {
            NotificationCenter.default.removeObserver(networkSessionObserver)
        }
        if let networkContactsObserver {
            NotificationCenter.default.removeObserver(networkContactsObserver)
        }
        if outPort != 0 {
            MIDIPortDispose(outPort)
        }
        if virtualSource != 0 {
            MIDIEndpointDispose(virtualSource)
        }
        if client != 0 {
            MIDIClientDispose(client)
        }
    }

    private static func endpointName(_ endpoint: MIDIEndpointRef, fallback: String) -> String {
        var name: Unmanaged<CFString>?
        let status = MIDIObjectGetStringProperty(endpoint, kMIDIPropertyName, &name)
        if status == noErr, let value = name?.takeRetainedValue() {
            return value as String
        }
        return fallback
    }

    private static func endpointId(_ endpoint: MIDIEndpointRef) -> String? {
        var uniqueId: Int32 = 0
        let status = MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueId)
        guard status == noErr, uniqueId != 0 else { return nil }
        return String(uniqueId)
    }

    private func clampChannel(_ channel: Int) -> Int {
        min(16, max(1, channel))
    }

    private func clampDataByte(_ value: Int) -> Int {
        min(127, max(0, value))
    }

    private func logClampIfNeeded(label: String, original: Int, clamped: Int) {
        guard original != clamped else { return }
        onEvent?("MIDI clamped \(label): \(original) -> \(clamped)")
    }

    private func configureNetworkSession() {
        let session = MIDINetworkSession.default()
        if session.isEnabled == false {
            session.isEnabled = true
        }
        session.connectionPolicy = .hostsInContactList

        let displayName = session.localName.isEmpty ? "Session 1" : session.localName
        onEvent?("Network MIDI enabled for hosts in the contact list: \(displayName) port \(session.networkPort)")

        let sourceName = MidiManager.endpointName(session.sourceEndpoint(), fallback: "Network Source")
        let destinationName = MidiManager.endpointName(session.destinationEndpoint(), fallback: "Network Destination")
        onEvent?("Network MIDI endpoints: src=\(sourceName) dst=\(destinationName)")

        let connectionCount = session.connections().count
        if connectionCount > 0 {
            onEvent?("Network MIDI connections: \(connectionCount)")
        }
    }

    private func startObservingNetworkSession() {
        let center = NotificationCenter.default
        networkSessionObserver = center.addObserver(
            forName: Notification.Name(rawValue: MIDINetworkNotificationSessionDidChange),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let session = MIDINetworkSession.default()
                self.onEvent?("Network MIDI session changed: \(session.connections().count) connection(s)")
                self.refreshOutputs()
            }
        }

        networkContactsObserver = center.addObserver(
            forName: Notification.Name(rawValue: MIDINetworkNotificationContactsDidChange),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onEvent?("Network MIDI contacts changed")
            }
        }
    }

    private func configureAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            onEvent?("AVAudioSession configured")
        } catch {
            onEvent?("AVAudioSession error: \(error.localizedDescription)")
        }
        #else
        onEvent?("AVAudioSession not available on macOS")
        #endif
    }
}

struct MidiOutput: Identifiable, Hashable {
    let id: String
    let name: String
    let endpoint: MIDIEndpointRef
    let isLocalNetworkSession: Bool
    var hasStableId: Bool = false
}

private let midiNotify: MIDINotifyProc = { _, refCon in
    guard let refCon else { return }
    let manager = Unmanaged<MidiManager>.fromOpaque(refCon).takeUnretainedValue()
    DispatchQueue.main.async {
        manager.refreshOutputs()
    }
}
