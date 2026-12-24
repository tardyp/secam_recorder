#!/bin/sh
# Fills test_data/ from nothing. Every step resumes where it stopped; downloads take a while.
set -e
cd "$(dirname "$0")"
./install_tools.sh
./synthetic.py
./probe.py
./features.py
./select_chunks.py
./fetch_chunks.py
if [ ! -d ../../test_data/golden ] && [ -x ../../test_data/tools/secam-pipeline-baseline ]; then ./make_golden.sh; fi
./make_snapshots.sh
