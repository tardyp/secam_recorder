#!/bin/sh
# Times the decoder against an earlier version, by default the last release, on this machine, as Markdown.
# Fails if it became more than 25 % slower. Needs scripts/testdata/fetch_vectors.sh.
# usage: scripts/bench.sh [revision]
set -e
export LC_ALL=C
cd "$(dirname "$0")/.."
before="${1:-$(git describe --tags --match 'v*' --abbrev=0)}"
work="$(mktemp -d)"
trap 'git worktree remove --force "$work/source" 2>/dev/null || true; rm -rf "$work"' EXIT

# Built like the application, for both processors.
build() { # <name> <source folder> [options]
    name="$1" source="$2"
    shift 2
    set -- swift build -c release --arch arm64 --arch x86_64 --product secam-pipeline --package-path "$source" --scratch-path "$work/build-$name" "$@"
    "$@" >"$work/log" 2>&1 || { cat "$work/log" >&2; exit 1; }
    cp "$("$@" --show-bin-path 2>/dev/null)/secam-pipeline" "$work/$name"
}
git worktree add --quiet --detach "$work/source" "$before"
build before "$work/source"
build now .
versions="before now"
if [ "$(uname -m)" = x86_64 ]; then
    build now-sse . -Xcc -DSECAM_NO_AVX2
    versions="before now now-sse"
fi

for i in 1 2 3 4; do cat test_data/vectors/own-*/video.yuv; done >"$work/video.yuv"
for round in 1 2 3 4 5; do for filters in none all; do for version in $versions; do
    options=
    [ $filters = none ] || options="--filters colour-noise,sharp-colour,luma-noise,next-lines,halos"
    # The first 5 frames are not timed, but their processor time is counted.
    /usr/bin/time -p "$work/$version" decode "$work/video.yuv" /dev/null --bench $options 2>&1 |
        awk -v key="$filters $version" '/^bench/ { split($2, ms, "="); split($3, n, "=") } /^(user|sys)/ { cpu += $2 }
            END { if (!n[2]) exit 1; print key, ms[2], 1000 * cpu / (n[2] + 5) }' >>"$work/times"
done; done; done

echo "### $(sysctl -n machdep.cpu.brand_string), $(sysctl -n hw.ncpu) cores, macOS $(sw_vers -productVersion)"
echo
echo "Best of 5 runs, in ms per frame; 40 ms are available."
echo
echo "| Filters | Version | Duration | Processor time | Speed |"
echo "|---|---|---|---|---|"
awk -v before="$before" '
    { k = $1 " " $2; if (!(k in ms)) { order[++count] = k; ms[k] = $3; cpu[k] = $4 } if ($3 < ms[k]) ms[k] = $3; if ($4 < cpu[k]) cpu[k] = $4 }
    END {
        for (i = 1; i <= count; i++) {
            k = order[i]; split(k, part, " "); old = ms[part[1] " before"]
            name = part[2] == "before" ? before : part[2] == "now" ? "now" : "now, without AVX2"
            printf "| %s | %s | %.2f | %.1f | x%.2f |\n", part[1], name, ms[k], cpu[k], old / ms[k]
            if (part[2] == "now" && ms[k] > 1.25 * old) slower = 1
        }
        if (slower) print "\nSlower than " before "."
        exit slower
    }' "$work/times"
