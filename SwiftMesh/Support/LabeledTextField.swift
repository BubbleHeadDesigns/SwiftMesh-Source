//
//  LabeledTextField.swift
//  SwiftMesh
//
//  A form row with its name on the left and the editable value on the
//  right. On iPhone a bare TextField's title is only a placeholder, so once
//  a value was filled in, rows like the radio settings showed bare numbers
//  ("915.0", "250.0", "10") with nothing saying which was which.
//

import SwiftUI

struct LabeledTextField: View {
    let title: LocalizedStringKey
    @Binding var text: String

    init(_ title: LocalizedStringKey, text: Binding<String>) {
        self.title = title
        self._text = text
    }

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $text)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
        }
    }
}
