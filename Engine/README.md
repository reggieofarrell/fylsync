# FylSync’s FreeFileSync port

FylSync compiles a **subset of the FreeFileSync 14.14 C++ engine** for Apple silicon and Intel Macs. It uses the upstream recursive folder matching, content categories, change-based two-way direction rules, per-file operation selection, regular-file execution dispatch and streaming byte comparator. FylSync supplies the scanner, SHA-256 manifest database, transport, file mutations, recovery and interface. It does not run the stock FreeFileSync executable, its full synchronization scheduler or its Google Drive driver.

## Build and test

From this directory on a Mac with Xcode or Command Line Tools installed, run the following commands.

```sh
./build.sh /path/to/libFylSync.a
./test.sh
SANITIZE=1 ./test.sh
./recovery-test.sh
```

The build targets arm64 and x86_64 macOS 15.0 or later and uses Apple Clang C++20. Include Tree.swift, import FylSyncEngine.h as the bridging header, and link libFylSync.a with libc++ and CoreFoundation. By default the engine builds for the host architecture. The parent build script requests each architecture with FYLSYNC_ARCH and produces a universal binary. No network connection or third-party packages are needed for this component.

The C tests enumerate 64 three-way inputs against independent decision tables, test invalid input, exercise every truncation point in a two-row packet and compare real descriptors across block boundaries. The Swift tests cover 3,064 mixed rows including a 128-component path, normalization, aliases and file/folder collisions. C and Swift execution tests cover both directions, all operation types, invalid flags, callback failures and the absence of retries. SANITIZE=1 repeats the C tests with address and undefined-behavior sanitizers. The separate recovery test compiles the application’s service with FYLSYNC_TESTS and uses disposable local folders. It damages a recovery copy before a planned deletion, then checks that the target and history survive. It makes no Drive calls.

## Source provenance

The original source archive is bundled at [upstream/FreeFileSync-14.14-source.zip](upstream/FreeFileSync-14.14-source.zip). The archive SHA-256 is `0d091e5638d847006f7921c86066ec063af5120e515d116b71eae8a20ba73a78`. Its Changelog.txt identifies version 14.14 dated 2026-12-15. The source files retain Zenju’s copyright and GNU GPL version 3 notices. The original [License.txt](upstream/License.txt) includes the upstream edition notices and full license texts. FylSync adaptations in this directory are dated 2026-12-24 and distributed under GPL version 3. There is no warranty.

The eight input files under upstream/FreeFileSync/Source/base are unchanged. [extract.sh](extract.sh) verifies their checksums using [upstream.sha256](upstream.sha256), then emits selected lines with original source locations into a private build directory. [FylSyncEngine.cpp](FylSyncEngine.cpp), [Tree.inc](Tree.inc), [Isolated.inc](Isolated.inc) and [Execution.inc](Execution.inc) supply the macOS interfaces and the changes between those excerpts. The following table identifies the compilation inputs.

| Upstream file | Included behavior |
| --- | --- |
| structures.h, structures.cpp | Operation and direction types, getTwoWayDirSet |
| comparison.cpp | forEachSorted, matchFolders, regular-file and folder branches of MergeSides, content result assignment |
| file_hierarchy.h | Side selection, getEffectiveSyncDir, FilePair content methods and getCategory |
| algorithm.cpp | Creation and deletion classification, category prechecks, getSyncDirForChange and setSyncDirForChange |
| file_hierarchy.cpp | getSyncOperation, missing-side and regular-file branches of getIsolatedSyncOperation |
| binary.cpp | Comparison loop of filesHaveSameContent, including short reads and final blocks |
| synchronization.cpp | FolderPairSyncer::synchronizeFile side selection, synchronizeFileInt create, remove and overwrite switch branches and the removeItem transition |

To verify provenance against the archive directly, run the following commands here.

```sh
shasum -a 256 upstream/FreeFileSync-14.14-source.zip
for source in upstream/FreeFileSync/Source/base/* upstream/License.txt; do
    unzip -p upstream/FreeFileSync-14.14-source.zip "${source#upstream/}" | cmp - "$source" || exit 1
done
```

## Data contract and deliberate changes

* Tree.swift takes the union of the three manifests and passes a packed row per relative path to the C ABI. Four NUL-terminated fields encode UTF-8 path, last agreed digest, left digest and right digest. Empty digest means **confirmed absence**. Callers must abort on incomplete scans or untrusted metadata. The C++ engine cannot determine why an item was absent.
* The adapter builds separate virtual trees for the current sides and passes them to the upstream folder matcher. Baseline-only rows return equal. Empty directories are absent from the input. The adapter rejects ambiguous spellings, case and surrounding whitespace aliases, file/folder collisions, paths over 3,000 bytes, components over 255 bytes and paths deeper than 128 components. Swift performs additional path validation. Any failure aborts the entire result.
* The one baseline digest applies to both sides. The comparison against this digest replaces upstream size and modification-time checks. There is no move or rename inference. Files with changed paths can be planned as additions and removals. There is no temporary-file deletion rule, symlink handling, metadata replication, .ffs_db compatibility or support for other sync profiles in this port.
* The result codes are in [FylSyncEngine.h](FylSyncEngine.h). The service independently checks each decision against the manifests. Only a complete set of valid decisions can proceed. The planning call never writes files. Only the separate execution call invokes endpoint callbacks.
* The byte comparator uses pread on caller-owned regular file descriptors, validates file identities, sizes and timestamps before and after the comparison, and preserves offsets. Only 1 means verified equal. Both 0 and −1 block verification. A writer may still change a file after the last check. Keep projects closed and storage connected during sync.

## File execution boundary

For each resolved step, the Swift service calls `fylsyncExecute` with the target side and two presence flags. The C++ adapter builds the source and destination state. FreeFileSync’s `getSyncOperation` derives the operation. Its `synchronizeFile` selects the side and `synchronizeFileInt` selects the operation branch. [extract.sh](extract.sh) lists each verbatim range. [Execution.inc](Execution.inc) binds the branches to FylSync’s synchronous callback and checks the resulting in-memory state.

| Source present | Prior target present | Effect |
| --- | --- | --- |
| Yes | No | Call copy once to create |
| Yes | Yes | Call copy once to replace |
| No | Yes | Explicit deletion, call remove once |
| No | No | Reject with no callback |

Both languages check the operation and target before invoking the service. The service must also verify that an explicit deletion has no source path, side or stamp. A missing or unreadable source must abort the step. Swift captures any thrown error, signals failure to C++, and rethrows the original error after the C call returns. The bridge never retries or falls back to removal.

The upstream worker pool, deletion handler, pre-overwrite deletion callback, missing-source fallback, retry loop and platform-specific filesystem operations are excluded. The Swift service supplies recovery, transfer, replacement, deletion, byte verification and journal updates. A callback may fail after modifying a destination. Review recovery copies and rescan before continuing after any interrupted operation.
