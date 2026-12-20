//
//  MeshWideFeedSourceView.swift
//  SwiftMesh
//
//  Map Options › Mesh-Wide Traffic Source: where Show Mesh-Wide Traffic
//  reads other observers' packets from. See MeshWideFeedSettings.
//

import SwiftUI

struct MeshWideFeedSourceView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MeshWideFeedSettings.sourceKey) private var sourceRaw = MeshWideFeedSettings.Source.comchan.rawValue
    @AppStorage(MeshWideFeedSettings.regionsKey) private var regionsText = ""
    @AppStorage(MeshWideFeedSettings.customHostKey) private var customHost = ""
    @AppStorage(MeshWideFeedSettings.customPortKey) private var customPort = 8883
    @AppStorage(MeshWideFeedSettings.customTLSKey) private var customTLS = true
    @AppStorage(MeshWideFeedSettings.customUsernameKey) private var customUsername = ""
    @State private var customPassword = MeshWideFeedSettings.customPassword

    private var source: MeshWideFeedSettings.Source {
        MeshWideFeedSettings.Source(rawValue: sourceRaw) ?? .comchan
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Source", selection: $sourceRaw) {
                        ForEach(MeshWideFeedSettings.Source.allCases) { source in
                            Text(source.title).tag(source.rawValue)
                        }
                    }
                } footer: {
                    Text(sourceFooter)
                }

                if source == .custom {
                    Section("Broker") {
                        TextField("Host", text: $customHost, prompt: Text("mqtt.example.org"))
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            #endif
                        TextField("Port", value: $customPort, format: .number.grouping(.never))
                        Toggle("Use TLS", isOn: $customTLS)
                        TextField("Username", text: $customUsername)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                        // Saved as typed, like the other fields, so swiping
                        // the sheet away keeps it too.
                        SecureField("Password", text: $customPassword)
                            .onChange(of: customPassword) { _, value in MeshWideFeedSettings.customPassword = value }
                        if !customTLS {
                            Label("Without TLS, the username, password and packets cross the network unencrypted.", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if source != .meshCoreNetwork {
                    Section {
                        TextField("Regions", text: $regionsText, prompt: Text("All regions"))
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.characters)
                            #endif
                    } header: {
                        Text("Regions")
                    } footer: {
                        Text("Three-letter airport (IATA) codes the observers report under, separated by commas, e.g. BHM, JAN. Leave empty for every region the broker carries. Paths are only drawn for observers SwiftMesh can place on the map.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Mesh-Wide Traffic Source")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 440)
        #endif
    }

    private var sourceFooter: String {
        switch source {
        case .comchan:
            String(localized: "A free, public, read-only feed run by Comchan (comchan.net) for observers across Texas and the Gulf South, e.g. DFW, AUS, SAT, HOU, MSY, GPT, JAN, BHM. Its login is published for anyone to use.")
        case .custom:
            String(localized: "Any MQTT broker that carries MeshCore observer packets (meshcore/<region>/<observer>/packets) and gives you a login that can read them.")
        case .meshCoreNetwork:
            String(localized: "Signs in as your node to the broker in Settings › MeshCore MQTT Network and reads your region. LetsMesh and similar brokers currently refuse this; reading there needs an account from the operator.")
        }
    }
}
