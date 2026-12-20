#!/bin/bash
# Recreate the speech-only subset from an unmodified Codec2 checkout.
set -eu
upstream=$(cd "$1" && pwd)
test "$(git -C "$upstream" rev-parse HEAD)" = 183c19cc8931f77cb0c3048746284a867100d0e7
cd "$(dirname "$0")"
mkdir -p Sources/CVoice/vendor/codec2
dest=$PWD/Sources/CVoice/vendor
cp "$upstream/COPYING" .
sed -i '' 's/[[:blank:]]*$//' COPYING
tool=$(mktemp -d)
trap 'rm -rf "$tool"' EXIT
cd "$upstream/src"
sed -e 's/@CODEC2_VERSION_MAJOR@/1/g;s/@CODEC2_VERSION_MINOR@/3/g;s/@CODEC2_VERSION@/1.3.0/g;s/^#cmakedefine.*/\/\* #undef CODEC2_VERSION_PATCH *\//' ../cmake/version.h.in >"$dest/codec2/version.h"
files=(lpc.c nlp.c postfilter.c sine.c codec2.c codec2_fft.c kiss_fft.c kiss_fftr.c interp.c lsp.c mbest.c newamp1.c phase.c quantise.c pack.c)
cp "${files[@]}" "$dest/"
clang -I"$dest" -MM "${files[@]}" | tr ' ' '\n' | grep '\.h$' | grep -v '^/' | sort -u | while read -r header; do cp "$header" "$dest/"; done
clang generate_codebook.c -o "$tool/generate"
"$tool/generate" lsp_cb codebook/lsp{1..10}.txt >"$dest/codebook.c"
"$tool/generate" lsp_cbd codebook/dlsp{1..10}.txt >"$dest/codebookd.c"
"$tool/generate" lsp_cbjmv codebook/lspjmv{1..3}.txt >"$dest/codebookjmv.c"
"$tool/generate" ge_cb codebook/gecb.txt >"$dest/codebookge.c"
"$tool/generate" newamp1vq_cb codebook/train_120_{1,2}.txt >"$dest/codebooknewamp1.c"
"$tool/generate" newamp1_energy_cb codebook/newamp1_energy_q.txt >"$dest/codebooknewamp1_energy.c"
sed -i '' 's/[[:blank:]]*$//' "$dest"/*.[ch]
# Make the encoder's bounded codebook index conversions explicit and keep
# the count returned by fread at its native width.
sed -i '' 's/indexes\[i\] = quantise(/indexes[i] = (int)quantise(/' "$dest/quantise.c"
sed -i '' 's/^      quantise(newamp1_energy_cb/      (int)quantise(newamp1_energy_cb/' "$dest/newamp1.c"
sed -i '' 's/^  int nread =/  size_t nread =/;s/assert(nread == newamp1vq_cb/assert(nread == (size_t)newamp1vq_cb/' "$dest/codec2.c"
# Batch 89. Silence has no finite logarithm. Saturate before conversion to int.
sed -i '' '/^int encode_energy(float e, int bits) {/a\
  if (!(e > 0.0f)) return 0;\
  if (!isfinite(e)) return (1 << bits) - 1;
' "$dest/quantise.c"

# SwiftMesh source preparation, 2026-12-20. Preserve LGPL change notices on reimport.
notice() {
    printf '/* SwiftMesh modified this file. Changes present by 2026-12-15.\n * %s\n * Notice added 2026-12-20. See MODIFICATIONS.md. */\n' "$2" > "$tool/marked"
    cat "$dest/$1" >> "$tool/marked"
    cp "$tool/marked" "$dest/$1"
}
notice codec2.c 'Use size_t for the read count and its comparison.'
notice newamp1.c 'Cast the energy quantizer index explicitly to int.'
notice quantise.c 'Cast two quantizer indices to int and guard nonpositive and nonfinite energy.'
notice interp.c 'Strip trailing whitespace only.'
