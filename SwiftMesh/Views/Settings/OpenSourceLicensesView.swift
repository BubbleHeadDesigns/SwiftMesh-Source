//
//  OpenSourceLicensesView.swift
//  SwiftMesh
//
//  Settings > About > Open Source Licenses. The MIT license requires its
//  copyright and permission notice to be included with every copy of the
//  software, and SwiftMesh ships MeshCore One's protocol library (MIT,
//  Packages/MeshCore/LICENSE, copied here verbatim). The SMAZ dictionary
//  and MeshCore Open reaction table notices are included below. The build-time documentation plugins
//  don't ship.
//

import SwiftUI

struct OpenSourceLicensesView: View {
    var body: some View {
        Form {
            Section {
                Text("SwiftMesh is free software, licensed under the GNU General Public License, version 3.")
            } header: {
                Text("SwiftMesh")
            }
            Section {
                Link("MeshCore One on GitHub", destination: URL(string: "https://github.com/Avi0n/MeshCoreOne")!)
                Text(verbatim: Self.meshCoreLicense)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            } header: {
                Text(verbatim: "MeshCore (from MeshCore One)")
            }
            Section {
                Link("Codec2 source", destination: URL(string: "https://github.com/drowe67/codec2/tree/183c19cc8931f77cb0c3048746284a867100d0e7")!)
                if let url = Bundle.main.url(forResource: "Codec2Notices", withExtension: "txt"),
                   let notice = try? String(contentsOf: url, encoding: .utf8) {
                    DisclosureGroup("License text") {
                        Text(verbatim: notice)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text(verbatim: "Codec2 · LGPL 2.1 and Kiss FFT · BSD")
            }
            Section {
                Text(verbatim: ChatCompression.notices)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            } header: {
                Text(verbatim: "SMAZ and reaction emoji table · MeshCore Open")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Open Source Licenses")
    }

    /// Packages/MeshCore/LICENSE, verbatim. Legal text stays in English.
    static let meshCoreLicense = """
The MIT License (MIT)

Copyright © 2025 


Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the “Software”), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
"""
}
