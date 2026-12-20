//
//  IncidentView.swift
//  SwiftMesh
//
//  The Incident tab: a common operating picture for tracked MECP reports
//  (see MECPIncident/MECPReport) — severity, sender, codes, free text, and
//  Acknowledge/Resolve actions. Always visible regardless of the "Show
//  MECP Button in Chat" compose setting, since receiving and tracking a
//  report shouldn't depend on whether this device ever sends one.
//

import SwiftUI
import SwiftData

struct IncidentView: View {
    let connection: DeviceConnection
    let services: DeviceServices

    @Query private var openIncidents: [MECPIncident]
    @Query private var resolvedIncidents: [MECPIncident]
    @Environment(\.modelContext) private var modelContext

    init(connection: DeviceConnection, services: DeviceServices) {
        self.connection = connection
        self.services = services
        let profileID = connection.profileID
        _openIncidents = Query(
            filter: #Predicate<MECPIncident> { $0.deviceProfileID == profileID && $0.isResolved == false },
            sort: \MECPIncident.lastHeardAt, order: .reverse
        )
        _resolvedIncidents = Query(
            filter: #Predicate<MECPIncident> { $0.deviceProfileID == profileID && $0.isResolved == true },
            sort: \MECPIncident.lastHeardAt, order: .reverse
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if openIncidents.isEmpty && resolvedIncidents.isEmpty {
                    ContentUnavailableView(
                        "No Incidents",
                        systemImage: "light.beacon.max",
                        description: Text("MECP emergency reports heard on this mesh appear here.")
                    )
                } else {
                    if !openIncidents.isEmpty {
                        Section("Open") {
                            ForEach(openIncidents) { incident in
                                IncidentRow(incident: incident, onAcknowledge: acknowledge, onResolve: resolve)
                            }
                        }
                    }
                    if !resolvedIncidents.isEmpty {
                        Section("Resolved") {
                            ForEach(resolvedIncidents) { incident in
                                IncidentRow(incident: incident, onAcknowledge: acknowledge, onResolve: resolve)
                            }
                        }
                    }
                }
            }
            .meshScreenBackground()
            .readableContentWidth()
            .scrollsToTopOnTabSelection()
            .keepsNavigationBarVisible()
            .formStyle(.grouped)
            .navigationTitle("Incident")
            .connectionMenuToolbar()
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }

    private func acknowledge(_ incident: MECPIncident) {
        if !services.messaging.acknowledgeMECPIncident(incident) {
            ActionToastCenter.shared.show("Couldn't send the acknowledgement: not connected, or the conversation is no longer available.")
        }
    }

    private func resolve(_ incident: MECPIncident) {
        incident.isResolved = true
        try? modelContext.save()
        TAKGatewayService.shared?.relayMECPResolved(incident)
    }
}

private struct IncidentRow: View {
    let incident: MECPIncident
    let onAcknowledge: (MECPIncident) -> Void
    let onResolve: (MECPIncident) -> Void

    private var color: Color {
        switch incident.severity {
        case .mayday: .red
        case .urgent: .orange
        case .safety: .yellow
        case .routine: .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(incident.isDrill ? "DRILL: \(incident.severity.label)" : incident.severity.label, systemImage: "light.beacon.max.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(color)
                Spacer()
                Text(incident.lastHeardAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(incident.senderDisplayName).font(.subheadline)
            Text(incident.codes.map { "\($0) (\(MECPCode.label(for: $0) ?? "unknown"))" }.joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(.secondary)
            if !incident.freetext.isEmpty {
                Text(incident.freetext).font(.body)
            }
            if let ackSentAt = incident.ackSentAt {
                Text("You acknowledged at \(ackSentAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
            if incident.ackCount > 0 {
                // Heard-by-network, not a read receipt (see MECPIncident.ackCount).
                Text(incident.ackCount == 1 ? "1 acknowledgement heard on the mesh" : "\(incident.ackCount) acknowledgements heard on the mesh")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !incident.isResolved {
                HStack {
                    Button(incident.ackSentAt == nil ? "Acknowledge" : "Acknowledged") { onAcknowledge(incident) }
                        .buttonStyle(.bordered)
                        .disabled(incident.ackSentAt != nil)
                    Button("Resolve", role: .destructive) { onResolve(incident) }
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
