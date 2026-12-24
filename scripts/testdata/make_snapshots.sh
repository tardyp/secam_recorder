#!/bin/sh
# Records the output of every decoding stage. To run again after an intended change of the output.
set -e
cd "$(dirname "$0")/../.."
swift build -c release --product secam-pipeline
bin="$(swift build -c release --show-bin-path)/secam-pipeline"
new=test_data/snapshots.new          # the old ones stay until the new ones are complete
rm -rf "$new"
mkdir -p "$new"
for video in test_data/chunks/*/video.yuv; do
    chunk="$(basename "$(dirname "$video")")"
    [ -e "test_data/chunks/$chunk/index.csv" ] || { echo "$chunk is incomplete, skipped" >&2; continue; }
    case "$chunk" in synthetic-*) frames=0:8 ;; *) frames=50:58 ;; esac
    "$bin" snapshot "$video" --out "$new/$chunk" --frames "$frames"
done
{
    git rev-parse HEAD
    if [ -n "$(git status --porcelain -- Sources Package.swift)" ]; then echo dirty; fi
} > "$new/RECORDED_AT"
rm -rf test_data/snapshots
mv "$new" test_data/snapshots
