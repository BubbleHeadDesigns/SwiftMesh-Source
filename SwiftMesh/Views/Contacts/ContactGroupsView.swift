//
//  ContactGroupsView.swift
//  SwiftMesh
//
//  Create, rename, fill and delete local contact groups (see ContactGroup).
//

import SwiftUI
import SwiftData

struct ContactGroupsView: View {
    let deviceProfileID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var groups: [ContactGroup]
    @State private var newGroupName = ""

    init(deviceProfileID: String) {
        self.deviceProfileID = deviceProfileID
        _groups = Query(filter: #Predicate<ContactGroup> { $0.deviceProfileID == deviceProfileID }, sort: \.name)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("New group name", text: $newGroupName)
                            .onSubmit(addGroup)
                        Button("Add", action: addGroup)
                            .disabled(trimmedName.isEmpty)
                    }
                } footer: {
                    // Platform-neutral: "long-press" was wrong on a Mac, and a
                    // macOS-only #if string never reaches the String Catalog
                    // (strings are extracted from the iOS build).
                    Text("Groups are kept on this device only. Use them to filter Contacts, or add a contact to one from its menu in the Contacts list.")
                }
                Section("Groups") {
                    if groups.isEmpty {
                        Text("No groups yet.").foregroundStyle(.secondary)
                    }
                    ForEach(groups) { group in
                        NavigationLink {
                            ContactGroupMembersView(group: group)
                        } label: {
                            LabeledContent(group.name, value: "\(group.memberKeys.count)")
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { modelContext.delete(groups[index]) }
                        try? modelContext.save()
                    }
                }
            }
            .navigationTitle("Contact Groups")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private var trimmedName: String {
        newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func addGroup() {
        guard !trimmedName.isEmpty else { return }
        modelContext.insert(ContactGroup(deviceProfileID: deviceProfileID, name: trimmedName))
        try? modelContext.save()
        newGroupName = ""
    }
}

private struct ContactGroupMembersView: View {
    @Bindable var group: ContactGroup
    @Environment(\.modelContext) private var modelContext
    @Query private var contacts: [PersistedContact]
    @State private var search = ""

    init(group: ContactGroup) {
        self.group = group
        let profileID = group.deviceProfileID
        _contacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID }, sort: \.advertisedName)
    }

    private var filtered: [PersistedContact] {
        search.isEmpty ? contacts : contacts.filter { $0.advertisedName.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            Section {
                TextField("Name", text: $group.name)
                    .onSubmit { try? modelContext.save() }
            }
            Section("Members") {
                ForEach(filtered) { contact in
                    Button {
                        group.setMember(contact, !group.contains(contact))
                        try? modelContext.save()
                    } label: {
                        HStack {
                            NodeAvatar(contact: contact, size: 28)
                            Text(contact.advertisedName)
                            Spacer()
                            if group.contains(contact) {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(group.contains(contact) ? .isSelected : [])
                }
            }
        }
        .searchable(text: $search, prompt: "Search contacts")
        .navigationTitle(group.name)
        .onDisappear { try? modelContext.save() }
    }
}
