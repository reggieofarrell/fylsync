# FylSync • Mac preview 0.9.8

[Download for Mac](https://github.com/reggieofarrell/fylsync/releases/latest) · [Website](https://reggieofarrell.github.io/fylsync/) · [Privacy policy](https://reggieofarrell.github.io/fylsync/privacy.html) · [Terms of use](https://reggieofarrell.github.io/fylsync/terms.html)

A native Mac app for manually comparing and syncing two copies of a project. Choose a local folder and either a second folder or a Google Drive folder. FylSync applies changes only when you approve them. FylSync has no background sync or schedule. **Use disposable copies while evaluating this build.** Earlier builds completed manual Google Drive handoff and Version Vault recovery tests on two Macs with separate accounts and synthetic files. Test a copy of your project before relying on a new pair.

**First launch** — FylSync starts with an empty library. Connect Google Drive if needed, then add your folder pairs. The first comparison has no shared history. A file missing on one side can be proposed for copying even if someone previously deleted it. Review all proposed changes before syncing.

See the [changelog](CHANGELOG.md) for changes in each release.

## Start on your Mac

This release targets **Apple silicon and Intel Macs running macOS 15 or newer**. Download the versioned DMG and SHA256SUMS from [GitHub Releases](https://github.com/reggieofarrell/fylsync/releases/latest). In their folder, run `shasum -a 256 FylSync-*.dmg` and compare the checksum for your file with SHA256SUMS. Quit FylSync before opening the disk image and copying FylSync.app into Applications. This preview uses an ad hoc signature. It is not signed with a Developer ID or notarized by Apple. A downloaded copy may be blocked by Gatekeeper. If that happens, build from the included source on the receiving Mac. Keep macOS protections enabled.

FylSync checks the public GitHub release feed on launch when due and about once a day while open. Use **FylSync → Check for Updates…** to check manually, or turn off **Automatically Check for Updates**. FylSync opens the release page only when you choose it. It never downloads or installs an update in the background. Demo mode skips these requests.

To explore the interface without touching any projects, run the example below in Terminal after copying the app to Applications. The demo uses simulated files with syncing disabled. The self-test runs only against new disposable folders, then removes those test folders.

```sh
/Applications/FylSync.app/Contents/MacOS/FylSync --demo
/Applications/FylSync.app/Contents/MacOS/FylSync --self-test
```

1. First try **New Folder Pair → Another folder** with two disposable folders. Use an independent backup for anything valuable. Each person should have a separate local working folder outside any automatically synced location.
2. For direct Google Drive access, see the included **Google Drive.md** or [Drive setup guide](Drive/SETUP.md). Open **Google Drive** in the sidebar. Follow the Personal mode wizard to create a Desktop app client, import its JSON, enable the Drive API and sign in. Each collaborator uses their own Google account and client. New connections go through the wizard. FylSync ships without OAuth credentials and ignores old configuration files. Each Mac signs in separately and grants access to the entire Drive account. Use a dedicated account for testing. **Reconnect** reuses the saved client. Under **Google Drive → Test connection**, try **Basic connection** and **Resume & rename**. Each uses one synthetic file. The latter deliberately interrupts both directions and tests a competing edit. Each test requires its own empty folder and explicit confirmation. A failed test can leave the test file in that folder or in Trash. Stop if the test fails. Share one actual project folder with the other account as Editor. Each Mac can browse to the folder or paste its link.
3. Keep the default **Two-way** mode and choose **Compare**. Review every direction before proceeding. A first comparison has no deletion history. A file found on one side will copy to the other. If both folders already match, use **Save comparison** once to establish their shared state.
4. Check **Conflicts**, **Replacements** and **Deletions**. Uncheck any change to defer it. Search and the row filters only change what is visible. **Mac only** and **Drive only** (or **Left only** and **Right only**) show files present on just one side, including proposed deletions and conflicts. Verified renames appear under **Moves**. **Sync** includes every checked row, even hidden ones. Choose **Only results** to sync just the visible rows. **Write size** counts new and replacement file contents at each destination, including both extra copies from **Keep both**. Network traffic and free space requirements can differ. Cancel if any action is unexpected.
5. Wait for success and compare once more before handing off. A fully synced pair will show no actions. Deferred differences can appear again. On the second Mac, compare and download all changes before opening the project.

## Sync an external drive

Select a writable external volume in the folder picker. Review the paths and confirm once when saving the pair. For a previously saved pair, choose **Compare** to do this. Confirmation records the identity of each local endpoint. It never starts a sync. If a drive goes missing or a different drive or folder appears in its place, reconnect the original. Create a new pair for a deliberate replacement. FylSync blocks whole startup and internal volumes. Use a dedicated folder outside the sync pair for a custom Version Vault.

Whole-drive sync includes ordinary hidden files outside the built-in exclusions. Check **Sync Settings → Filters** and review the first comparison carefully. FylSync ignores GoodSync’s working files and starts its own history. If one side is missing a file, Two-way sync can copy it back. If both sides match, choose **Save comparison**.

On HFS+, replacement uses two exclusive renames. The original briefly has a temporary name while FylSync installs the new file. If another writer takes the destination, FylSync keeps both copies and stops. Inspect any leftover `.fylsync-tmp-*` files and your recovery copies before continuing.

## Choose a Google Drive folder

Use **Google Drive → Add Account…** to repeat Personal setup for another Google account. Choose the account in **New Folder Pair → Google Drive**. Changing that choice clears the previous folder selection. Choose the local working folder, then click **Choose…** under **Google Drive folder**. Connect your account from the sidebar first to enable browsing.

- Browse **My Drive**, **Shared with me** or **Starred**. Search by folder name and press Return to search across Drive. Clear the search to go back. Use **Load more folders** for additional pages.
- Select a row and click **Select Folder**, or double-click a folder or click its chevron to browse inside. Use Back or the folder menu above the list to go up. You can select the current folder even when it’s empty. Select a project folder inside a drive. Drive roots, shortcuts and individual files are ineligible.
- **New Folder** creates an actual folder immediately after you confirm **Create**. Cancelling the pair later leaves that folder in Drive. This action requires permission to add children. Shared with me, Starred and search results are collections. Open a writable folder to create a child.
- **Paste folder link…** accepts a Drive folder URL or ID. When connected, wait for the verified name before saving. If no account is connected, save the link and confirm the account in Google Drive settings later. Keep any resource key in the link.
- If folders share a name, check the owner and open the folder in Drive from its context menu to confirm the location. Each collaborator should select the same shared folder.

### Existing pairs

Each Drive pair uses its own saved Google account. On upgrade, FylSync recovers the account from the last verified sync or pending transfer record. If neither exists, select the pair, open **Google Drive**, choose the correct account and confirm **Use this account**. A missing account pauses only its pairs. Reconnect it or add the original account again. A different account with access to the same folder cannot take over its transfers.

Open an existing pair normally. FylSync keeps the pair name, original Drive folder ID and sync history. It shows the last known Drive name and checks the current name when you select the pair. A rename or move within your accessible Drive updates the display without redirecting sync. Compare also refreshes the name. The pair’s sidebar label stays yours to rename.

Click a local path to open Finder or click the Drive folder name to open it in the default browser. Right-click the Drive name for **Copy Folder ID**. If your browser is signed in to another Google account, switch accounts there.

If FylSync cannot verify access it shows a warning. Check the connection, sharing and Drive Trash, then retry. A cached name alone cannot authorize a sync. You can still restore local versions offline. macOS may ask for Keychain access on the first lookup after installing a new ad hoc build.

## Open files and shared projects

FylSync checks for local file use when you review a sync or restore and once more before starting. It matches selected files by device and inode against file descriptors visible to the current macOS user. It checks both folders for a local pair and only this Mac for a Drive pair. It does not inspect another computer or upload a list of apps. An empty local destination receiving only new downloads needs no open-file scan.

FylSync warns when a selected source is open for writing or when a file to be replaced, moved or deleted is open for reading or writing. Browsing a folder, monitoring filesystem events or reading a copy source does not trigger the warning. The Version Vault checks the saved source and warns about a writer editing an original that will be kept. A restore still cannot overwrite your working file.

Save and close the listed files and choose **Check Again**. You can cancel, or use **Sync Anyway** or **Restore Anyway** to accept the listed risks for that operation. A new conflict requires another review. Replacement, deletion, retention and recovery checks still apply.

This is a best-effort check. macOS can hide processes, and editors can close their file handles while keeping a project open in memory. A file can also open after the check. Keep the affected files closed until verification finishes.

Collect any linked media and check application, plug-in and library compatibility on both Macs. Store the entire project in its own folder. FylSync cannot merge two edits to a binary project file.

**One person edits or syncs at a time.** Wait for the first Mac to finish before starting the second. Pause other sync tools that touch the same working folder. Agreements are tracked independently on each Mac. There is no distributed lock. When a Drive item disappears, FylSync checks its original ID before proposing local removal. Lost visibility, an unconfirmed deletion or an unreadable Trash record stops the comparison. The owner may have to restore sharing or restore the item from Trash. Older pairs without stored Drive IDs should save a matching comparison while both copies are intact. Do not enable GoodSync encryption or packing on a shared folder intended for ordinary files.

## Choosing a comparison method

Open **Sync Settings → Comparison** for a saved pair. Saving settings clears its preview. These settings apply separately on each Mac.

- **Cached checksums** is the default for new and existing pairs. The first comparison reads the included local files. Later comparisons reuse SHA-256 checksums when the pair, folder, path, file identity, size, modification time and change time still match. A changed file is read again. On disks with coarse timestamps, an edit within the same clock tick may require another read.
- **Fast** is available for two local folders. It can accept matching files by size and exact modification time without reading their contents. This is useful for large existing copies with preserved timestamps. New differences, one-sided files and paths with verified history still use checksums. FylSync reports how many matches relied on metadata alone. These matches can influence subsequent edit and deletion proposals. Two files can have different contents despite matching sizes and times. Use **Full content** to check for such differences before relying on an unfamiliar backup.
- **Full content** bypasses saved checksums and rereads the contents of every included local file on each scan. It also refreshes the cache. For Drive, both available modes use the current SHA-256 supplied by Google. If Google omits it, FylSync can download the file for hashing. Cached mode can reuse that result for the same Drive item and version.

The private cache lives in a per-pair `.checksums` file in `~/Library/Application Support/FylSync/`. It contains paths, file metadata and digests. A missing or damaged cache can be rebuilt independently of sync history. Compatibility Scan leaves it alone. Sync still verifies originals and written files. Review all proposed replacements and deletions.

The comparison bar estimates overall progress through scanning, hashing and preparing results. Its percentage accounts for the current stage, so it can differ from the fraction of files scanned. The bar can pause if more files appear or a large file needs a checksum. Only a completed comparison reaches 100%.

FylSync remembers each side’s file count after a successful comparison or verification. The small private `.scan-counts` file beside the checksum cache contains the counts and a fingerprint of the pair, folders and filters. These estimates never affect sync decisions. If no matching counts exist, FylSync can estimate from saved sync history or the first nonempty folder it finishes scanning. Until then the bar is indeterminate and live file counts show activity.

The scan shows the current side and filename, file count, size of files found and files per second. Time left to scan covers discovery only. When hashing, a second bar measures bytes read against known checksum work. Hashing time can change as Drive returns more files. The final comparison counts distinct paths, including matches found using metadata.

## Check an existing folder pair

Choose **Sync → Compatibility Scan…** or click the checklist beside Sync Settings. FylSync inspects both sides with your current filters and reports eligible file counts. Search by side, path or reason. The scan checks names, types and access without hashing file contents, downloading Drive media, creating a sync baseline or changing either folder. Starting a scan clears the current Compare preview, including unchecked rows and unsaved conflict choices. Run **Compare** again before syncing. Reading file contents can reveal additional problems.

When Compare finds an isolated issue, choose **Review Skipped…** to see the details. FylSync protects the affected path and its descendants on both sides, including previous sync history. Other files can still sync. Fix the issue or adjust your filters and compare again. An inaccessible root, a disconnected drive, an incomplete listing, damaged history or an unfinished staging file can stop the whole comparison.

Finder displays a slash within a Mac filename where the filesystem uses a colon. A folder shown as `Documents / Pro Tools` is one folder. FylSync preserves `Documents : Pro Tools` on disk and when uploading to Drive. In filter patterns use the colon for this character and a slash between folders. Use `\\` to match one literal backslash. The picker handles escaping. A literal slash in a Google Drive title is ambiguous and appears in the report. Names are limited to 255 UTF-16 units per component, with a 128-level and 3,000 UTF-8 byte limit per relative path.

## Choosing what to sync

**Sync settings** applies to the selected pair on this Mac. Saving a change clears the previous comparison. New pairs start with two-way sync, no custom exclusions and protection for replaced and deleted files. Existing pairs keep their settings.

| Mode | Effect on included files |
| --- | --- |
| Two-way | Use the last agreed contents to identify changes and deletions on either side. Review conflicting edits. Recommended for taking turns on a project. |
| Update | Pick a direction. Copy new and differing files. Leave destination-only files in place. |
| Mirror | Pick a direction. Copy new and differing files and remove destination-only files. Check the source carefully, especially on the first run. |
| Custom | Set separate rules for left-only files, right-only files and differing files. Choose which side wins, ask each time or skip. Choosing an absent side removes the other copy. |

**Update and Mirror can replace a newer destination file.** Both use content differences. For collaboration, keep Two-way unless you deliberately want one side to prevail.

In **Sync settings → Filters**, click **Choose…** beside either list. Select one or more files or folders in the pair. For Google Drive pairs, pick from this Mac. For two local folders, **Pick from** switches between them. **Generate** controls how the selection matches on both sides.

- **Selected paths** matches a specific path such as `/Audio/Take 1.wav` or `/Audio/Drums/` relative to each folder.
- **Names anywhere** matches `Take 1.wav` or `Drums/` at any depth.
- **File extensions** turns a file such as `Take 1.wav` into `*.wav`.

Review or edit the added lines before choosing **Save Settings**. The picker escapes literal `*`, `?`, `[` and `]` with a backslash so names like `Mix [01].als` match literally.

Leave **Include on both sides** blank to consider all files, or list patterns such as `*.wav` and `/Sessions/**/Mix?.als` on separate lines. A file needs to match one include pattern and none of the exclusions. A folder pattern includes its descendants. Use up to 200 patterns in total. Files outside the filters keep their previous sync history. Review the comparison when widening a filter, since edits and deletions can become visible again.

Open **Built-in exclusions → View List** to see the names FylSync always skips on both sides. These rules cover system metadata and other sync tools’ working files. They apply at every folder level, take priority over includes and don’t count toward the 200-pattern limit. Existing copies stay in place. If a saved version now falls under a built-in exclusion, use **Show in Finder** in Version Vault to retrieve it. Unfinished FylSync transfers stop Compare for review.

FylSync also skips these Windows names at any depth, regardless of capitalization. The rules match whole names and protect the contents of matching folders.

- Recycle bins and volume data include `RECYCLER`, `RECYCLED`, `$RECYCLE.BIN` and `System Volume Information`.
- Thumbnail caches and folder settings include `Thumbs.db`, `ehthumbs.db` and `desktop.ini`.

### Windows AutoRun warnings

**Compare** inspects included files named `autorun.inf` on either side, even when they match by size and time or have saved checksums. FylSync reads up to 64 KiB per file, including a small media download for eligible Drive files. Compatibility Scan checks metadata only. Files excluded by filters don’t receive this check.

FylSync flags nonempty `open`, `shellexecute` and `shell\verb\command` entries, skips files over the limit and warns when it detects binary control characters. Icon and label settings alone don’t trigger the warning. FylSync never runs the commands or follows their targets. **Review Skipped** shows the reason and which side raised the warning. Both sides of the flagged path and their history stay unchanged. Other files, including referenced programs outside excluded folders, can still appear in the sync plan.

Legitimate installers can use these commands. This limited check can miss threats and doesn’t remove or quarantine anything. If the warning is unexpected, pause the sync and scan the affected drive with current antivirus software before using it on Windows.

### Additional filters

Under **Exclude on both sides**, turn on the optional presets for `*.asd` and `Backup/`. A local backup folder excluded on one Mac will not reach the other through this pair. Set matching exclusions on both Macs. Add one pattern per line. Matching ignores case. A single name matches anywhere. A trailing slash limits a rule to folders. Paths containing multiple components and patterns beginning with a slash start at the pair root. Use `*` within a name, `?` for one character and `**` for zero or more folder levels. For example, `/Bounces/` skips the top-level Bounces folder and `Samples/**/*.tmp` skips temporary files throughout Samples. Files already on either side stay in place. Removing a rule makes those files visible again, with any earlier shared history still in effect.

The checkboxes in the comparison affect only this review. **All** includes every difference, **None** clears the selection and **Only results** replaces it with the visible rows. Unchecked differences keep their previous history. A detected move uses a single checkbox for both paths.

### Choose how to resolve conflicts

Set **Sync Settings → Sync rules → Default conflict action** for each pair. For a Drive pair, choose **Keep both**, **Use This Mac** or **Use Google Drive**. Local pairs offer the left or right folder. The preference applies to two-way conflicts and custom rules set to Ask. Existing pairs start with Keep both. A missing copy always defaults to restoring the surviving file.

Conflicts stay flagged in Compare. Use the menu on a row to override the suggested choice. For several files, choose **Resolve conflicts** above the list. With a filter or search active, choose **Current results** or **All checked** to include hidden conflicts. Unchecked files stay untouched.

Choose an action for different versions and, separately, whether to restore or delete files found on just one side. **Leave as is** preserves each current choice. Check the filenames, then choose **Update Preview**. Use the undo arrow beside Resolve conflicts to undo the last batch before changing another choice. Sync still requires your review. These overrides expire with the comparison.

## What happens to changes in Two-way mode

- An unchanged file transfers no content between endpoints when the checksum is available. The selected comparison method determines which files FylSync reads.
- A change on one side copies to the other. A one-sided deletion after an agreed version will propose removing the other copy. With protection enabled, FylSync saves the previous contents when it deletes a file. Drive removals use Trash and can require the owner.
- If two versions differ from the last agreement, **Keep both** saves the right version as a sibling on both sides. The left version keeps the original filename. When one side was deleted and the other edited, this choice restores the surviving file. Choosing a missing side instead propagates its deletion.
- A unique, unchanged file can appear as a move or rename after the first agreed version. FylSync checks the content hash on both sides and the recorded Drive file ID where applicable. It renames on disk or updates Drive metadata, keeping the same Drive ID. Duplicate content, edits or uncertain identity can leave separate creation and deletion rows or require review. FylSync installs new files before replacing existing files and processes deletions last. Empty folders are not copied or removed.
- The app transfers ordinary file contents only. It does not replicate ownership, permissions, tags, filesystem metadata or executable bits between endpoints. Original local files are captured using an APFS clone or a full filesystem copy where supported. A destination is a new user-private file. Do not use this build for system folders, applications, library bundles, live databases, executables, cloud placeholders or folders requiring preservation of Mac metadata.
- FylSync reports and skips symlinks, hard-linked files, resource forks, special files, ambiguous case or normalization, nested volumes and invalid paths. It skips Finder metadata, AppleDouble files, _gsdata_, .ffs_db, .ffs_lock and .ffs_tmp. Review Core/Endpoint.swift for exact patterns. Other hidden files can be shared. Prefer dedicated project folders when possible. Keep OAuth client files and secrets elsewhere.

## Large files and interrupted transfers

FylSync checks local files while listing Google Drive, then waits for both checks to finish. FylSync reuses network connections within each Google Drive operation. Up to four files can download together into recovery, and FylSync can upload or install up to four independent new files at once. Folder creation on Drive, moves, replacements, conflict decisions and deletions remain ordered. A failure stops new work and can leave some files already transferred. Review both sides again before retrying.

FylSync streams large files in pieces. Leave room for the destination files, staged data, recovery copies and the transfer cache. Even with the vault off, a first sync may temporarily stage the entire project. Full history retains those copies.

**To retry, stay on the same Mac and use the same saved pair.** Check both folders and the version vault first. Choose **Compare**, review the entire proposal, then choose **Sync** and confirm. If the latest comparison finds matching files and asks you to **Save comparison**, check for missing files before accepting. FylSync never continues a cancelled transfer in the background.

- Drive uploads larger than 5 MB and large downloads use 8 MiB chunks, with a shorter final chunk when needed. FylSync can reuse eligible partial transfers on a reviewed retry. Smaller one-request transfers restart. A change to either file or an invalid upload session can prevent resumption.
- Each attempt repeats local staging and verification. Local folder transfers restart. If Drive omits a checksum, FylSync may need to download the file again during comparison.
- Each Drive pair has a local transfer cache under `~/Library/Application Support/FylSync/Transfers/`. It can contain partial file contents and sensitive Drive upload session URLs. **Keep it private.** Never share it in logs, support bundles or project folders. Use the version vault for recovery. Abandoned transfers can leave data in this cache. FylSync also uses one private temporary file per outgoing media block, which can remain in the Mac’s temporary folder after an abrupt exit.

### Reading transfer progress

The progress panel shows how many files are transferring together and follows one file at a time. Transferred bytes and average speed cover all active transfers together. The time estimate uses that average and can change significantly as FylSync moves between small and large files. File position includes a reusable prefix. This run’s bytes and speed exclude it. Drive totals can include downloading an original for recovery as well as sending its replacement. Local pairs count destination writes. Scanning, hashing, final verification, metadata-only moves and protocol overhead can take additional time. A progress bar reaching the end of the bytes does not mean verification is finished.

## Recovery

Choose a mode for each pair on this Mac when creating it or under **Sync settings → Version vault**.

| Mode | What stays after a verified sync |
| --- | --- |
| **Off** | No new recovery copies. Existing history stays available and automatic cleanup of older versions pauses. Keep an independent backup. |
| **Protect destructive changes** | Previous contents of files FylSync replaced or deleted. New files and simple renames use temporary space only. This is the default for new pairs. |
| **Full history** | Originals involved in the selected changes, including new files and renames. Pairs saved before 0.7.1 retain this behavior and their previous limits. |

All modes stage originals before changes. FylSync releases temporary copies only after verifying the sync and saving its history. A stopped or interrupted sync can leave recovery files for manual inspection. **Off** still needs temporary disk space.

**Location.** By default the vault is under `~/Library/Application Support/FylSync/Recovery/`. Choose a dedicated private folder outside your synced folders to keep copies under `FylSync Vault/` there instead. Keep the disk connected, even with history off. FylSync checks the chosen folder’s identity. If you change locations, previous copies stay where they are. Select the previous folder again to browse them. Partial Drive downloads use the selected staging disk. Upload session credentials stay in the local transfer cache.

**Space and limits.** The disk estimate includes interrupted runs and journals. APFS clones can share blocks. The verified size counts the contents of saved files. Set any combination of verified runs (1–1,000), age (1–36,500 days) and size in decimal GB. Leave fields blank for unlimited. Each run is one set of versions. After a successful sync, FylSync moves whole verified runs over the limits to Trash, oldest first. Even the latest run can go to Trash if it alone exceeds the size limit. This policy covers verified contents at the current location. Temporary space, transfer caches and unverified copies can exceed the limit.

**Clear Vault** in **Show Version Vault** moves all verified runs for this pair at the selected location to Trash after confirmation, including results hidden by search or filters. FylSync rechecks each run before moving it. Modified, unrecognized and interrupted runs stay available for inspection in Finder. Your working folders and comparison history stay intact. Review Trash before emptying it to reclaim space.

### Restore a file

1. Close the file in its editor. On the Mac that kept the recovery copy, select the folder pair and open **Sync → Show Version Vault** or click the archive box in the toolbar. Each Mac keeps its own vault.
2. Search for a filename or folder. **Deleted only** shows copies saved when FylSync removed a file during sync. A file you deleted yourself may have its deletion copy on the other Mac. You can also search earlier versions with the filter off.
3. Choose the version by date, size and source. Click **Restore…** and check the full destination. FylSync restores one file to this Mac’s working folder (the left folder for a local pair), even for versions saved from Drive.
4. Click **Restore** to recreate a missing file. If the name is taken, **Restore a Copy** creates a sibling such as `Take (Restored).wav`. The existing file and the vault copy stay intact. If a new file appears at the proposed location during recovery, review the destination again.
5. Check the result locally. Choose **Compare** to see what your current rules would do, then **Sync** only if you want those changes. Restore alone leaves Drive, the other folder and the last sync baseline unchanged.

The browser lists versions from completed runs with intact records. FylSync checks the selected file’s contents during restore. **Show in Finder** also lets you inspect older or interrupted runs that lack verification records. Never edit files inside the vault.

### Inspect a run manually

The default per-pair vault is under `~/Library/Application Support/FylSync/Recovery/`. Each run has a folder with a time and unique identifier. **Local** and **Remote** contain the files as they existed before that run, under their original relative paths. Remote always means the right side, even for two local folders. Review.json records the intended operations and the run status. A checkpoint counts confirmed operations. Parallel tasks can finish in a different order. A stopped run can include zero-based confirmedIndices identifying the completed steps. Other writes may also have reached the destination.

If a run fails, is cancelled or loses power, **stop both clients**. Some operations can already have succeeded. Copy the relevant vault folder and both working folders to an independent safe location. Inspect the file versions and compare their contents. Restore the desired file by copying it out under a new name, then compare and review both folders again. Never remove an unexpected hidden .fylsync-tmp- file before inspecting it. It can contain the displaced original. Finder’s Command-Shift-Period shows hidden files. Move that item outside the pair for inspection before rescanning.

A pending record is written before the first change to either folder. A download interrupted during recovery staging can resume without a pending record. After interruption, FylSync asks you to check both folders and the previous vault before continuing. If an affected file changed again and the two sides differ, FylSync proposes a conflict. If both sides match, review the contents and choose **Save comparison**. The pending record is retired only after final verification and a new baseline. Never discard a pending record to bypass this check.

One run is not an atomic transaction across all files. There is no automatic batch rollback. A process still writing through an open file handle, a simultaneous cloud edit, hardware failure, or loss of visibility in Drive can defeat checks. A local version vault does not protect against loss of the Mac. Keep an independent backup.

## Source and tests

Run `Scripts/release.sh` in a Git checkout to prepare a disk image, source archive and SHA256SUMS from the committed tree. Run the large checks first. Publish the three files together in a GitHub release tagged with the matching version, such as `v0.9.8`. The update checker requires a stable release with a matching versioned DMG.

Run `FYLSYNC_TEST_KEYCHAIN=1 Tests/drive-roundtrip.sh` to also exercise migration and removal with disposable credentials in a randomly named Keychain service. Regular tests skip this step.

GitHub Pages publishes the website from the `docs/` folder on `main`. Keep the homepage, privacy policy and terms URLs in Google Auth Platform in sync with these pages.

The included FylSync-Source.zip contains the entire adapted project, original upstream archive, licenses and tests. On a Mac with a current Xcode installation and command-line tools, extract it, enter the FylSync folder in Terminal and run the following commands. This build was checked with Apple Swift 6.2.4 in Swift 5 language mode and Apple Clang 17. No package downloads are needed.

```sh
./Scripts/build.sh
.build/FylSync.app/Contents/MacOS/FylSync --self-test
./Scripts/check.sh
./Scripts/package.sh
```

Use `FYLSYNC_SCALE_OFF=1 Scripts/test-scale.sh --large` to verify large transfers and cleanup with the vault off. Run `App/Tests/test-model.sh` for controller tests using disposable files and separate processes holding read, write, directory and event-only handles. Run `Tests/Parallel/check.sh` to exercise parallel Drive uploads and downloads with synthetic data, forced rate limiting, cancellation and corrupted media. Run `App/Tests/test-folders.sh` for the isolated Drive folder browser and migration tests. Run `App/Tests/test-layout.sh` to render sample screens in both themes. The offline checks create and detach a disposable APFS disk image and start a private loopback HTTP fixture using Python 3 from the developer tools. The optional `./Scripts/check.sh --large` generates 2,200 synthetic files totaling 13.52 GB, including one file over 4 GiB. It checks both the destination and recovery contents, then changes one file and checks the comparison. It requires at least 42 GiB free on the test volume. For a focused restore check, run `Tests/test-restore.sh --large`. This interrupts a local restore at 256 MiB and verifies a fresh retry by SHA-256. The large suite also runs interrupted uploads and downloads on a 1 GiB file against a local HTTP server. For a 4 GiB network fixture and restarts at 3 GiB, run `FYLSYNC_WIDE_TRANSFER=1 Tests/Streaming/check.sh` with at least 80 GiB free. The test runner cleans up its temporary directories. The scripted offline suites use no Google accounts. The interactive diagnostics do make real changes when you approve them. The checks include C++ sanitizers, two client histories, filesystem failures, a deliberately damaged backup, cancellation, lost API replies and UI controller behavior.

The optional `./Scripts/check-discovery.sh` reads Google’s public Drive API schema over HTTPS with no key, login or file requests. It validates the method, field and upload path definitions. It cannot validate OAuth or write permissions.

The native SwiftUI application uses a C interface to an adapted FreeFileSync 14.14 C++ core. See [engine provenance](Engine/README.md) for the exact upstream routines. The Swift layer handles job state, disk and cloud I/O, recovery copies and final verification. The independent baseline format cannot import .ffs_db or GoodSync history. This release supports manual Two-way, Mirror, Update and Custom sync. It does not include all FreeFileSync features. See NOTICE.md and COPYING for the license and warranty disclaimer.
