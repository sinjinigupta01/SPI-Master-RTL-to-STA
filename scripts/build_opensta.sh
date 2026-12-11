#!/usr/bin/env bash
# Build OpenSTA (and the CUDD library it needs) into tools/, pinned to fixed
# commits. Takes a few minutes; skipped if tools/bin/sta already exists.
# Needs: cmake g++ tcl-dev swig bison flex libfl-dev (FlexLexer.h) libeigen3-dev zlib1g-dev automake autoconf libtool
set -euo pipefail
cd "$(dirname "$0")/.."
TOOLS=$PWD/tools
OPENSTA_COMMIT=b534057c00a51f39ed4624dbe43d37136b395393
CUDD_TAG=3.0.0
[[ -x "$TOOLS/bin/sta" ]] && { echo "OpenSTA already built: $TOOLS/bin/sta"; exit 0; }
mkdir -p "$TOOLS/src" "$TOOLS/bin"

if [[ ! -f "$TOOLS/cudd/lib/libcudd.a" ]]; then
    rm -rf "$TOOLS/src/cudd"
    git clone -q https://github.com/cuddorg/cudd.git "$TOOLS/src/cudd"
    git -C "$TOOLS/src/cudd" checkout -q "$CUDD_TAG"
    # A fresh checkout has file times that make make() want to rerun
    # automake, so regenerate the build files first.
    (cd "$TOOLS/src/cudd" && autoreconf -fi > /dev/null 2>&1 \
        && ./configure -q --prefix="$TOOLS/cudd" && make -s -j"$(nproc)" && make -s install) > /dev/null
fi

rm -rf "$TOOLS/src/OpenSTA"
git init -q "$TOOLS/src/OpenSTA"
git -C "$TOOLS/src/OpenSTA" remote add origin https://github.com/parallaxsw/OpenSTA.git
git -C "$TOOLS/src/OpenSTA" fetch -q --depth 1 origin "$OPENSTA_COMMIT"
git -C "$TOOLS/src/OpenSTA" checkout -q FETCH_HEAD
cmake -S "$TOOLS/src/OpenSTA" -B "$TOOLS/src/OpenSTA/build" -DCUDD_DIR="$TOOLS/cudd" > /dev/null
make -s -C "$TOOLS/src/OpenSTA/build" -j"$(nproc)" > /dev/null
cp "$TOOLS/src/OpenSTA/build/sta" "$TOOLS/bin/sta"
echo "Built $TOOLS/bin/sta"
