#!/bin/sh
# Output of the decoder as it was before being split into stages, for the first 60 frames of each chunk.
set -e
cd "$(dirname "$0")/../../test_data"
mkdir -p golden
for video in chunks/*/video.yuv; do
    chunk="$(basename "$(dirname "$video")")"
    [ -e "chunks/$chunk/index.csv" ] || continue       # incomplete
    [ -e "golden/$chunk.yuv" ] && continue
    end=$(($(stat -f %z "$video") / 829440))
    [ "$end" -gt 60 ] && end=60
    tools/secam-pipeline-baseline decode "$video" "golden/$chunk.tmp" --frames "0:$end"
    mv "golden/$chunk.tmp" "golden/$chunk.yuv"
done
