#!/bin/sh
# Times the decoder on this machine against the last release and the last commit, as Markdown.
# Fails if it is more than 25 % slower than either. Needs scripts/testdata/fetch_vectors.sh.
set -e
export LC_ALL=C
cd "$(dirname "$0")/.."
ls test_data/vectors/own-*/video.yuv >/dev/null
# Without uncommitted changes, the last commit is what is measured: compare with the one before.
if git diff --quiet HEAD -- Sources Package.swift; then previous="$(git rev-parse HEAD^)"; else previous="$(git rev-parse HEAD)"; fi
release="$(git describe --tags --match 'v*' --abbrev=0 "$previous")"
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
git worktree add --quiet --detach "$work/source" "$release"
build release "$work/source"
git -C "$work/source" checkout --quiet "$previous"
build previous "$work/source"
build now .
versions="release previous now"
if [ "$(uname -m)" = x86_64 ]; then
    build now-sse . -Xcc -DSECAM_NO_AVX2
    versions="$versions now-sse"
fi

cat test_data/vectors/own-*/video.yuv >"$work/video.yuv"
measure() {
    for round in 1 2 3 4 5 6 7 8 9 10; do for filters in none all; do for version in $versions; do
        options=
        [ $filters = none ] || options="--filters colour-noise,sharp-colour,luma-noise,next-lines,halos"
        /usr/bin/time -p "$work/$version" decode "$work/video.yuv" /dev/null --bench $options 2>"$work/log" || { cat "$work/log" >&2; exit 1; }
        # The first 5 frames are not timed, but their processor time is counted.
        awk -v key="$filters $version" '/^bench/ { split($2, ms, "="); split($3, n, "=") } /^(user|sys)/ { cpu += $2 }
            END { print key, ms[2], 1000 * cpu / (n[2] + 5) }' "$work/log" >>"$work/times"
    done; done; done
}

# Writes the table of the best runs so far. Fails if the decoder is too slow.
report() {
    awk -v release="$release" -v previous="$(git rev-parse --short "$previous")" '
        BEGIN { name["release"] = release; name["previous"] = previous; name["now"] = "now"; name["now-sse"] = "now, without AVX2" }
        { k = $1 " " $2; if (!runs[k]++) { order[++count] = k; ms[k] = $3; cpu[k] = $4 } if ($3 < ms[k]) ms[k] = $3; if ($4 < cpu[k]) cpu[k] = $4 }
        END {
            print "Best of " runs[order[1]] " runs, in ms per frame; 40 ms are available.\n"
            print "| Filters | Version | Duration | Processor time | Speed |\n|---|---|---|---|---|"
            for (i = 1; i <= count; i++) {
                k = order[i]; split(k, part, " ")
                printf "| %s | %s | %.2f | %.1f | x%.2f |\n", part[1], name[part[2]], ms[k], cpu[k], ms[part[1] " release"] / ms[k]
                if (part[2] == "now") for (old in name) if (old ~ /^(release|previous)$/ && ms[k] > 1.25 * ms[part[1] " " old])
                    slower = slower "\nToo slow with filters: " part[1] ", compared with " name[old] "."
            }
            if (slower) { print slower; exit 1 }
        }' "$work/times" >"$work/report"
}

# Other programs, or other users of a shared machine, only ever add time: before finding the decoder slower, measure more.
status=1
for attempt in 1 2 3 4 5; do
    measure
    if report; then status=0; break; fi
done
echo "### $(sysctl -n machdep.cpu.brand_string), $(sysctl -n hw.ncpu) cores, macOS $(sw_vers -productVersion)"
echo
cat "$work/report"
exit $status
