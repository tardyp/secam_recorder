#!/bin/sh
# Records again the decoded pictures of test_data/vectors after an intended change of the output, and packs it as dist/test-vectors.tar.xz.
# Then publish the archive in a new release, test-vectors-<n>, and update fetch_vectors.sh.
# Clips that are not there yet are cut from test_data/chunks.
set -e
cd "$(dirname "$0")/../.."
swift build -c release --product secam-pipeline
bin="$(swift build -c release --show-bin-path)/secam-pipeline"
size=829440
out=test_data/vectors

# cut_frames <file of the chunk> <first frame> <count>
cut_frames() {
    [ -e "$out/$1" ] || dd if="test_data/chunks/$1" of="$out/$1" bs=$size skip="$2" count="$3"
}

# clip <chunk> <first frame> <count>
clip() {
    mkdir -p "$out/$1"
    cut_frames "$1/video.yuv" "$2" "$3"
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
    [ -e "$out/$name/sim.json" ] || cp "test_data/chunks/$name/sim.json" "$out/$name/"
done
cut_frames synthetic-clean/truth.yuv 0 8

mkdir -p dist
# Without the name of the user who packs.
COPYFILE_DISABLE=1 tar -c --uid 0 --gid 0 --uname "" --gname "" --no-xattrs -J -f dist/test-vectors.tar.xz -C test_data vectors
shasum -a 256 dist/test-vectors.tar.xz
