#!/bin/sh
# Downloads test_data/vectors, the clips made by pack_vectors.sh.
set -e
cd "$(dirname "$0")/../.."
url=https://github.com/tardyp/secam_recorder/releases/download/test-vectors-1/test-vectors.tar.xz
sha256=d5088a71f9f65a5ab744232e8553db81e92131347a12772c259a1e890d38ce4e

archive="$(mktemp)"
trap 'rm -f "$archive"' EXIT
curl --fail --location --silent --show-error --retry 3 --output "$archive" "$url"
echo "$sha256  $archive" | shasum -a 256 --check --quiet
rm -rf test_data/vectors
mkdir -p test_data
tar -x -f "$archive" -C test_data
