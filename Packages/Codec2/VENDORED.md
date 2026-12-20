# Codec2 for nearby voice previews

Imported from [drowe67/codec2](https://github.com/drowe67/codec2/tree/183c19cc8931f77cb0c3048746284a867100d0e7)
at 183c19cc8931f77cb0c3048746284a867100d0e7, version 1.3.0.
See COPYING for LGPL 2.1 and the Kiss FFT files for BSD terms.
SwiftMesh includes both notices under Settings → Open Source Licenses.

Run `bash Packages/Codec2/import.sh /path/to/clean/codec2` on macOS
to regenerate the vendor directory. The script selects the speech
translation units and their headers, generates six codebooks with the
upstream tool and the version header from its template, strips trailing
whitespace, and applies three explicit codebook index casts and a size_t
file read count. Batch 89 adds a finite energy check before the log and
integer conversion in encode_energy to handle silent input. It does not build the CLI tools, modems or network code.
The existing source includes encoding routines. CVoice exposes bounded packet encoding and decoding. No remote dependency is resolved at runtime.

SwiftMesh's adapter serializes the shared synthesis random state,
checks byte and sample counts, and creates a fresh codec instance per packet.
SAR's wire mode numbers differ from the Codec2 API constants.
