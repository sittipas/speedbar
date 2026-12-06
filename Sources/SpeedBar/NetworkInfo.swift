import Foundation
import SwiftUI
import SystemConfiguration

struct LocalConnection {
    let interfaceName: String?
    let interface: String?
    let address: String?
    let gateway: String?

    init(store: SCDynamicStore) {
        func read(_ key: String) -> [String: Any] {
            SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] ?? [:]
        }

        // Keep the interface, address, and gateway in the same address family.
        let ipv4 = read("State:/Network/Global/IPv4")
        let family = ipv4["PrimaryInterface"] != nil ? "IPv4" : "IPv6"
        let route = family == "IPv4" ? ipv4 : read("State:/Network/Global/IPv6")
        guard let name = route["PrimaryInterface"] as? String else {
            interfaceName = nil
            interface = nil
            address = nil
            gateway = nil
            return
        }

        interfaceName = name
        let addresses = read("State:/Network/Interface/\(name)/\(family)")["Addresses"] as? [String] ?? []
        address = addresses.first { !$0.lowercased().hasPrefix("fe80:") } ?? addresses.first
        gateway = route["Router"] as? String
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        let hardware = interfaces.first { SCNetworkInterfaceGetBSDName($0) as String? == name }
        let type = hardware.flatMap { SCNetworkInterfaceGetInterfaceType($0) as String? }
        if type == kSCNetworkInterfaceTypeIEEE80211 as String {
            interface = "Wi-Fi (\(name))"
        } else if type == kSCNetworkInterfaceTypeEthernet as String {
            interface = "Ethernet (\(name))"
        } else {
            interface = Self.isTunnel(name) ? "VPN (\(name))" : name
        }
    }
    static func isTunnel(_ name: String) -> Bool {
        ["utun", "tun", "tap", "ipsec", "ppp"].contains { name.hasPrefix($0) }
    }
}

struct PublicConnection {
    let address: String?
    let provider: String?
    let location: String?
    let edge: String?

    private struct IPInfo: Decodable {
        let ip: String?
        let org: String?
        let city: String?
        let region: String?
        let country: String?
    }

    private struct Status: Decodable {
        struct Component: Decodable { let name: String }
        let components: [Component]
    }

    static func lookup(using session: URLSession) async -> Self {
        async let traceData = fetch("https://speed.cloudflare.com/cdn-cgi/trace", using: session)
        async let ipData = fetch("https://ipinfo.io/json", using: session)

        let trace = await traceData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let fields = trace.split(separator: "\n").reduce(into: [String: String]()) { fields, line in
            let pair = line.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { fields[String(pair[0])] = String(pair[1]) }
        }
        let info = await ipData.flatMap { try? JSONDecoder().decode(IPInfo.self, from: $0) }
        // Independent services may observe different public addresses on dual-stack or split VPNs.
        // Use IPinfo's address with its own ISP and location to keep those fields consistent.
        let provider = info?.org?.replacingOccurrences(
            of: #"^AS[0-9]+\s+"#, with: "", options: .regularExpression
        )
        let country = (info?.country ?? fields["loc"]).flatMap { Locale.current.localizedString(forRegionCode: $0) }
        var places: [String] = []
        for place in [info?.city, info?.region, country].compactMap({ $0 }) where !places.contains(place) {
            places.append(place)
        }
        return Self(
            address: info?.ip ?? fields["ip"],
            provider: provider,
            location: places.isEmpty ? nil : places.joined(separator: ", "),
            edge: fields["colo"]
        )
    }

    static func serverLocations(using session: URLSession) async -> [String: String] {
        guard let data = await fetch("https://www.cloudflarestatus.com/api/v2/components.json", using: session),
              let status = try? JSONDecoder().decode(Status.self, from: data) else { return [:] }
        var cities: [String: String] = [:]
        for component in status.components {
            if let range = component.name.range(of: #"\([A-Z]{3}\)$"#, options: .regularExpression) {
                let code = component.name[range].dropFirst().dropLast()
                let city = component.name[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                cities[String(code)] = city.trimmingCharacters(in: CharacterSet(charactersIn: " -")) + " (\(code))"
            }
        }
        return cities
    }

    private static func fetch(_ url: String, using session: URLSession) async -> Data? {
        let request = URLRequest(url: URL(string: url)!, timeoutInterval: 5)
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return data
    }
}

@MainActor
final class NetworkInfoModel: ObservableObject {
    @Published private(set) var local: LocalConnection?
    @Published private(set) var remote: PublicConnection?
    @Published private(set) var refreshing = false
    @Published private(set) var revision = UUID()
    @Published private(set) var locations: [String: String] = [:]

    private var store: SCDynamicStore?
    private var refreshTask: Task<Void, Never>?
    private var directoryTask: Task<Void, Never>?
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config)
    }()

    init() {
        var context = SCDynamicStoreContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        store = SCDynamicStoreCreate(nil, "SpeedBar" as CFString, { _, keys, pointer in
            guard let pointer else { return }
            let model = Unmanaged<NetworkInfoModel>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated {
                let changed = keys as? [String] ?? []
                if changed.contains(where: model.isRelevantChange) {
                    model.connectionChanged()
                }
            }
        }, &context)
        if let store {
            SCDynamicStoreSetNotificationKeys(store, nil, [
                "State:/Network/Global/(IPv4|IPv6|DNS|Proxies)",
                "State:/Network/Interface/[^/]+/(IPv4|IPv6|Link|AirPort)"
            ] as CFArray)
            SCDynamicStoreSetDispatchQueue(store, .main)
        }
        connectionChanged(debounce: false)
    }

    deinit {
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
        refreshTask?.cancel()
        directoryTask?.cancel()
        session.invalidateAndCancel()
    }

    func location(for edge: String?) -> String? {
        edge.map { locations[$0] ?? $0 }
    }

    private func isRelevantChange(_ key: String) -> Bool {
        if key.hasPrefix("State:/Network/Global/") { return true }
        let parts = key.split(separator: "/")
        guard parts.count == 5 else { return false }
        let name = String(parts[3])
        return name == local?.interfaceName || LocalConnection.isTunnel(name)
    }

    private func connectionChanged(debounce: Bool = true) {
        refreshTask?.cancel()
        revision = UUID()
        let currentRevision = revision
        local = store.map(LocalConnection.init)
        remote = nil
        refreshing = false
        guard local?.interface != nil else { return }

        refreshing = true
        let session = self.session
        refreshTask = Task { [weak self] in
            if debounce {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let info = await PublicConnection.lookup(using: session)
            guard let self, revision == currentRevision, !Task.isCancelled else { return }
            remote = info
            refreshing = false
        }
        if locations.isEmpty, directoryTask == nil {
            directoryTask = Task { [weak self] in
                let directory = await PublicConnection.serverLocations(using: session)
                guard let self, !Task.isCancelled else { return }
                locations = directory
                directoryTask = nil
            }
        }
    }
}
