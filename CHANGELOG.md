# FylSync changelog

The build numbers distinguish previews packaged on the same day. Entries for builds 1–6 were reconstructed from the archived source packages.

## 0.9.8 — 2026-12-28 (build 23)

- Skip Windows recycle bins, system volume data, thumbnail caches and desktop.ini on both sides. View the seven new names under **Sync Settings → Filters → Built-in exclusions**.
- Warn during Compare and before sync when an eligible autorun.inf contains a Windows launch command or can’t be inspected within 64 KiB. FylSync skips the affected path on both sides and preserves its history, even if the copies already match.

## 0.9.7 — 2026-12-28 (build 22)

- Follow the comparison from opening folders through preparing results with a linear progress bar, including Fast comparisons that read no file contents.
- Estimate the number of files and time left to scan using previous counts for the pair and current scan speed. Show checksum bytes and paths compared separately. Only successful comparisons and verifications update the saved counts.

## 0.9.6 — 2026-12-28 (build 21)

- Choose a comparison method for each pair in **Sync Settings → Comparison**. Cached checksums is the default. Fast lets two local folders match by size and modification time. Full content rereads local files and refreshes the cache.
- Reuse SHA-256 checksums for unchanged files across comparisons and restarts. Keep metadata-only matches separate from verified checksums and recheck affected files when syncing.
- Show the current folder and filename, file count, data size, checksum progress, speed and estimated hashing time remaining.

## 0.9.5 — 2026-12-28 (build 20)

- Select a saved folder pair by clicking its name, icon or the space around it in the sidebar. Clicking the selected Google Drive pair again still refreshes its folder name.

## 0.9.4 — 2026-12-25 (build 19)

- Support Finder slashes, literal backslashes and long Unicode names in comparisons, transfers, filter selections and restores. Preserve the original filename on disk.
- Add **Sync → Compatibility Scan…** for a read-only check of both folders using the current filters. Search issues by side, path or reason.
- Let Compare and Sync continue with unrelated files when individual items are inaccessible, unsupported or ambiguous. Review skipped paths on both sides and keep their previous sync history. Incomplete listings, changed roots and damaged history still block the operation.

## 0.9.3 — 2026-12-25 (build 18)

- Pair a whole writable external drive after a one-time warning. Existing pairs prompt on the next Compare. FylSync verifies drive and folder identities before comparing or syncing and keeps the startup volume protected.
- Support replacing files on HFS+ disks that lack atomic file swaps. Preserve the original if another app creates a file at the destination during replacement.

## 0.9.2 — 2026-12-25 (build 17)

- Skip eight more macOS metadata patterns on both sides of every pair. View all built-in exclusions in Sync settings → Filters. Previously synced copies stay in place and older vault records remain available.
- Choose files and folders in Sync settings → Filters to generate editable include and exclude patterns by path, name or extension. The picker escapes special characters in filenames.

## 0.9.1 — 2026-12-25 (build 16)

- Set a default conflict action for each folder pair. Compare still flags every conflict, and missing copies default to restoring the surviving file.
- Resolve checked conflicts together, either across the comparison or within filtered results. Review affected filenames, choose separately for missing copies and undo the last batch before syncing.

## 0.9.0 — 2026-12-24 (build 15)

- Connect multiple Google accounts through Personal mode. Each account has its own Keychain entry. Choose the account for each Drive folder pair and see its email when reviewing a sync.
- Recover existing account associations from verified sync history or the pending transfer record. Pairs without a confirmed account pause for confirmation. Disconnecting one account leaves the others available.
- Check GitHub for a new release automatically once a day while FylSync is open. Use the FylSync menu to check manually or disable automatic checks. Downloads and installation stay manual.
- Publish a universal Mac disk image, corresponding source and SHA-256 checksums with each release.
- Filter the comparison to show files present on only one side, including proposed deletions and conflicts.
- Add per-pair include patterns to Sync Settings → Filters. Exclusions take priority. Hidden paths keep their previous sync history.
- Scan local files while listing Drive and reuse the local hashing buffer during each scan. Both snapshots must pass verification before sync can proceed.

## 0.8.1 — 2026-12-24 (build 14)

- All new Google Drive connections now start in the Personal mode wizard. FylSync ignores preconfigured client files and leaves them in place.
- Removed the build and packaging option for embedding a Google OAuth client.
- Existing authorized connections can still reconnect through Keychain. This release continues to use one Google account per Mac.

## 0.8.0 — 2026-12-24 (build 13)

- Added a four-step Google Personal mode wizard. Each collaborator can connect with a Desktop app client they create in their own Google account.
- Check the downloaded JSON locally and open the Drive API page for the selected project when its ID is available. Sign in only after reviewing permissions.
- Keep configured sign-in, existing Desktop app clients and Keychain reconnect available. Standard builds include no Google credentials.
- Added tests for navigation, invalid imports, project selection, changed files, refused access and sign-in retries.

## 0.7.2 — 2026-12-24 (build 12)

- Removed the seven-day testing notice from Google sign-in. It appeared even for projects in production.
- Kept reconnect instructions for expired or revoked access without assuming the Google Cloud project’s publishing status.

## 0.7.1 — 2026-12-24 (build 11)

- Choose **Off**, **Protect destructive changes** or **Full history** for each folder pair. New pairs protect replaced and deleted files. Existing pairs retain full history and their previous limits.
- Release temporary copies after verification while preserving interrupted runs and resumable transfers.
- Show vault usage and set optional limits by verified run count, age and storage. Clear verified copies to Trash without changing either working folder.
- Choose a separate vault location, including an external disk. FylSync checks the folder identity before syncing and leaves previous locations intact.
- Added migration, cleanup, restore, external disk, large transfer and controller tests.

## 0.7.0 — 2026-12-24 (build 10)

- Added **Sign in with Google** on configured Macs and an in-app setup guide for a personal desktop client.
- Show the connected account name, email and thumbnail when available. Keep the profile in this Mac’s Keychain.
- Reconnect with the saved client after access expires. Check the returning account ID before replacing a known sign-in.
- Added an opt-in build for invited testers. Standard builds and source archives exclude OAuth configuration.
- Added offline sign-in tests, account and setup screen checks, and Drive profile field checks against Google’s public schema.

## 0.6.2 — 2026-12-24 (build 9)

- Established FylSync as a standalone Mac app with a dedicated bundle identifier, local library, recovery vault, transfer cache and Google Drive Keychain entry.
- Updated the interface, diagnostics, build tools and source distribution. Retained the existing two-arrow icon and FreeFileSync credits.

## 0.6.1 — 2026-12-24 (build 8)

- Replaced the running-app warning with checks for open files involved in Sync and Version Vault restores. New downloads into an empty local folder no longer prompt about unrelated apps.
- Show affected files by application and access mode. Added **Check Again**, **Sync Anyway** and **Restore Anyway**. Recheck before starting and require fresh review if a new file or process appears.
- Removed editor-specific prompts and made the exclusion preset names generic. Existing patterns and saved pairs are unchanged.
- Added tests with real file handles in separate processes and warning layouts in both themes.

## 0.6.0 — 2026-12-24 (build 7)

- Reuse network connections and transfer up to four independent files at a time for Google Drive uploads and downloads. Retained 8 MiB blocks and per-file resumable checkpoints.
- Keep Drive folder creation, conflict decisions, replacements, moves and deletes ordered. Stop scheduling on failure and record out-of-order completions for review.
- Show simultaneous transfers in the progress panel. Calculate aggregate speed using elapsed time and exclude resumed bytes.
- Added offline tests for parallel transfers, rate limiting, interrupted downloads, damaged content and recovery.
- Added this changelog to the source distribution and disk image.

## 0.5.0 — 2026-12-24 (build 6)

### Drive folder selection

- Added a native macOS folder picker with **My Drive**, **Shared with me**, **Starred**, search, and navigation through nested folders. **New Folder** creates a folder in Drive as soon as you confirm.
- Kept **Paste folder link** for Drive URLs and folder IDs. When connected, FylSync checks the folder and shows its name before saving a pair.
- Made local paths open in Finder and Drive folder names open in the browser. Right-click a Drive name to copy its folder ID.

### Existing pairs

- Replaced raw Drive IDs in the pair view and sync review with folder names. FylSync shows the cached name while checking Drive on selection and refreshes it on comparison.
- Preserved the original folder ID, custom pair label, and sync history across Drive renames and moves. A rename after review requires a fresh comparison.
- Added warnings for offline, inaccessible, and trashed folders. A cached name alone cannot authorize a sync.

## 0.4.0 — 2026-12-24 (build 5)

- Added a searchable **Version Vault** with a **Deleted only** filter, save time, source, and size. **Show in Finder** remains available for older or interrupted runs.
- Added **Restore** for individual files from verified runs. Review the local destination before restoring. If the original name is taken, **Restore a Copy** proposes a separate name.
- Added checks for changed recovery data, replaced folders, and files that appear during restoration. Restore leaves the vault copy, the other endpoint, and the last sync baseline intact. Use **Compare** and **Sync** to share the result.

## 0.3.0 — 2026-12-24 (build 4)

- Added **Update**, **Mirror**, and **Custom** rules alongside **Two-way**. Each pair can exclude files and folders, with presets for Ableton analysis files and backup folders.
- Added per-file selection and **Only results**. Deferred changes retain their previous sync history.
- Recognized verified moves and renames. Eligible Drive moves preserve the file ID and avoid uploading the contents again.
- Added transfer progress, average speed, and estimated time remaining. Added optional limits on how many verified recovery runs to keep. Older eligible runs go to Mac Trash.
- Added the **Resume & rename** diagnostic and optional second-account checks. Improved verification when Drive updates file metadata during indexing.

## 0.2.0 — 2026-12-24 (build 3)

- Removed the 512 MiB per-file limit. FylSync streams file data in bounded chunks during staging, transfer, and verification.
- Added resumable Drive uploads and downloads. After an interruption, compare and approve the sync again on the same Mac and pair. FylSync checks saved progress before reusing it. Local transfers restart.
- Added destination write sizes to the sync review, including the extra copies created by **Keep both**.
- Added tests for transfers beyond 4 GiB, interrupted requests, damaged checkpoints, and changes made during transfer.

## 0.1.1 — 2026-12-24 (build 2)

- Added Intel support alongside Apple silicon in a universal macOS app.
- Recorded pending operations before writing so FylSync can flag conflicts after an interrupted sync. Added checks for late edits and reappearing files.
- Started tracking Drive file IDs to distinguish confirmed removals from lost access. Missing or ambiguous evidence now stops a proposed local deletion.
- Added a **Test connection** diagnostic for Drive and automated checks for process interruption, HTTP failures, and removable volumes.

## 0.1.0 — 2026-12-24 (build 1)

- Released the first Apple silicon preview for macOS 15 and later. The native SwiftUI app uses comparison and file-handling routines adapted from FreeFileSync 14.14.
- Added saved folder pairs for two local folders or a Mac folder and Google Drive, with Google sign-in and Keychain storage.
- Added manual **Compare** and **Sync**, content-based change detection, sync history, and conflict resolution including **Keep both**.
- Added local recovery copies before changes, Drive Trash for removals, and verification before recording a successful sync. The initial limit was 512 MiB per file.
