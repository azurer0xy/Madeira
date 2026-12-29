// SPDX-License-Identifier: GPL-3.0-or-later
// Madeira Converter Exception: see LICENSE-EXCEPTION.md

// (loopback-status) Settings › JIT › Connection, JIT setup and first-run setup: the three things
// Enable JIT needs from this device's own network path, each with its state and its fix, checked
// before anything is enabled:
//   Wi-Fi      the loopback does not work while cellular data is in use (NWPathMonitor)
//   Tunnel     traffic to 10.7.0.1 must leave by a VPN interface whose address is in 10.7.0.0/16
//              (LocalDevVPN's tunnel, or SideStore's tunnel in WireGuard, 10.7.0.10)
//   Loopback   10.7.0.1:62078 (lockdownd) answers through that tunnel
// These are the checks Enable JIT runs itself (JITNetwork.swift, LoopbackProbe), shown one at a
// time so the player sees which one to fix. Nothing is connected here: a fix opens the app that
// connects (JITVPN.open), as the buttons of a connection problem do, and the rows are checked
// again when Madeira comes back to the foreground.
// env.MADEIRA_LOOPBACK_STATUS = 0 in madeira.cfg hides the rows. Log tag: [jit-loopback-status].

import Network
import SwiftUI
import UIKit

@MainActor final class LoopbackStatusModel: ObservableObject {
    static let shared = LoopbackStatusModel()

    static var enabled: Bool { MadeiraConfig.flag("MADEIRA_LOOPBACK_STATUS") }

    enum Item: String, CaseIterable, Identifiable {
        case wifi
        case tunnel
        case loopback

        var id: String { rawValue }

        var title: String {
            switch self {
            case .wifi: return "Wi-Fi"
            case .tunnel: return "Tunnel"
            case .loopback: return "Loopback"
            }
        }
    }

    enum State: Equatable {
        case idle
        case checking
        /// `detail` says how (the interface, the time).
        case ok(String)
        /// Not checked because an earlier item failed; `detail` says which.
        case skipped(String)
        /// `detail` says what is wrong.
        case failed(String)

        var detail: String? {
            switch self {
            case .idle, .checking: return nil
            case .ok(let detail), .skipped(let detail), .failed(let detail): return detail
            }
        }
    }

    @Published private(set) var states: [Item: State] = [:]

    private let monitor = NWPathMonitor()
    private var started = false
    private var cellularOnly = false
    private var onWiFi = false
    private var task: Task<Void, Never>?

    private init() {}

    /// From the main thread, once: keeps the network path current (cheap; no traffic).
    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let cellular = path.status == .satisfied && path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)
            let wifi = path.usesInterfaceType(.wifi)
            Task { @MainActor in
                self?.cellularOnly = cellular
                self?.onWiFi = wifi
            }
        }
        monitor.start(queue: DispatchQueue(label: "madeira.loopback-status.path", qos: .utility))
    }

    /// Checks the three items in order; a failed item leaves the ones after it skipped. A check
    /// that still runs is replaced.
    func refresh() {
        guard Self.enabled else { return }
        task?.cancel()
        task = Task { @MainActor in
            for item in Item.allCases { states[item] = .checking }

            // Wi-Fi. No network at all is fine for the loopback (it stays inside the device), but
            // WireGuard turns itself off in Airplane Mode, so it is said.
            let path = monitor.currentPath
            if cellularOnly || (path.status == .satisfied && path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)) {
                states[.wifi] = .failed(L("Cellular data is in use. The loopback to this device works on Wi-Fi only."))
            } else if path.status != .satisfied {
                states[.wifi] = .ok(L("No network. That is enough, but WireGuard turns itself off in Airplane Mode."))
            } else {
                states[.wifi] = .ok((onWiFi || path.usesInterfaceType(.wifi)) ? L("Connected") : L("Not cellular data"))
            }
            guard case .ok = states[.wifi] else {
                states[.tunnel] = .skipped(L("Checked once Wi-Fi is in use."))
                states[.loopback] = .skipped(L("Checked once Wi-Fi is in use."))
                log()
                return
            }
            guard !Task.isCancelled else { return }

            // Tunnel: which interface traffic to 10.7.0.1 would leave by, asked of the kernel
            // without sending anything (LoopbackProbe.route).
            let route = await Task.detached(priority: .userInitiated) { LoopbackProbe.route() }.value
            guard !Task.isCancelled else { return }
            if let route {
                if !route.isVPN {
                    states[.tunnel] = .failed(String(format: L("10.7.0.1 goes out through %@, not a tunnel. Connect the tunnel."), route.interface))
                } else if !route.isLocalDevVPN {
                    states[.tunnel] = .failed(String(format: L("Another VPN is on (%@, %@). iOS allows one VPN at a time: turn it off and connect the tunnel."), route.interface, route.address))
                } else {
                    states[.tunnel] = .ok(String(format: L("Through %@ (%@)"), route.interface, route.address))
                }
            } else {
                states[.tunnel] = .failed(L("This device has no route to 10.7.0.1. Connect the tunnel."))
            }
            guard case .ok = states[.tunnel] else {
                states[.loopback] = .skipped(L("Checked once the tunnel is up."))
                log()
                return
            }
            guard !Task.isCancelled else { return }

            // Loopback: a TCP connection to lockdownd through the tunnel, 0.4 s at most (LoopbackProbe.check).
            let probe = await Task.detached(priority: .userInitiated) { LoopbackProbe.check(timeout: 0.4) }.value
            guard !Task.isCancelled else { return }
            if probe.reachable {
                states[.loopback] = .ok(String(format: L("This device answered in %.0f ms"), probe.milliseconds))
            } else {
                states[.loopback] = .failed(String(format: L("The tunnel is up, but this device did not answer (%@). The app behind the tunnel must be running."), probe.detail))
            }
            log()
        }
    }

    /// One line per check; details only, nothing that identifies the device.
    private func log() {
        let words = Item.allCases.map { item -> String in
            let state = states[item] ?? .idle
            switch state {
            case .ok: return "\(item.rawValue)=ok"
            case .failed: return "\(item.rawValue)=failed"
            case .skipped: return "\(item.rawValue)=skipped"
            case .idle, .checking: return "\(item.rawValue)=unknown"
            }
        }
        LogStore.shared.log("[jit-loopback-status] " + words.joined(separator: " "))
    }

    /// True when the three items passed: the rows say so instead of guessing from Enable JIT's error.
    var ready: Bool {
        Item.allCases.allSatisfy { item in
            if case .ok = states[item] ?? .idle { return true }
            return false
        }
    }

    /// Where "Fix" leads for an item: Settings (Wi-Fi), or the app whose tunnel carries the
    /// loopback (JITVPN.open). Nothing is connected from here.
    func openFix(for item: Item) {
        LogStore.shared.log("[jit-loopback-status] fix \(item.rawValue): \(item == .wifi ? "settings" : (JITVPN.usesWireGuard ? "wireguard-steps" : "localdevvpn"))")
        if item == .wifi {
            UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
        } else {
            JITVPN.open()
        }
    }

    /// SideStore answers WireGuard's tunnel (EMProxy, 127.0.0.1:51820) only while it runs; its
    /// link is `sidestore://` (AltStore/Info.plist), declared in ours (LSApplicationQueriesSchemes).
    static var sideStoreInstalled: Bool { UIApplication.shared.canOpenURL(URL(string: "sidestore://")!) }
    func openSideStore() {
        LogStore.shared.log("[jit-loopback-status] open SideStore")
        UIApplication.shared.open(URL(string: "sidestore://")!)
    }

    /// What to do for an item, in order. The words follow the tunnel in use (JITVPN.words).
    func steps(for item: Item) -> [String] {
        switch item {
        case .wifi:
            return ["Open Settings and join a Wi-Fi network.",
                    "Leave Wi-Fi on while you enable JIT. The tunnel and this device talk only inside this device, but cellular data breaks the path between them."]
        case .tunnel:
            return JITVPN.usesWireGuard
                ? JITVPN.steps
                : ["Open LocalDevVPN and connect it.",
                   "Come back to Madeira and check again. If another VPN is on, turn it off first: iOS allows one VPN at a time."]
        case .loopback:
            return JITVPN.usesWireGuard
                ? ["Keep SideStore open in the background; don't swipe it away. It answers WireGuard's tunnel.",
                   "In SideStore, open Settings, then Developer Options, and tap Start EMProxy.",
                   "In WireGuard, turn the SideStore tunnel off and on.",
                   "Come back to Madeira and check again."]
                : ["Turn LocalDevVPN off and on.",
                   "Check that the pairing is still accepted: in JIT setup, tap Check setup.",
                   "Come back and check again."]
        }
    }
}

/// The three rows, for a Form section. Each failed row has its Fix button; a Check Again row
/// follows unless all three passed.
struct LoopbackStatusRows: View {
    @ObservedObject private var model = LoopbackStatusModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var fix: LoopbackStatusModel.Item?

    var body: some View {
        Group {
            ForEach(LoopbackStatusModel.Item.allCases) { item in
                row(item)
            }
            if !model.ready {
                Button {
                    model.refresh()
                } label: {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
            }
        }
        .sheet(item: $fix) { item in LoopbackFixSheet(item: item) }
        .onAppear {
            model.start()
            model.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refresh() }   // back from Settings, WireGuard or LocalDevVPN
        }
    }

    private func icon(_ state: LoopbackStatusModel.State) -> some View {
        let (symbol, color): (String, Color) = {
            switch state {
            case .ok: return ("checkmark.circle.fill", .green)
            case .failed: return ("exclamationmark.circle.fill", .red)
            case .skipped: return ("minus.circle", .secondary)
            case .idle, .checking: return ("circle.dotted", .secondary)
            }
        }()
        return Image(systemName: symbol).foregroundStyle(color)
    }

    @ViewBuilder
    private func row(_ item: LoopbackStatusModel.Item) -> some View {
        let state = model.states[item] ?? .idle
        HStack(spacing: 12) {
            icon(state).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                if let detail = state.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            switch state {
            case .checking:
                ProgressView()
            case .failed:
                Button("Fix") { fix = item }
                    .buttonStyle(.borderless)
            default:
                EmptyView()
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// Settings › JIT: the rows under their own header.
struct LoopbackStatusSection: View {
    var body: some View {
        Section {
            LoopbackStatusRows()
        } header: {
            Text("Connection")
        } footer: {
            Text("What Enable JIT needs from this device's own network path, checked here before anything is enabled. Once JIT is on, the tunnel can be turned off again.")
        }
    }
}

/// An item's steps and the apps to open; closes with Check Again.
struct LoopbackFixSheet: View {
    let item: LoopbackStatusModel.Item
    @ObservedObject private var model = LoopbackStatusModel.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let detail = model.states[item]?.detail {
                        Text(detail).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section {
                    ForEach(Array(model.steps(for: item).enumerated()), id: \.offset) { index, step in
                        Text(verbatim: "\(index + 1). \(L(step))").fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text("Steps")
                }
                Section {
                    if item == .wifi {
                        Button { dismiss(); model.openFix(for: item) } label: {
                            Label("Open Settings", systemImage: "gear")
                        }
                    } else {
                        if JITVPN.usesWireGuard {
                            if LoopbackStatusModel.sideStoreInstalled {
                                Button { model.openSideStore() } label: {
                                    Label("Open SideStore", systemImage: "arrow.up.forward.app")
                                }
                            }
                        } else {
                            Button { model.openFix(for: item) } label: {
                                Label(JITVPN.actionTitle, systemImage: "network")
                            }
                        }
                    }
                }
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Check Again") { dismiss(); model.refresh() }
                }
            }
        }
    }
}
