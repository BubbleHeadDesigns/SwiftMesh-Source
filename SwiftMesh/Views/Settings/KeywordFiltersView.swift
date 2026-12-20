//
//  KeywordFiltersView.swift
//  SwiftMesh
//
//  Settings › Keyword Filters. See KeywordFilter for how matching works.
//

import SwiftUI

struct KeywordFiltersView: View {
    @State private var keywords: [String] = KeywordFilter.keywords()
    @State private var newKeyword = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Word or phrase", text: $newKeyword)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(trimmedNewKeyword.isEmpty)
                }
            } footer: {
                Text("Incoming messages containing any of these are kept but hidden: they arrive already read, don't notify, and stay out of chats unless you choose Show Filtered Messages in that chat. Whole words only, ignoring case. Emergency (MECP) reports are never filtered.")
            }
            Section("Filtered Words") {
                if keywords.isEmpty {
                    Text("No keyword filters.").foregroundStyle(.secondary)
                }
                ForEach(keywords, id: \.self) { Text($0) }
                    .onDelete { offsets in
                        keywords.remove(atOffsets: offsets)
                        KeywordFilter.setKeywords(keywords)
                    }
            }
        }
        .navigationTitle("Keyword Filters")
    }

    private var trimmedNewKeyword: String {
        newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func add() {
        let keyword = trimmedNewKeyword
        guard !keyword.isEmpty,
              !keywords.contains(where: { $0.compare(keyword, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame })
        else { newKeyword = ""; return }
        keywords.append(keyword)
        KeywordFilter.setKeywords(keywords)
        newKeyword = ""
    }
}
