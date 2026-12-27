#!/bin/sh
# Writes test_data/vectors, short clips with their decoded pictures, and packs it as dist/test-vectors.tar.xz.
# To run again after an intended change of the output; then publish the archive under a new name and update fetch_vectors.sh.
# Needs test_data/chunks.
set -e
cd "$(dirname "$0")/../.."
swift build -c release --product secam-pipeline
bin="$(swift build -c release --show-bin-path)/secam-pipeline"
size=829440
out=test_data/vectors
rm -rf "$out"

# clip <chunk> <first frame> <count>
clip() {
    mkdir -p "$out/$1"
    dd if="test_data/chunks/$1/video.yuv" of="$out/$1/video.yuv" bs=$size skip="$2" count="$3" 2>/dev/null
    last="$(($3 - 3)):$3"
    "$bin" decode "$out/$1/video.yuv" "$out/$1/plain.yuv" --frames "$last"
    "$bin" decode "$out/$1/video.yuv" "$out/$1/filtered.yuv" --frames "$last" \
        --filters colour-noise,sharp-colour,luma-noise,next-lines,halos --saturation 1.4
}

# Real tapes, chosen without close-ups of people: flat bright colours, night, dusk, and lights that saturate.
clip own-17h24b-c00 40 12
clip own-17h34-c00 58 12
clip own-17h47-c00 50 12
clip own-17h54-c00 50 12
# Written by synthetic.py, with the expected picture and line order.
for name in synthetic-clean synthetic-cnr26 synthetic-cnr20; do
    clip $name 0 8
    cp "test_data/chunks/$name/sim.json" "$out/$name/"
done
dd if=test_data/chunks/synthetic-clean/truth.yuv of="$out/synthetic-clean/truth.yuv" bs=$size count=8 2>/dev/null

mkdir -p dist
# Without the name of the user who packs.
COPYFILE_DISABLE=1 tar -c --uid 0 --gid 0 --uname "" --gname "" --no-xattrs -J -f dist/test-vectors.tar.xz -C test_data vectors
ls -l dist/test-vectors.tar.xz
shasum -a 256 dist/test-vectors.tar.xz
