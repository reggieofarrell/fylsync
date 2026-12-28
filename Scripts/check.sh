#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
echo "FylSync source and integration checks"
echo "FreeFileSync 14.14 source provenance"
(
  cd Engine
  echo "0d091e5638d847006f7921c86066ec063af5120e515d116b71eae8a20ba73a78  upstream/FreeFileSync-14.14-source.zip" | shasum -a 256 -c -
  for source in upstream/FreeFileSync/Source/base/* upstream/License.txt; do
    unzip -p upstream/FreeFileSync-14.14-source.zip "${source#upstream/}" | cmp - "$source"
  done
)
SANITIZE=1 Engine/test.sh
Scripts/test-local.sh
Scripts/test-rules.sh
Scripts/test-compatibility.sh
Scripts/test-comparison.sh
Tests/test-retention.sh
Tests/test-restore.sh "$@"
Scripts/test-volumes.sh
Scripts/test-drive-roots.sh
Tests/Transport/check.sh
Engine/recovery-test.sh
Tests/drive-roundtrip.sh
Tests/Parallel/check.sh "$@"
Tests/Live/check.sh
App/Tests/test-model.sh
App/Tests/test-folders.sh
App/Tests/test-layout.sh
if [[ ${1:-} == --large ]]; then Tests/Streaming/check.sh; fi
Scripts/test-scale.sh "$@"
echo "All offline checks passed."
