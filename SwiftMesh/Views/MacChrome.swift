//
//  MacChrome.swift
//  SwiftMesh
//
//  The parts of the window that make the Mac app behave like a Mac app
//  rather than a stretched iPad one: an Add Device button at the foot of
//  the sidebar, a welcome screen with real buttons before any radio is
//  added, Settings as its own window (⌘,), and the connection shown in the
//  window subtitle and toolbar instead of an iPhone status strip.
//

import SwiftUI
import MeshCore

extension View {
    /// Settings: its own window on the Mac (SwiftMesh > Settings…), a sheet
    /// on iPhone and iPad. Setting `isPresented` opens it either way.
    func settingsPresentation(_ isPresented: Binding<Bool>) -> some View {
        modifier(SettingsPresentation(isPresented: isPresented))
    }
}

private struct SettingsPresentation: ViewModifier {
    @Binding var isPresented: Bool
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        content.onChange(of: isPresented) { _, show in
            guard show else { return }
            openSettings()
            isPresented = false
        }
        #else
        content.sheet(isPresented: $isPresented) { AppSettingsView() }
        #endif
    }
}

#if os(macOS)
/// "+ Add Device" under the device list, like the add buttons at the foot of
/// Mail's and Finder's sidebars.
struct MacSidebarFooter: View {
    @Binding var showingScanner: Bool
    @Binding var showingWiFiConnection: Bool

    var body: some View {
        HStack {
            Menu {
                Button("Bluetooth or USB…", systemImage: "antenna.radiowaves.left.and.right") {
                    showingScanner = true
                }
                Button("Wi-Fi…", systemImage: "wifi") {
                    showingWiFiConnection = true
                }
            } label: {
                Label("Add Device", systemImage: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add a MeshCore radio")
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Shown in the main area until the first radio is added.
struct MacWelcomeView: View {
    @Binding var showingScanner: Bool
    @Binding var showingWiFiConnection: Bool

    var body: some View {
        VStack(spacing: 18) {
            MeshIllustration(size: 120)
            Text("Welcome to SwiftMesh")
                .font(.largeTitle.bold())
            Text("Connect your MeshCore radio to send messages over the mesh, with no cell signal or internet.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            HStack(spacing: 12) {
                Button {
                    showingScanner = true
                } label: {
                    Label("Connect by Bluetooth or USB…", systemImage: "antenna.radiowaves.left.and.right")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                Button {
                    showingWiFiConnection = true
                } label: {
                    Label("Connect by Wi-Fi…", systemImage: "wifi")
                }
            }
            .controlSize(.large)
            .padding(.top, 6)
            Text("You can add more radios later from Add Device at the bottom of the sidebar, or File > Add Device (⇧⌘N).")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "Summit Base — Connected", for the window subtitle.
@MainActor
func macConnectionSubtitle(_ connection: DeviceConnection) -> String {
    let state: String
    switch connection.state {
    case .connected: state = String(localized: "Connected")
    case .connecting: state = String(localized: "Connecting")
    case let .reconnecting(attempt): state = String(localized: "Reconnecting (attempt \(attempt))")
    case .disconnected: state = String(localized: "Disconnected")
    case .failed: state = String(localized: "Not connected")
    }
    return "\(connection.displayName) — \(state)"
}
#endif
