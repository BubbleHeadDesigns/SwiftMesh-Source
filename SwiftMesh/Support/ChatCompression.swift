import Foundation

/// Interoperable text wrapper for clients using the MeshCore Open SMAZ table.
/// Limit both work and output before rendering externally supplied packets.
enum ChatCompression {
    private static let limit = 1024
    private static let alphabet: [[UInt8]] = entries.map { Array($0.utf8) }
    private static let candidates = Dictionary(grouping: alphabet.indices, by: { alphabet[$0][0] })
        .mapValues { indices in indices.sorted { alphabet[$0].count > alphabet[$1].count } }

    static func smallerWireText(_ text: String) -> String? {
        guard !text.isEmpty, text.utf8.count <= limit, !text.hasPrefix("s:"),
              !text.localizedCaseInsensitiveContains("MECP/") else { return nil }
        let wire = "s:" + Data(compress(Array(text.utf8))).base64EncodedString()
        return wire.utf8.count < text.utf8.count ? wire : nil
    }

    private static func compress(_ input: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        var literal: [UInt8] = []
        func flush() {
            guard !literal.isEmpty else { return }
            if literal.count == 1 {
                result.append(254)
            } else {
                result.append(255)
                result.append(UInt8(literal.count - 1))
            }
            result += literal
            literal.removeAll(keepingCapacity: true)
        }
        var index = 0
        while index < input.count {
            let options = candidates[input[index]] ?? []
            if let code = options.first(where: { input[index...].starts(with: alphabet[$0]) }) {
                flush()
                result.append(UInt8(code))
                index += alphabet[code].count
            } else {
                literal.append(input[index])
                index += 1
                if literal.count == 256 { flush() }
            }
        }
        flush()
        return result
    }

    static func decode(_ wire: String) -> String? {
        guard wire.hasPrefix("s:"), wire.utf8.count <= MeshMessageLimits.maxTextBytes,
              let data = Data(base64Encoded: String(wire.dropFirst(2))) else { return nil }
        var output: [UInt8] = []
        var i = 0
        while i < data.count {
            let code = Int(data[i])
            i += 1
            if code < 254 {
                output += alphabet[code]
            } else {
                var count = 1
                if code == 255 {
                    guard i < data.count else { return nil }
                    count = Int(data[i]) + 1
                    i += 1
                }
                guard count <= data.count - i else { return nil }
                output += data[i..<(i + count)]
                i += count
            }
            guard output.count <= limit else { return nil }
        }
        guard let text = String(bytes: output, encoding: .utf8), smallerWireText(text) == wire else { return nil }
        return text
    }

    static func display(_ message: PersistedMessage) -> String? {
        guard message.kind != .room else { return nil }
        if message.kind == .channel && !message.isOutgoing {
            guard let split = ChannelTextPrefix.split(message.text), let body = decode(split.body) else { return nil }
            return split.sender + ": " + body
        }
        return decode(message.text)
    }

    // Dictionary order is part of the protocol. Source and notices below.
    // zjs81/meshcore-open @ 615b263b, lib/helpers/smaz.dart. Original dictionary by Salvatore Sanfilippo.
    private static let entries = [
        " ", "the", "e", "t", "a", "of", "o", "and", "i", "n",
        "s", "e ", "r", " th", " t", "in", "he", "th", "h", "he ",
        "to", "\r\n", "l", "s ", "d", " a", "an", "er", "c", " o",
        "d ", "on", " of", "re", "of ", "t ", ", ", "is", "u", "at",
        "   ", "n ", "or", "which", "f", "m", "as", "it", "that", "\n",
        "was", "en", "  ", " w", "es", " an", " i", "\r", "f ", "g",
        "p", "nd", " s", "nd ", "ed ", "w", "ed", "http://", "for", "te",
        "ing", "y ", "The", " c", "ti", "r ", "his", "st", " in", "ar",
        "nt", ",", " to", "y", "ng", " h", "with", "le", "al", "to ",
        "b", "ou", "be", "were", " b", "se", "o ", "ent", "ha", "ng ",
        "their", "\"", "hi", "from", " f", "in ", "de", "ion", "me", "v",
        ".", "ve", "all", "re ", "ri", "ro", "is ", "co", "f t", "are",
        "ea", ". ", "her", " m", "er ", " p", "es ", "by", "they", "di",
        "ra", "ic", "not", "s, ", "d t", "at ", "ce", "la", "h ", "ne",
        "as ", "tio", "on ", "n t", "io", "we", " a ", "om", ", a", "s o",
        "ur", "li", "ll", "ch", "had", "this", "e t", "g ", "e\r\n", " wh",
        "ere", " co", "e o", "a ", "us", " d", "ss", "\n\r\n", "\r\n\r", "=\"",
        " be", " e", "s a", "ma", "one", "t t", "or ", "but", "el", "so",
        "l ", "e s", "s,", "no", "ter", " wa", "iv", "ho", "e a", " r",
        "hat", "s t", "ns", "ch ", "wh", "tr", "ut", "/", "have", "ly ",
        "ta", " ha", " on", "tha", "-", " l", "ati", "en ", "pe", " re",
        "there", "ass", "si", " fo", "wa", "ec", "our", "who", "its", "z",
        "fo", "rs", ">", "ot", "un", "<", "im", "th ", "nc", "ate",
        "><", "ver", "ad", " we", "ly", "ee", " n", "id", " cl", "ac",
        "il", "</", "rt", " wi", "div", "e, ", " it", "whi", " ma", "ge",
        "x", "e c", "men", ".com",
    ]

    static let notices = """
MIT License

Copyright (c) 2025 zjs81

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

Copyright (c) 2006-2009, Salvatore Sanfilippo
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

    * Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
    * Neither the name of Smaz nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
"""
}
