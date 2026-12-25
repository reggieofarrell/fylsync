#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-only
# FylSync adaptation of FreeFileSync 14.14, 2026-12-24. See README.md.
# Do not change line ranges without auditing the upstream pin.
set -eu
out=$1
cd "$(dirname "$0")/upstream/FreeFileSync/Source/base"
shasum -a 256 --check ../../../../upstream.sha256 >/dev/null

# Each selected range is verbatim. Port-specific glue lives in FylSyncEngine.cpp.
excerpt() {
    printf '\n#line %s "FreeFileSync/Source/base/%s"\n' "$2" "$1"
    sed -n "${2},${3}p" "$1"
}
{
    excerpt structures.h 1 5
    excerpt structures.h 34 53
    excerpt structures.h 81 103
    excerpt structures.h 108 114
    excerpt structures.h 127 139
    excerpt structures.cpp 98 115
    excerpt file_hierarchy.h 79 83
    excerpt file_hierarchy.h 90 109
} > "$out/types.inc"
{
    excerpt file_hierarchy.h 1 5
    excerpt file_hierarchy.h 1140 1146
    excerpt file_hierarchy.h 1158 1163
    excerpt file_hierarchy.h 1197 1238
} > "$out/category.inc"
{
    excerpt algorithm.cpp 1 5
    excerpt algorithm.cpp 231 234
} > "$out/change.inc"
{
    excerpt algorithm.cpp 1 5
    excerpt algorithm.cpp 610 614
} > "$out/precheck.inc"
{
    excerpt algorithm.cpp 1 5
    excerpt algorithm.cpp 749 788
} > "$out/direction.inc"
{
    excerpt file_hierarchy.cpp 1 5
    excerpt file_hierarchy.cpp 71 105
} > "$out/operation.inc"
{
    excerpt file_hierarchy.cpp 1 5
    excerpt file_hierarchy.cpp 135 172
} > "$out/overwrite.inc"
{
    excerpt comparison.cpp 1 5
    excerpt comparison.cpp 509 509
} > "$out/content.inc"
{
    excerpt binary.cpp 1 5
    excerpt binary.cpp 22 '$'
} > "$out/bytewise.inc"
{
    excerpt comparison.cpp 1 5
    excerpt comparison.cpp 738 765
    excerpt comparison.cpp 772 852
    excerpt comparison.cpp 855 876
    printf '    });\n'
    excerpt comparison.cpp 905 925
} > "$out/merge.inc"
{
    excerpt file_hierarchy.h 1 5
    excerpt file_hierarchy.h 86 87
    excerpt file_hierarchy.h 112 139
} > "$out/effective.inc"
{
    excerpt file_hierarchy.cpp 1 5
    excerpt file_hierarchy.cpp 238 242
} > "$out/get-operation.inc"
{
    excerpt synchronization.cpp 2 5
    excerpt synchronization.cpp 1253 1254
} > "$out/sync-declarations.inc"
{
    excerpt synchronization.cpp 2 5
    excerpt synchronization.cpp 1747 1748
    excerpt synchronization.cpp 1750 1766
    excerpt synchronization.cpp 1769 1773
} > "$out/create.inc"
{
    excerpt synchronization.cpp 2 5
    excerpt synchronization.cpp 1829 1834
} > "$out/remove.inc"
{
    excerpt synchronization.cpp 2 5
    excerpt synchronization.cpp 1844 1846
    excerpt synchronization.cpp 1883 1885
} > "$out/replace.inc"
{
    excerpt synchronization.cpp 2 5
    excerpt synchronization.cpp 1926 1926
    excerpt synchronization.cpp 1942 1943
} > "$out/finish.inc"
