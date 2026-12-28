#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Fetch three models and the library, excluding the other language packs.
commit=39021c5372df3d311c9968583c60331e03ab097b
source_dir=.deps/tinyasr
assets=.deps/models
mkdir -p "$assets"
if [[ ! -d "$source_dir/.git" ]]; then
    git init -q "$source_dir"
    git -C "$source_dir" remote add origin https://github.com/dkaraush/tinyasr.git
fi
if ! git -C "$source_dir" rev-parse --verify --quiet HEAD >/dev/null; then
    git -C "$source_dir" config remote.origin.promisor true
    git -C "$source_dir" config remote.origin.partialclonefilter blob:none
    git -C "$source_dir" fetch --no-tags --depth=1 --filter=blob:none origin "$commit"
    git -C "$source_dir" sparse-checkout set --no-cone '/src/' '/include/' '/Cargo.toml' '/LICENSE' \
        '/README.md' '/models/en-ru-uk.tzf.gz' '/models/silero_vad.onnx.gz' '/models/tinylid.bin.gz'
    git -C "$source_dir" checkout -q --detach "$commit"
fi
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$commit" ]]; then
    echo "Expected TinyASR $commit. Move $source_dir aside and retry." >&2
    exit 1
fi

export MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --manifest-path "$source_dir/Cargo.toml" --target-dir "$source_dir/target" \
    --lib --release --features c-api --offline

for model in en-ru-uk.tzf tinylid.bin silero_vad.onnx; do
    if [[ "$model" == en-ru-uk.tzf && -n "${KEYMIC_MODEL:-}" ]]; then
        cp -f "$KEYMIC_MODEL" "$assets/$model.tmp"
    elif [[ ! -e "$assets/$model" || "$source_dir/models/$model.gz" -nt "$assets/$model" ]]; then
        gzip -dc "$source_dir/models/$model.gz" > "$assets/$model.tmp"
    else
        continue
    fi
    mv -f "$assets/$model.tmp" "$assets/$model"
done
(cd "$assets" && shasum -c -a 256 ../../Resources/Models.sha256)
