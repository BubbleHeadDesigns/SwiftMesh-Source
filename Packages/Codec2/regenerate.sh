#!/bin/bash
# Offline Codec2 regeneration for SwiftMesh 1.0.2 (40).
# Verify by default. --output requires a new directory and never replaces the vendor tree.
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")" && pwd)
if [[ $# == 0 ]]; then
    out=$(mktemp -d "${TMPDIR:-/tmp}/swiftmesh-codec2.XXXXXXXX")
    trap 'rm -rf "$out"' EXIT
elif [[ $# == 2 && $1 == --output ]]; then
    mkdir -- "$2"
    out=$(cd -- "$2" && pwd)
else
    echo "Usage: bash regenerate.sh [--output NEW_DIRECTORY]" >&2
    exit 2
fi
out=$(cd "$out" && pwd)
mkdir "$out/codec2"
cd "$root/GenerationInputs/src"
clang generate_codebook.c -lm -o "$out/generate"
generate() {
    local file=$1
    shift
    "$out/generate" "$@" | sed 's/[[:blank:]]*$//' > "$out/$file"
}
generate codebook.c lsp_cb codebook/lsp{1..10}.txt
generate codebookd.c lsp_cbd codebook/dlsp{1..10}.txt
generate codebookjmv.c lsp_cbjmv codebook/lspjmv{1..3}.txt
generate codebookge.c ge_cb codebook/gecb.txt
generate codebooknewamp1.c newamp1vq_cb codebook/train_120_{1,2}.txt
generate codebooknewamp1_energy.c newamp1_energy_cb codebook/newamp1_energy_q.txt
rm "$out/generate"
sed -e 's/@CODEC2_VERSION_MAJOR@/1/g;s/@CODEC2_VERSION_MINOR@/3/g;s/@CODEC2_VERSION@/1.3.0/g;s/^#cmakedefine.*/\/\* #undef CODEC2_VERSION_PATCH *\//' ../cmake/version.h.in > "$out/codec2/version.h"
if [[ $# == 0 ]]; then
    for name in codebook.c codebookd.c codebookjmv.c codebookge.c codebooknewamp1.c codebooknewamp1_energy.c codec2/version.h; do
        cmp "$out/$name" "$root/Sources/CVoice/vendor/$name"
        echo "Matched $name"
    done
fi
