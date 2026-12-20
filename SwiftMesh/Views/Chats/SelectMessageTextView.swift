//
//  SelectMessageTextView.swift
//  SwiftMesh
//
//  "Select Text" from a message's long-press menu. A bubble's long press is
//  already its context menu, and on iOS `.textSelection(.enabled)` on a
//  `Text` only offers whole-string copy anyway, so partial selection lives
//  in this sheet: a read-only UITextView on iOS (real range selection),
//  a selectable Text on macOS (where that already allows ranges).
//

import SwiftUI

struct SelectMessageTextView: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .padding()
                .navigationTitle("Select Text")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 240)
        #endif
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var content: some View {
        #if os(iOS)
        SelectableTextRepresentable(text: text)
        #else
        ScrollView {
            Text(text)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        #endif
    }
}

#if os(iOS)
/// Read-only, selectable, Dynamic Type-aware text.
private struct SelectableTextRepresentable: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.dataDetectorTypes = [.link]
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }
}
#endif
