# SwiftMesh 1.0.2 (40) third-party notices

Made by BubbleHead Designs

The original SwiftMesh code is distributed under [GNU GPL version 3 only](LICENSE) (`GPL-3.0-only`). Each third-party component retains its own terms. Preserve the following component notices, attribution and license texts when redistributing the source. This index supplements the licenses included with the components.

## MeshCore Swift package

[MeshCore from MeshCoreOne](https://github.com/Avi0n/MeshCoreOne/tree/e94c498d256f60531a4181472cc97b560f5221e0/MeshCore) provides the companion protocol implementation. The specific package carries its own [MIT license](Packages/MeshCore/LICENSE). Its copyright line includes the year 2025 without a named holder. The upstream text is reproduced as supplied. See the [release comparison](Packages/MeshCore/RELEASE_CHANGES.md) and [selected patch notes](Packages/MeshCore/VENDORED.md).

The upstream README credits [meshcore_py](https://github.com/meshcore-dev/meshcore_py) as the source of the Swift port. We include its [MIT notice](Packages/MeshCore/meshcore_py-LICENSE.txt), copyright 2025 Florent de Lamotte, as additional attribution. The exact Python revision used for that port is unspecified.

## Codec2 and Kiss FFT

Source revision 3 supplements the bundled notice with file-level credits for David Rowe, Perens LLC and Tomas Härdin. The earlier license text and Kiss FFT notices follow the added credits in full.

[Codec2](https://github.com/drowe67/codec2/tree/183c19cc8931f77cb0c3048746284a867100d0e7) includes work by David Rowe, Perens LLC, Bruce Perens, Tomas Härdin and other contributors. See [LGPL 2.1](Packages/Codec2/COPYING), the file-level credits and the [modifications and generation guide](Packages/Codec2/MODIFICATIONS.md).

Kiss FFT includes Mark Borgerding's 2003–2010 and 2003–2004 copyright notices. The [bundled license text](SwiftMesh/Resources/Codec2Notices.txt) includes both BSD notices and disclaimers following the LGPL text. Retain both.

## MeshCore Open and SMAZ

The compression dictionary and ordered reaction table follow [MeshCore Open](https://github.com/zjs81/meshcore-open/tree/615b263b646ab9e737f61fdc3a8744ef21f5cb8a), specifically lib/helpers/smaz.dart and lib/widgets/emoji_picker.dart. The original [SMAZ](https://github.com/antirez/smaz) dictionary is credited to Salvatore Sanfilippo. SwiftMesh includes these notices in [ChatCompression.swift](SwiftMesh/Support/ChatCompression.swift). Both are reproduced below.

```text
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
```

## Development tools

The MeshCore package manifest declares Apple's Swift DocC plugin. The Xcode toolchain, Apple SDKs, DocC plugin and XcodeGen are external tools. Their distributions are outside this source snapshot.
