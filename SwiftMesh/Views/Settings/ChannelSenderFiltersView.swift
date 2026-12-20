//
//  ChannelSenderFiltersView.swift
//  SwiftMesh
//

import SwiftData
import SwiftUI

struct ChannelSenderFiltersView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ChannelSenderFilter.createdAt) private var filters: [ChannelSenderFilter]
    @Query(sort: \ChannelSenderWatch.createdAt) private var watches: [ChannelSenderWatch]
    @Query(sort: \PersistedChannel.name) private var channels: [PersistedChannel]
    @Query(sort: \DeviceProfile.displayName) private var profiles: [DeviceProfile]

    @State private var selectedChannelID = ""
    @State private var claimedName = ""
    @State private var selectedWatchProfileID = ""
    @State private var watchedName = ""

    var body: some View {
        List {
            Section("Hide Claimed Sender Label") {
                Picker("Channel", selection: $selectedChannelID) {
                    Text("Choose a channel").tag("")
                    ForEach(channels) { channel in
                        Text("#\(channel.name)").tag(channel.id)
                    }
                }
                claimedNameField
                Button("Hide Future Messages") { addFilter() }
                    .disabled(selectedChannelID.isEmpty || ClaimedChannelSender.parse(from: "\(claimedName): message") == nil)
                Text("This hides future messages matching a self-declared `Name: message` label. It is not identity blocking: anyone on the channel can claim the same label.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Active Label Filters") {
                if filters.isEmpty {
                    Text("No claimed sender labels are hidden.")
                        .foregroundStyle(.secondary)
                }
                ForEach(filters) { filter in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(filter.displayName)
                        Text(channelTitle(for: filter.deviceProfileID, filter.channelIndex))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete(perform: deleteFilters)
            }

            Section("Alert on Claimed Sender Post") {
                if profiles.count > 1 {
                    Picker("Device", selection: $selectedWatchProfileID) {
                        Text("Choose a device").tag("")
                        ForEach(profiles) { profile in
                            Text(profile.displayName).tag(profile.id)
                        }
                    }
                }
                watchedNameField
                Button("Alert on Future Messages") { addWatch() }
                    .disabled(selectedWatchProfileID.isEmpty || ClaimedChannelSender.parse(from: "\(watchedName): message") == nil)
                Text("Forces a notification whenever a message claims this `Name: message` label, on ANY channel for this device — even one that's muted or set to Mentions Only. Same caveat as above: this is a claimed label, not a verified identity.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Active Alerts") {
                if watches.isEmpty {
                    Text("No claimed sender labels trigger an alert.")
                        .foregroundStyle(.secondary)
                }
                ForEach(watches) { watch in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(watch.displayName)
                        if profiles.count > 1 {
                            Text(profileTitle(for: watch.deviceProfileID))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete(perform: deleteWatches)
            }
        }
        .navigationTitle("Channel Sender Rules")
        .onAppear {
            if selectedChannelID.isEmpty { selectedChannelID = channels.first?.id ?? "" }
            if selectedWatchProfileID.isEmpty { selectedWatchProfileID = profiles.first?.id ?? "" }
        }
    }

    private func profileTitle(for deviceProfileID: String) -> String {
        profiles.first { $0.id == deviceProfileID }?.displayName ?? "Unknown device"
    }

    private func channelTitle(for deviceProfileID: String, _ channelIndex: UInt8) -> String {
        let channel = channels.first { $0.deviceProfileID == deviceProfileID && $0.index == channelIndex }
        return channel.map { "#\($0.name)" } ?? "Channel \(channelIndex)"
    }

    private var claimedNameField: some View {
        #if os(iOS)
        TextField("Name shown before :", text: $claimedName)
            .textInputAutocapitalization(.words)
        #else
        TextField("Name shown before :", text: $claimedName)
        #endif
    }

    private var watchedNameField: some View {
        #if os(iOS)
        TextField("Name shown before :", text: $watchedName)
            .textInputAutocapitalization(.words)
        #else
        TextField("Name shown before :", text: $watchedName)
        #endif
    }

    private func addFilter() {
        guard let channel = channels.first(where: { $0.id == selectedChannelID }),
              let sender = ClaimedChannelSender.parse(from: "\(claimedName): message") else { return }
        let id = "\(channel.deviceProfileID):\(channel.index):\(sender.normalizedName)"
        let descriptor = FetchDescriptor<ChannelSenderFilter>(predicate: #Predicate { $0.id == id })
        if (try? modelContext.fetch(descriptor).first) == nil {
            modelContext.insert(ChannelSenderFilter(
                deviceProfileID: channel.deviceProfileID,
                channelIndex: channel.index,
                displayName: sender.displayName,
                normalizedName: sender.normalizedName
            ))
            try? modelContext.save()
        }
        claimedName = ""
    }

    private func deleteFilters(at offsets: IndexSet) {
        for index in offsets { modelContext.delete(filters[index]) }
        try? modelContext.save()
    }

    private func addWatch() {
        guard !selectedWatchProfileID.isEmpty,
              let sender = ClaimedChannelSender.parse(from: "\(watchedName): message") else { return }
        let profileID = selectedWatchProfileID
        let id = "\(profileID):\(sender.normalizedName)"
        let descriptor = FetchDescriptor<ChannelSenderWatch>(predicate: #Predicate { $0.id == id })
        if (try? modelContext.fetch(descriptor).first) == nil {
            modelContext.insert(ChannelSenderWatch(
                deviceProfileID: profileID,
                displayName: sender.displayName,
                normalizedName: sender.normalizedName
            ))
            try? modelContext.save()
        }
        watchedName = ""
    }

    private func deleteWatches(at offsets: IndexSet) {
        for index in offsets { modelContext.delete(watches[index]) }
        try? modelContext.save()
    }
}
