import AppKit
import Carbon.HIToolbox
import Darwin
import SwiftUI

@main
@MainActor
final class SpeedBarApp: NSObject, NSApplicationDelegate {
    private static let shortcutPreference = "globalShortcutEnabled"
    private static let shortcutSignature: OSType = 0x53504252 // SPBR
    private let test = TestModel()
    private lazy var network = NetworkInfoModel()
    private let popover = NSPopover()
    private let menu = NSMenu()
    private var statusItem: NSStatusItem?
    private var shortcutItem: NSMenuItem?
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?

    static func main() {
        let app = NSApplication.shared
        let delegate = SpeedBarApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: 28)
        let icon = NSImage(systemSymbolName: "speedometer", accessibilityDescription: "SpeedBar")
        let iconStyle = NSImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        item.button?.image = icon?.withSymbolConfiguration(iconStyle)
        item.button?.toolTip = "SpeedBar"
        item.button?.target = self
        item.button?.action = #selector(statusButtonClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item

        menu.addItem(menuItem("Open SpeedBar", action: #selector(openFromMenu)))
        let shortcut = menuItem("Enable Keyboard Shortcut (⌘⌃⇧E)", action: #selector(toggleShortcut))
        menu.addItem(shortcut)
        shortcutItem = shortcut
        menu.addItem(.separator())
        menu.addItem(menuItem("Quit SpeedBar", action: #selector(quit), keyEquivalent: "q"))

        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        if UserDefaults.standard.bool(forKey: Self.shortcutPreference), enableShortcut() {
            shortcut.state = .on
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        disableShortcut()
    }

    private func menuItem(_ title: String, action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }

    @objc private func statusButtonClicked(_ button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
        let isControlClick = event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true
        guard isRightClick || isControlClick else {
            showPanel()
            return
        }

        popover.close()
        let bottom = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        button.highlight(true)
        defer { button.highlight(false) }
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: bottom), in: button)
    }

    @objc private func openFromMenu() {
        // Let AppKit dismiss the status menu before presenting the popover.
        DispatchQueue.main.async { [weak self] in self?.showPanel() }
    }

    private func showPanel() {
        guard let button = statusItem?.button, !popover.isShown else { return }
        if popover.contentViewController == nil {
            popover.contentViewController = NSHostingController(
                rootView: SpeedPanel(test: test, network: network).preferredColorScheme(.dark)
            )
        }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    @objc private func toggleShortcut() {
        if hotKey != nil {
            disableShortcut()
            shortcutItem?.state = .off
            UserDefaults.standard.set(false, forKey: Self.shortcutPreference)
        } else if enableShortcut() {
            shortcutItem?.state = .on
            UserDefaults.standard.set(true, forKey: Self.shortcutPreference)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Couldn’t enable ⌘⌃⇧E"
            alert.informativeText = "The shortcut may already be in use by another app or macOS."
            alert.runModal()
        }
    }

    private func enableShortcut() -> Bool {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = GetApplicationEventTarget()
        let handlerStatus = InstallEventHandler(target, { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier
            )
            guard status == noErr, identifier.signature == 0x53504252, identifier.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            DispatchQueue.main.async {
                guard let app = NSApp.delegate as? SpeedBarApp, app.hotKey != nil else { return }
                app.showPanel()
            }
            return noErr
        }, 1, &event, nil, &hotKeyHandler)
        guard handlerStatus == noErr else { return false }

        let identifier = EventHotKeyID(signature: Self.shortcutSignature, id: 1)
        let modifiers = UInt32(cmdKey | controlKey | shiftKey)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_E), modifiers, identifier, target, 0, &hotKey)
        guard status == noErr else {
            disableShortcut()
            return false
        }
        return true
    }

    private func disableShortcut() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
        hotKey = nil
        hotKeyHandler = nil
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

@MainActor
private final class TestModel: ObservableObject {
    @Published var phase = "Ready to test"
    @Published var download: Double?
    @Published var upload: Double?
    @Published var ping: Double?
    @Published var serverEdge: String?
    private(set) var networkRevision: UUID?
    @Published var error: String?
    @Published var finished = false
    @Published var isUploading = false
    @Published private(set) var running = false
    private var task: Task<Void, Never>?

    func start(on revision: UUID) {
        guard !running else { return }
        download = nil
        upload = nil
        ping = nil
        serverEdge = nil
        networkRevision = revision
        error = nil
        finished = false
        isUploading = false
        running = true

        task = Task {
            defer {
                running = false
                task = nil
            }
            do {
                try await SpeedTest().run { event in
                    guard !Task.isCancelled else { return }
                    switch event {
                    case .phase(let label): phase = label
                    case .ping(let value): ping = value
                    case .rate(let value, let uploading):
                        isUploading = uploading
                        if uploading { upload = value } else { download = value }
                    case .server(let edge): serverEdge = edge
                    }
                }
                try Task.checkCancellation()
                finished = true
                phase = "Test complete"
            } catch {
                if Task.isCancelled {
                    phase = "Test cancelled"
                } else {
                    phase = "Test failed"
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
    }
}

private struct SpeedPanel: View {
    @ObservedObject var test: TestModel
    @ObservedObject var network: NetworkInfoModel
    @State private var networkExpanded = true
    @State private var copiedAddress: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let mint = Color(red: 0.45, green: 0.95, blue: 0.77)
    private let lilac = Color(red: 0.78, green: 0.66, blue: 1)
    private let surface = Color(white: 0.095)

    private var showingUpload: Bool { test.isUploading && !test.finished }
    private var gaugeValue: Double? { showingUpload ? test.upload : test.download }
    private var gaugeColor: Color { showingUpload ? lilac : mint }

    private static let macOSVersion: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var product = "\(version.majorVersion).\(version.minorVersion)"
        if version.patchVersion != 0 {
            product += ".\(version.patchVersion)"
        }

        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else {
            return "macOS \(product)"
        }
        var buffer = [CChar](repeating: 0, count: size)
        let result = buffer.withUnsafeMutableBytes { bytes in
            sysctlbyname("kern.osversion", bytes.baseAddress, &size, nil, 0)
        }
        guard result == 0 else { return "macOS \(product)" }
        return "macOS \(product) · Build \(String(cString: buffer))"
    }()

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Image(systemName: "speedometer").foregroundStyle(mint)
                Text("SpeedBar").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Image(systemName: "power").padding(4)
                }
                .buttonStyle(.plain)
                .help("Quit SpeedBar")
                .accessibilityLabel("Quit SpeedBar")
            }

            VStack(spacing: 3) {
                ZStack {
                    gaugeArc(stroke: .white.opacity(0.09), progress: 1)
                    gaugeArc(stroke: gaugeColor, progress: min(1, log10(1 + (gaugeValue ?? 0)) / 3))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: gaugeValue)

                    VStack(spacing: 3) {
                        Text(formatted(gaugeValue))
                            .font(.system(size: 40, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text("\(showingUpload ? "UPLOAD" : "DOWNLOAD") / Mbps")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(gaugeColor)
                    }
                    .frame(width: 146)
                    .padding(.top, 15)
                    .accessibilityHidden(true)
                }
                .frame(width: 184, height: 184)

                HStack(spacing: 6) {
                    if test.running {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                    Text(test.phase)
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
            }
            .padding(.bottom, 3)

            HStack(spacing: 6) {
                metric("Download", icon: "arrow.down", value: test.download, unit: "Mbps", color: mint)
                metric("Upload", icon: "arrow.up", value: test.upload, unit: "Mbps", color: lilac)
                metric("Ping", icon: "waveform.path", value: test.ping, unit: "ms", color: .white)
                    .help("Median round-trip time over HTTPS")
            }

            networkInformation

            if let error = test.error {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                if test.running { test.cancel() } else { test.start(on: network.revision) }
            } label: {
                Text(test.running ? "Cancel test" : test.finished ? "Test again" : "Run speed test")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .foregroundStyle(test.running ? .white : .black)
                    .background(test.running ? surface : mint, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)

            Text(Self.macOSVersion)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 344)
        .background(Color(white: 0.055))
    }

    private func gaugeArc(stroke: Color, progress: Double) -> some View {
        Circle()
            .trim(from: 0, to: progress * 0.75)
            .stroke(stroke, style: StrokeStyle(lineWidth: 8, lineCap: .round))
            .rotationEffect(.degrees(135))
            .padding(5)
            .accessibilityHidden(true)
    }

    private func formatted(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(1))) ?? "—"
    }

    private func metric(_ name: String, icon: String, value: Double?, unit: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(name, systemImage: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(color)
            Text(formatted(value))
                .font(.system(size: 17, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(unit)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(surface, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private var networkInformation: some View {
        let measuredEdge = test.networkRevision == network.revision ? test.serverEdge : nil
        let serverLocation = network.location(for: measuredEdge ?? network.remote?.edge)

        return DisclosureGroup(isExpanded: $networkExpanded) {
            VStack(spacing: 7) {
                Divider()
                networkRow("Interface", value: network.local?.interface)
                networkRow("Local IP", value: network.local?.address, copyable: true)
                networkRow("Public IP", value: network.remote?.address, copyable: true)
                networkRow("Gateway", value: network.local?.gateway, copyable: true)
                Divider()
                networkRow("ISP", value: network.remote?.provider)
                networkRow("IP location", value: network.remote?.location)
                networkRow("Test server", value: serverLocation.map { "Cloudflare · \($0)" } ?? "Cloudflare")
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "network").foregroundStyle(mint)
                Text("Network Information").fontWeight(.semibold)
                if network.refreshing {
                    ProgressView().controlSize(.mini)
                        .accessibilityLabel("Refreshing network information")
                }
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .tint(mint)
        .padding(10)
        .background(surface, in: RoundedRectangle(cornerRadius: 10))
        .task(id: copiedAddress) {
            guard copiedAddress != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            copiedAddress = nil
        }
        .onChange(of: network.revision) { _ in copiedAddress = nil }
    }

    private func networkRow(_ label: String, value: String?, copyable: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            Text(value ?? "—")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if copyable, let value {
                let copied = copiedAddress == label
                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    if pasteboard.setString(value, forType: .string) {
                        copiedAddress = label
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "document.on.document")
                        .foregroundStyle(copied ? mint : .secondary)
                        .frame(width: 22, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(copied ? "Copied" : "Copy \(label)")
                .accessibilityLabel(copied ? "\(label) copied" : "Copy \(label)")
            }
        }
    }
}
