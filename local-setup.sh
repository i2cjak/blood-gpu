#!/usr/bin/env bash
# Run from the repository root. No global package or driver changes.
set -euo pipefail
mkdir -p build ref .local/tmp
source env.sh
snapshot() {
    if [[ ! -d "ref/$1/.git" ]]; then
        git init -q "ref/$1"
        git -C "ref/$1" fetch --depth 1 "https://github.com/$2/$1" "$3"
        git -C "ref/$1" checkout -q --detach FETCH_HEAD
    fi
    if [[ $(git -C "ref/$1" rev-parse HEAD) != "$3" ]]; then
        echo "Unexpected revision in ref/$1, leaving it untouched" >&2
        exit 1
    fi
}
snapshot blood anomalyco 1147dfd94b430f32570260d816b2a4e47ca49df1
snapshot gpucc kklemon 15c7fcf6ddff818b627531815f4acb3fce88c94c
if [[ ! -x .local/sdk/nvidia/cu13/bin/nvcc ]]; then
    uv pip install --no-cache --target .local/sdk nvidia-cuda-nvcc==13.2.86 \
        nvidia-cuda-runtime==13.2.86 nvidia-cuda-cccl==13.2.86 \
        nvidia-cuda-crt==13.2.86 nvidia-nvvm==13.2.86
fi
archive=blood-0.0.26-linux-x86_64.tar.gz
if [[ ! -f ".local/$archive" ]]; then
    curl -fsSL "https://github.com/anomalyco/blood/releases/download/v0.0.26/$archive" -o ".local/$archive"
fi
echo "48d8559540831112ae35d5699db990eec5176566eee8e3ac29505fd34e62c1e6  .local/$archive" | sha256sum -c -
if [[ ! -x .local/blood ]]; then
    tar -C .local -xf ".local/$archive"
fi
.local/blood --version
nvcc --version
