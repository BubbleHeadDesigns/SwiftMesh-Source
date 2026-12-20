//
//  LinkSafetyView.swift
//  SwiftMesh
//
//  Settings › Link Safety: the blocked-domain list. See LinkSafety for the
//  checks that run on every link regardless of this list.
//

import SwiftUI

struct LinkSafetyView: View {
    @State private var domains: [String] = LinkSafety.blockedDomains()
    @State private var newDomain = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("example.com", text: $newDomain)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .onSubmit(add)
                    Button("Block", action: add)
                        .disabled(LinkSafety.normalizedDomain(newDomain) == nil)
                }
            } header: {
                Text("Block a Domain")
            } footer: {
                Text("Links to a blocked domain, or any of its subdomains, are marked Blocked and can't be opened from a chat.")
            }
            Section("Blocked Domains") {
                if domains.isEmpty {
                    Text("No blocked domains.").foregroundStyle(.secondary)
                }
                ForEach(domains, id: \.self) { Text($0) }
                    .onDelete { offsets in
                        domains.remove(atOffsets: offsets)
                        LinkSafety.setBlockedDomains(domains)
                    }
            }
            Section {
                Text("Every link is also checked on this device for common tricks: look-alike characters, bare IP addresses, a fake site name before an @, link shorteners, unencrypted http, unusual ports, and app or installer downloads. Those get a warning and ask before opening. Links aren't sent to any online service to check them, and suspicious ones are never fetched for a preview.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Link Safety")
    }

    private func add() {
        guard let domain = LinkSafety.normalizedDomain(newDomain) else { return }
        if !domains.contains(domain) {
            domains.append(domain)
            LinkSafety.setBlockedDomains(domains)
        }
        newDomain = ""
    }
}
