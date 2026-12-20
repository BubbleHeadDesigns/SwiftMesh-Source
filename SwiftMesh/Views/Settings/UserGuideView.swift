//
//  UserGuideView.swift
//  SwiftMesh
//
//  The in-app manual — a list of topics (UserGuideContent.sections) with
//  Markdown-rendered detail pages. Reachable from Settings > About >
//  User Guide.
//

import SwiftUI

struct UserGuideView: View {
    @State private var searchText = ""
    /// The whole guide as a PDF (UserGuidePDF), made when the guide opens so
    /// Share as PDF has a file ready.
    @State private var pdfURL: URL?

    private var filteredSections: [UserGuideSection] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return UserGuideContent.sections }
        return UserGuideContent.sections.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed) || $0.body.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // A plain field, not .searchable(_:) — that modifier hooks into
            // the enclosing NavigationStack's own toolbar/preference
            // machinery, and this view is already nested three deep
            // (sheet > NavigationStack > NavigationLink push) inside
            // Settings. Confirmed live: .searchable(_:) here froze the app
            // solid on presentation (sampled main-thread stack showed
            // AttributeGraph stuck recombining NavigationKey preference
            // values, not user code) — a plain TextField sidesteps that
            // system entirely for a list of only nine items, where a real
            // search affordance buys nothing a manual filter doesn't.
            // Pinned above the List (not inside it) so it stays visible
            // while scrolling, same reasoning as ChatsListView/
            // ContactsListView's own search fields.
            TextField("Search the guide", text: $searchText)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            List {
                if filteredSections.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    ForEach(filteredSections) { section in
                        NavigationLink {
                            UserGuideSectionView(section: section)
                        } label: {
                            Label(section.title, systemImage: section.systemImage)
                        }
                    }
                }
            }
        }
        .navigationTitle("User Guide")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let pdfURL {
                    ShareLink(item: pdfURL, preview: SharePreview("SwiftMesh User Guide")) {
                        Label("Share as PDF", systemImage: "square.and.arrow.up")
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .task {
            guard pdfURL == nil else { return }
            let sections = UserGuideContent.sections
            pdfURL = await Task.detached(priority: .utility) {
                UserGuidePDF.writeFile(sections: sections)
            }.value
        }
    }
}

private struct UserGuideSectionView: View {
    let section: UserGuideSection

    var body: some View {
        ScrollView {
            // Markdown-rendered, not plain text — the content uses **bold**
            // and bullet lists throughout, which SwiftUI's native
            // Text(markdown:) support renders without a custom parser.
            Text(LocalizedStringKey(section.body))
                .textSelection(.enabled)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(section.title)
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }
}
