#!/usr/bin/env bash
# Focused check for the MLP1 rcheevos-long-chains patch: builds the rcheevos in
# the fetched RetroArch source on the host with and without the patch, and
# loads two made-up achievement sets through each with
# tests/rcheevos-long-chains/check.c. Everything the parser built and 300
# frames of results have to be byte-identical, and the set with long
# AddAddress/AddSource chains has to load at least five times faster.
# Needs no RetroAchievements account and no network.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATCH="$ROOT_DIR/patches/mlp1/0011-rcheevos-long-memref-chains.patch"
TEST_DIR="$ROOT_DIR/tests/rcheevos-long-chains"
RETROARCH_SRC_DIR="${RETROARCH_SRC_DIR:-$ROOT_DIR/workdir/src/RetroArch}"
CC="${CC:-cc}"

fail() {
    printf 'rcheevos-long-chains-patch: %s\n' "$1" >&2
    exit 1
}

[ -d "$RETROARCH_SRC_DIR/.git" ] ||
    fail "no fetched RetroArch source at $RETROARCH_SRC_DIR (run ./fetch-retroarch.sh)"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

build() { # build NAME: compile the scratch copy named NAME
    local rc="$scratch/$1/deps/rcheevos" common="$scratch/$1/libretro-common" md5=
    # rcheevos hashes with CommonCrypto on macOS and RetroArch's md5.c elsewhere.
    [ "$(uname -s)" = Darwin ] || md5="$common/utils/md5.c"
    # The sources Makefile.common lists, less the disc and ROM hashing.
    "$CC" -std=gnu99 -O2 -Wall -Wno-deprecated-declarations -D_GNU_SOURCE \
        -I "$rc/include" -I "$rc/src" -I "$common/include" \
        -o "$scratch/$1/check" "$TEST_DIR/check.c" \
        "$rc"/src/rc_client.c "$rc"/src/rc_compat.c "$rc"/src/rc_util.c \
        "$rc"/src/rc_version.c "$rc"/src/rcheevos/*.c "$rc"/src/rapi/*.c \
        ${md5:+"$md5"} -lm -lpthread
}

# From HEAD, not the working tree: a build in progress has patches applied.
for name in without with; do
    mkdir -p "$scratch/$name"
    git -C "$RETROARCH_SRC_DIR" archive HEAD -- deps/rcheevos \
        libretro-common/include libretro-common/utils/md5.c | tar -x -C "$scratch/$name"
done
(cd "$scratch/with" && git apply "$PATCH") ||
    fail "patch does not apply to the fetched RetroArch source"
for name in without with; do
    build "$name" || fail "check does not build $name the patch"
done

for set in mixed long; do
    for name in without with; do
        "$scratch/$name/check" "$set" "$scratch/$name/$set.dump" > "$scratch/$name/$set.out" ||
            fail "the $set set does not load $name the patch"
    done
    cmp "$scratch/without/$set.dump" "$scratch/with/$set.dump" ||
        fail "the $set set parses or runs differently with the patch"
    read -r before parsed total modified < "$scratch/without/$set.out"
    read -r after _ < "$scratch/with/$set.out"
    [ "$parsed" -eq "$total" ] || fail "only $parsed of $total achievements parsed in the $set set"
    printf 'ok   %s set: identical result, %s achievements, %s modified memrefs, %s ms -> %s ms\n' \
        "$set" "$total" "$modified" "$before" "$after"
done
awk -v before="$before" -v after="$after" 'BEGIN { exit !(before >= 5 * after) }' ||
    fail "the long set does not load at least five times faster with the patch"
