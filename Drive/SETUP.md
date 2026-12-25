# Connecting FylSync to Google Drive

FylSync uses the Google Drive API directly. Each collaborator needs a Google account with edit access to the same dedicated project folder. Each Mac signs in independently. Keep the working copy outside folders already managed by Drive for desktop, iCloud or another sync tool.

**Version 0.3.0 completed a small shared-folder handoff on two Macs using separate accounts.** Permissions can differ for files created by another account. Back up both copies before the first sync. First try a disposable two-file project. Close the affected files and agree that only one person will edit or sync at a time. A Drive folder has no exclusive writer lock.

## Sign in on a configured Mac

Open **Google Drive** in the sidebar. If you see **Sign in with Google**, click it and choose your invited account in the browser. Check the app and account before granting full access to Google Drive. Return to FylSync to verify the account, then skip to step 6 below. If the app is in Testing, only listed testers can connect. Google can show an unverified-app warning. Stop if the project or permissions are unexpected.

**Reconnect** starts a new browser sign-in with the client saved in Keychain. No JSON selection is required. FylSync compares the Google account ID with the ID captured at sign-in. Choosing another account leaves the saved connection in place. Credentials from older versions lack that ID, so double-check the account on the first reconnect. To switch clients or accounts, disconnect first. Review the saved folder pairs before syncing again.

## Create a desktop OAuth client

1. In the [Google Cloud console](https://console.cloud.google.com/), create or select a project. Enable the [Google Drive API](https://console.cloud.google.com/apis/library/drive.googleapis.com).
2. Open [Google Auth Platform](https://console.cloud.google.com/auth/overview). Configure branding, support email and audience. For a personal test with two ordinary Google accounts, select **External** and add both accounts under **Audience → Test users** if using the same project.
3. Under **Data Access**, add the restricted scope `https://www.googleapis.com/auth/drive`. This gives the app permission to view and manage **all** accessible Drive files. Browsing reads folder metadata across your accessible Drive. New Folder creates a folder in the location that you confirm. Sync transfers are scoped to the selected project. The grant itself is account-wide. The narrower `drive.file` scope does not cover arbitrary existing files beneath a pasted folder link. Review [Google’s scope descriptions](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) before consenting. If this access is unsuitable, use a dedicated account or FylSync’s folder-to-folder mode.
4. Under **Clients**, create an OAuth client with application type **Desktop app** and download its JSON. Use a separate desktop client per Mac if preferred. Keep the JSON private, outside both sync folders. Do not use a service account or web client.
5. On each Mac, open FylSync’s Google Drive connection dialog and click **Choose Desktop JSON…** and select that Mac’s JSON. Choose the intended account in the system browser. Check the project name and permissions before granting access. Return to FylSync to see the result. The local callback waits five minutes.
6. In **New Folder Pair**, click **Choose…** under Google Drive and browse to the project in **My Drive**, **Shared with me** or **Starred**. Search by name and press Return, or use **Paste folder link…** with a URL including any resource key or a folder ID. Verify the resolved name. Choose a real project folder inside Drive. Share it directly with both accounts. A saved link can contain a resource key, so keep FylSync’s local settings private.

Google can issue refresh tokens lasting only **seven days** while an External project remains in Testing. Reconnect when needed. Workspace policies may block access. Check [Google’s OAuth guidance](https://developers.google.com/identity/protocols/oauth2#expiration) and its requirements before distributing a client.

The native picker uses the existing Drive API connection. It needs no separate Picker API or browser sign-in. **New Folder** writes to Drive when you confirm creation, even if you cancel pair setup afterward. If the response is interrupted, refresh and check Drive before retrying.

## What stays on this Mac

FylSync keeps a small per-pair file containing the Drive folder ID and last known name beside the local library. No additional credentials are stored there. Selecting a saved Drive pair refreshes its name in the background. Removing the pair clears its name cache. Renaming the Drive folder leaves your custom pair label unchanged. If Drive cannot verify the saved folder, check the account and permissions, then retry or compare again. A different folder with the same name is never substituted.

The app opens Google in the system browser, uses PKCE and a random state, then receives the authorization code on a temporary 127.0.0.1 port. Client credentials, refresh token, Drive account ID and available profile details are kept together in a non-synchronizing Keychain item. FylSync reads the name and email through Drive. If Google provides an eligible profile image, the app fetches a thumbnail from lh3.googleusercontent.com without a bearer token. The account panel can fall back to a generic icon or label. Access tokens are held in memory. See [Google’s desktop OAuth flow](https://developers.google.com/identity/protocols/oauth2/native-app).

Each saved pair can also have a transfer cache inside `~/Library/Application Support/FylSync/Transfers/`. It can contain partial file data and sensitive upload session URLs. Keep those URLs and the entire cache private. Exclude them from project shares, screenshots, logs and support bundles.

Disconnect removes the local Keychain item. It does not revoke the Google grant, remove your original JSON, erase project files or remove local recovery copies. To revoke access, review [Google Account connections](https://myaccount.google.com/connections). Switching users changes the identity of the pair.

## Configure a Mac or a private test build

Standard builds contain no OAuth client. To show **Sign in with Google** on one Mac, put the downloaded Desktop app JSON in `~/Library/Application Support/FylSync/Configuration/GoogleDesktop.json` with owner-only access. This file takes precedence over any packaged client. Disconnect removes the Keychain sign-in and leaves this configuration available for next time.

For invited testers, the project owner can explicitly build a separate private disk image with `./Scripts/package.sh --private-client "/absolute/path/to/desktop.json"`. The default private output is `.build/private/FylSync.dmg`. The builder copies just the desktop client ID and client secret into the app. Anyone with the app can extract both. Keep that build private. Each tester still needs their own Google sign-in and consent. Never include a token, user account grant or service account key. Keep client files outside the source tree. The ordinary `./Scripts/package.sh` command always produces a client-free build.

## Optional live connection tests

Create a **new empty folder for each test** in My Drive outside any project. Choose **Google Drive → Test connection…** in FylSync, select a test, paste that folder’s link or ID and click **Review Test…**. Verify the displayed folder name before confirming. Each test makes real changes and can use network and storage quota. Keep the folder untouched until the check finishes. Even previously trashed entries can make a folder ineligible.

- **Basic connection** creates a tiny text file, verifies its download and updates it. Both an obsolete update and an obsolete Trash request must return HTTP 412.
- **Resume & rename** creates an 8 MiB + 773 byte binary file. FylSync interrupts the upload after Drive acknowledges the first block, checks the server offset and sends the tail. It interrupts a download, resumes from the saved block and compares every byte. A second client then saves an edit between the first client’s final check and the last upload block. FylSync requires Drive to reject that outdated block with HTTP 412. It checks the winning edit, renames the file and verifies the new name, ID and contents.
- By default both clients use the connected test account. The optional **Second account** setting opens a separate browser sign-in with full Drive permission for that test only. Use a distinct authorized tester with edit access to the same empty folder. Its temporary access token stays in memory. The primary Keychain entry does not change. Do not share passwords, tokens or credential files.

FylSync checks that the folder is empty and tracks the exact generated file ID. On success it moves only that verified file to Drive Trash. If a check fails or you cancel, inspect the folder and Trash for the unique name FylSync reports. Automatic cleanup stops after a failure to protect any intervening changes. Stop using that connection for sync if it accepts an outdated request. These checks do not test access to any other folder or guarantee every possible race is covered.

## First sync and recovery

- Create a small file locally, compare and review the proposed upload. Apply, then compare on the other Mac. Download it, edit it there and repeat in reverse. Recompare on both Macs. Test a conflicting edit and an owner-authorized deletion on the disposable copy before trusting important material.
- FylSync scans downloadable binary files and uses SHA-256. When Drive omits its checksum, FylSync may download the file again during each comparison to compute it. Empty directories are not replicated or removed. Unsupported Google-native files, shortcuts, inaccessible folders, duplicate names and case collisions can stop a scan.
- Check every proposed deletion. FylSync records Drive file IDs in its local history. Before deleting a local copy, it checks the original ID again. The metadata must confirm that the same file with the previous SHA-256 is in Trash or visible elsewhere within this project. FylSync stops on lost access, a missing ID, a move outside the project, an unverified checksum or a replacement at the old path. If the owner’s Trash is invisible to the second account, that Mac may need the owner to restore the file and sharing before it can continue. A file can be moved to Trash only if Drive grants that permission. FylSync never calls permanent deletion.
- Updates request a new revision and send the reviewed file's strong ETag in `If-Match`. Missing tags and rejected preconditions stop the operation. The [Drive v2 schema](https://developers.google.com/workspace/drive/api/reference/rest/v2/files) describes ETags. The [update reference](https://developers.google.com/workspace/drive/api/reference/rest/v2/files/update) does not guarantee atomic conditional writes across every upload route. On the test account, Drive rejected a stale update, a stale Trash request and a stale final resumable block. Avoid overlapping work.
- Drive permits two items with the same name. A simultaneous creation may leave both in Drive. Stop and inspect them before renaming or moving either. No hidden lock or metadata files are placed in the shared project.

## Resuming a large transfer

FylSync sends Drive uploads larger than 5 MB in 8 MiB chunks. Large downloads use 8 MiB ranges. The last piece can be smaller. Single-request transfers, including uploads up to and including 5 MB, restart from the beginning.

1. After cancellation, a lost response or a quota error, stop work on both Macs. Inspect the two copies and the version vault. Drive may already have accepted an operation even if FylSync never received a reply.
2. Restore connectivity and resolve any account or storage issue. On the same Mac, open the same saved pair and choose **Compare**. Review all changes, including any newly reported conflicts.
3. Choose **Sync** and confirm to retry. FylSync can reuse a matching transfer if its cached state is still valid. A changed file or expired upload session can prevent resumption. If both folders now match, check that nothing is missing before choosing **Save comparison** when prompted.
4. Wait for verification and compare again. Only then hand off to the other Mac.

FylSync never resumes a stopped transfer in the background. A retry repeats local staging and verification. Allow space for recovery copies, the transfer cache, and temporary and destination files. **Write size** in the confirmation sheet shows new and replacement file contents. It does not predict free space or network usage.

FylSync rechecks both sides before sending the final upload chunk. A metadata version can advance while Drive indexes an upload. FylSync checks the binary revision ID, SHA-256, size, location and identity before accepting a later metadata version on read-back. Downloads verify exact ranges, the full-file digest and the reviewed version before publishing a file. Drive rejected a metadata ETag on a media read in testing, so media ranges use these checks instead. Do not work simultaneously. See Google’s [upload protocol](https://developers.google.com/workspace/drive/api/guides/manage-uploads) and [partial downloads](https://developers.google.com/workspace/drive/api/guides/manage-downloads).

## Recover a file on one Mac

Set **Sync settings → Version vault** separately on each Mac. New pairs save the contents of replaced or deleted files. **Full history** also retains sources, including the initial transfer. With **Off**, successful syncs leave no new recovery copies. All modes need temporary space and can preserve interrupted runs. A custom vault folder also holds partial downloads. Keep that disk private and connected. Changing locations leaves earlier copies in place.

Each Mac keeps its own recovery copies. Select the pair and open **Sync → Show Version Vault** on the Mac that saved the version. Select a file, click **Restore…**, check the local path and confirm. If the file already exists FylSync offers a new name. No Drive access is needed for this step. To share the result, review the next **Compare** and **Sync**. The other Mac can then compare and sync to receive it.

## Live test results for 0.3.0

A manual handoff with synthetic files covered download, a return edit, a rename, conflict handling with Keep both, deletion and manual recovery. Both Macs reached matching tracked files. This was before the in-app Restore button was added.

The two diagnostics passed using disposable data. A separate development run interrupted a 536,871,685-byte upload and download at 268,435,456 bytes in each direction. Both resumed at that position and the downloaded bytes matched the original. A metadata-only rename and Trash operation followed. The interruptions were deliberate stops in the client. Physical network failures and different account permissions can behave differently.

## Offline verification

From the source directory, run `Tests/drive-roundtrip.sh`. The script compiles the mock transport tests and a second executable with the real C++ planner, disk adapter, Drive adapter and sync sessions. It creates and cleans a dedicated temporary test directory. Both clients use synthetic files and independent local histories. The HTTP fixture supplies identity, file metadata, checksums, paging, upload and Trash responses. Tests include stale previews, permission loss immediately before deletion, missing listing entries, verified in-project renames, conflict copies, HTTP 412 and a lost response after commit.

`Tests/Streaming/check.sh` additionally runs real HTTP requests against a local test server, using the app’s networking code. It interrupts uploads and downloads, then starts a fresh client to verify the resumed ranges and resulting bytes.

These tests do not exercise live OAuth, Keychain prompts, external transfers, server indexing delays, quotas or Google’s enforcement of request headers. The mock follows the expected API shape. It cannot establish exactly how a real account will respond.
