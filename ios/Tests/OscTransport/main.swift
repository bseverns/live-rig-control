import Foundation

@main
struct OscTransportChecks {
    @MainActor static func main() async throws {
        let client = OscClient()
        let mapping = try JSONDecoder().decode(Mapping.self, from: Data(contentsOf: URL(fileURLWithPath: "Sources/LiveRigControlApp/Resources/mappings.json")))
        let clip = mapping.profiles["heat"]!.pads.first { $0.id == "heat_clip_01" }!
        var callbacks: [(Error?) -> Void] = []
        var destinations: [String] = []
        var payloads: [Data] = []
        var events: [String] = []
        client.onEvent = { events.append($0) }
        client.transportBoundary = { endpoint, data, completion in
            destinations.append(endpoint)
            payloads.append(data)
            callbacks.append(completion)
        }
        await client.connect(host: "udp://one:9000")
        client.send(pad: clip, state: "on")
        precondition(destinations == ["udp://one:9000"])
        precondition(payloads[0].starts(with: Data("/msvp/clip/select\0".utf8)))
        callbacks[0](NSError(domain: "test", code: 1))
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(client.state == .disconnected, "asynchronous failure must disconnect")
        precondition(client.queuedCount == 0, "uncertain delivery must not be retried")
        precondition(events.contains { $0.contains("unresolved") }, "uncertain delivery must be reported")
        precondition(client.hasUnresolvedDelivery, "uncertain delivery must remain observable")
        client.send(pad: clip, state: "on")
        precondition(client.queuedCount == 1)
        await client.connect(host: "udp://two:9000")
        precondition(client.queuedCount == 0 && destinations.count == 1, "queued clip must not migrate endpoints")
        precondition(client.hasUnresolvedDelivery, "reconnecting must not turn uncertainty into confirmation")
        client.send(pad: clip, state: "on")
        precondition(destinations.last == "udp://two:9000")
        let oldCompletion = callbacks.last!
        await client.connect(host: "ws://three:9001")
        oldCompletion(NSError(domain: "late", code: 2))
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(client.state == .connected, "stale callback must not disconnect new endpoint")
        client.send(pad: clip, state: "on")
        precondition(destinations.last == "ws://three:9001")
        let json = try JSONSerialization.jsonObject(with: payloads.last!) as! [String: Any]
        precondition(json["address"] as? String == "/msvp/clip/select")
        precondition((json["args"] as? [String]) == ["clip_01"])
        callbacks.last!(NSError(domain: "ws", code: 3))
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(client.state == .disconnected && client.queuedCount == 0)
        client.disconnect()
        print("OscClient asynchronous transport checks passed")
    }
}
