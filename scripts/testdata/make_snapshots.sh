#!/bin/sh
# Records the output of every decoding stage. To run again after an intended change of the output.
set -e
cd "$(dirname "$0")/../.."
swift build -c release --product secam-pipeline
bin="$(swift build -c release --show-bin-path)/secam-pipeline"
rm -rf test_data/snapshots
mkdir -p test_data/snapshots
for video in test_data/chunks/*/video.yuv; do
    chunk="$(basename "$(dirname "$video")")"
    case "$chunk" in synthetic-*) frames=0:8 ;; *) frames=50:58 ;; esac
    "$bin" snapshot "$video" --out "test_data/snapshots/$chunk" --frames "$frames"
done
{
    git rev-parse HEAD
    if [ -n "$(git status --porcelain -- Sources Package.swift)" ]; then echo dirty; fi
} > test_data/snapshots/RECORDED_AT
