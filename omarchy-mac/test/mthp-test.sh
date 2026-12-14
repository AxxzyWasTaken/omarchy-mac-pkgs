#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/base-test.sh"

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

"$ROOT/install" "$stage"
conf="$stage/usr/lib/tmpfiles.d/99-aurora-mthp-2m.conf"
[[ -f $conf ]] || fail '99-aurora-mthp-2m.conf is installed into /usr/lib/tmpfiles.d'

grep -qx 'w- /sys/kernel/mm/transparent_hugepage/hugepages-32768kB/enabled - - - - madvise' "$conf" ||
  fail '32 MiB THP enabled is set to madvise'
grep -qx 'w- /sys/kernel/mm/transparent_hugepage/hugepages-2048kB/enabled - - - - always' "$conf" ||
  fail '2 MiB contpte mTHP is set to always'
grep -qx 'w- /sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_none - - - - 256' "$conf" ||
  fail 'khugepaged max_ptes_none is set to 256'

pass '99-aurora-mthp-2m.conf configures 32 MiB madvise, 2 MiB mTHP always, and khugepaged max_ptes_none=256'
