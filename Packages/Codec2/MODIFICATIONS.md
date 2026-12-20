# Codec2 in SwiftMesh 1.0.2 (40)

SwiftMesh uses the speech codec subset of [Codec2 1.3.0](https://github.com/drowe67/codec2/tree/183c19cc8931f77cb0c3048746284a867100d0e7). Keep the [LGPL 2.1 text](COPYING), existing author notices and the [Kiss FFT BSD terms](../../SwiftMesh/Resources/Codec2Notices.txt) with the component.

## Changes to upstream files

The following changes were present in the 2026-12-15 build 40 source snapshot. This date establishes their presence, not the time of each original edit. The four files received dated SwiftMesh notices on 2026-12-20. Their implementations are unchanged from the snapshot.

| File under Sources/CVoice/vendor | Change |
| --- | --- |
| codec2.c | Preserve the size_t result of fread and compare it with the expected count using size_t. |
| newamp1.c | Make the conversion of the energy codebook index to int explicit. |
| quantise.c | Make two index conversions explicit. Map nonpositive energy and NaN to zero, and positive infinity to the maximum index before logarithmic conversion. |
| interp.c | Remove trailing whitespace on one line. |

The imported COPYING loses trailing whitespace on two lines. Its words and terms are unchanged. The import also selects headers and translation units, normalizes generated table whitespace, and expands the version template. The CVoice adapter and package definition are local. No upstream CLI, network programs or modems are needed for the vendored build.

## Reproduce the generated source

On 2026-12-20 the source distribution added the unmodified upstream generator, 27 table inputs and version template in GenerationInputs, outside the Swift package target. The generated C files identify the generator and inputs as LGPL material. Edit the inputs when changing tables. The generated outputs remain checked in for normal builds.

From the SwiftMesh source root on macOS with Bash and Clang, verify all six tables and the version header offline.

```sh
bash Packages/Codec2/regenerate.sh
```

To generate a separate copy for inspection, supply a new directory. The script refuses an existing destination. It only compiles and runs the bundled generator.

```sh
bash Packages/Codec2/regenerate.sh --output ./codec2-output
```

| Output | Inputs within GenerationInputs/src/codebook |
| --- | --- |
| codebook.c | lsp1 through lsp10 |
| codebookd.c | dlsp1 through dlsp10 |
| codebookjmv.c | lspjmv1 through lspjmv3 |
| codebookge.c | gecb |
| codebooknewamp1.c | train_120_1 and train_120_2 |
| codebooknewamp1_energy.c | newamp1_energy_q |

All table inputs use the .txt extension. GenerationInputs/cmake/version.h.in supplies codec2/version.h. The build uses major 1 and minor 3 with the patch macro undefined.

For a full vendor refresh, use a disposable source copy and a separate, clean upstream Git checkout at the exact revision above. The original [importer](import.sh) overwrites the vendored files and COPYING. The 2026-12-20 update also reapplies the four notices. Its revision check alone cannot detect local edits. Compare the resulting directory with the distributed tree before using it.
