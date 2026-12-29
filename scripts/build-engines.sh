#!/bin/bash
# Build only inference programs. Model weights are never part of the app.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/engines/bin
cd .build/engines
if ! command -v cmake >/dev/null && command -v uvx >/dev/null; then
    export PATH="$(dirname "$(uvx --from cmake==4.5.1 which cmake)"):$PATH"
fi
fetch() {
    if ! echo "$2  $1" | shasum -a 256 --check --status 2>/dev/null; then
        curl -fLsS --retry 3 "$3" -o "$1.part"
        echo "$2  $1.part" | shasum -a 256 --check
        mv "$1.part" "$1"
    fi
}
compile() {
    local repo=$1 tag=$2 target=$3 sha=$4
    fetch "$repo.tgz" "$sha" "https://codeload.github.com/ggml-org/$repo/tar.gz/refs/tags/$tag"
    local src="$repo-$tag"
    if [[ ! -d "$src" ]]; then
        mkdir -p "$src.tmp"
        tar xzf "$repo.tgz" -C "$src.tmp" --strip-components=1
        mv "$src.tmp" "$src"
    fi
    local inputs=()
    for arch in $ARCHS; do
        local build="$src-$arch"
        cmake -S "$src" -B "$build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$arch" \
          -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF \
          -DGGML_METAL_EMBED_LIBRARY=ON -DLLAMA_BUILD_SERVER=ON -DLLAMA_OPENSSL=OFF \
          -DWHISPER_BUILD_TESTS=OFF -DLLAMA_BUILD_TESTS=OFF
        cmake --build "$build" --target "$target" -j 6
        inputs+=("$build/bin/$target")
    done
    lipo -create "${inputs[@]}" -output "bin/$target"
    cp "$src/LICENSE" "bin/$repo-LICENSE"
}
ARCHS="${ARCHS:-$(uname -m)}"
compile llama.cpp b9000 llama-completion 98bac6351ee3a1c6490e6c84940fdf213a39cf5f8f2100a680e646fa57a43608
compile llama.cpp b9000 llama-server 98bac6351ee3a1c6490e6c84940fdf213a39cf5f8f2100a680e646fa57a43608
compile whisper.cpp v1.8.3 whisper-cli 870ba21409cdf66697dc4db15ebdb13bc67037d76c7cc63756c81471d8f1731a

sherpa=sherpa-onnx-v2.0.4-osx-universal2-static-no-tts
fetch sherpa.tar.bz2 43d0a19950cd238fbc99418cd47ee3ea3470887f9cb33ca3b9c991812ba514fa \
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/$sherpa.tar.bz2"
if [[ ! -x "$sherpa/bin/sherpa-onnx-offline" ]]; then
    tar xjf sherpa.tar.bz2 "$sherpa/bin/sherpa-onnx-offline"
fi
cp "$sherpa/bin/sherpa-onnx-offline" bin/
fetch bin/sherpa-onnx-LICENSE cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30 \
    https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.4/LICENSE
fetch bin/onnxruntime-LICENSE 2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c \
    https://raw.githubusercontent.com/microsoft/onnxruntime/v1.24.4/LICENSE

# Build standalone tinyasr-cli (GPL-3.0-or-later) from pinned commit, sparse checkout without model weights.
tinyasr_commit=8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0
if [[ ! -f tinyasr-src/Cargo.toml ]] || [[ "$(git -C tinyasr-src rev-parse HEAD 2>/dev/null)" != "$tinyasr_commit" ]]; then
    rm -rf tinyasr-src.tmp tinyasr-src
    git clone --depth 1 --filter=blob:none --no-checkout https://github.com/dkaraush/tinyasr.git tinyasr-src.tmp
    git -C tinyasr-src.tmp fetch --depth 1 --filter=blob:none origin "$tinyasr_commit"
    git -C tinyasr-src.tmp sparse-checkout set --no-cone Cargo.toml LICENSE LICENSE-EXCEPTION.md README.md src/ include/
    git -C tinyasr-src.tmp checkout --detach "$tinyasr_commit"
    [[ "$(git -C tinyasr-src.tmp rev-parse HEAD)" == "$tinyasr_commit" ]]
    mv tinyasr-src.tmp tinyasr-src
fi
tinyasr_inputs=()
for arch in $ARCHS; do
    case "$arch" in
        arm64) rust_target=aarch64-apple-darwin ;;
        x86_64) rust_target=x86_64-apple-darwin ;;
        *) echo "Unsupported arch: $arch" >&2; exit 1 ;;
    esac
    MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --release \
        --manifest-path ../../scripts/tinyasr-cli/Cargo.toml \
        --target-dir tinyasr-target \
        --target "$rust_target"
    tinyasr_inputs+=("tinyasr-target/$rust_target/release/tinyasr-cli")
done
lipo -create "${tinyasr_inputs[@]}" -output bin/tinyasr-cli
cp tinyasr-src/LICENSE bin/tinyasr-LICENSE
cp tinyasr-src/LICENSE-EXCEPTION.md bin/tinyasr-LICENSE-EXCEPTION
