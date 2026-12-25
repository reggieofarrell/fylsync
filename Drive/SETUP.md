# Connecting FylSync to Google Drive

FylSync uses the Google Drive API directly. Each collaborator needs a Google account with edit access to the same dedicated project folder. Each Mac signs in independently. Keep the working copy outside folders already managed by Drive for desktop, iCloud or another sync tool.

**Version 0.3.0 completed a small shared-folder handoff on two Macs using separate accounts.** Permissions can differ for files created by another account. Back up both copies before the first sync. First try a disposable two-file project. Close the affected files and agree that only one person will edit or sync at a time. A Drive folder has no exclusive writer lock.

## Connect with Google Personal mode

Open **Google Drive** in the sidebar. The standard installer includes no Google client. Each person creates a client for their own Google account. Share your project folder with collaborators and keep the JSON private.

1. **Create.** Choose **Open Personal mode**. In [Google Cloud](https://console.cloud.google.com/auth/overview/personal), check which Google account is active. Create a new project or select an existing Personal mode project. Choose **Desktop app**, optionally name it **FylSync**, and leave the AI agent option unchecked. Review Google’s policy. If you agree, accept it and choose **Continue**. Select **Download JSON** before closing the dialog. If you miss the download, create a new Desktop app client.
2. **Import.** Return to FylSync and choose **I have the JSON → Choose Desktop JSON…**. Select the file you downloaded. FylSync checks it locally and keeps the selected client in memory for review. Keep the file outside both sync folders. Web and service account credentials are unsupported.
3. **Enable Drive.** Click **Open Google Drive API**. Confirm the project and Google account in the browser, selecting the project manually if the file has no usable project ID. Click **Enable** if needed. If you see **Manage** or **API enabled**, return to FylSync and choose **I’ve enabled Drive**.
4. **Sign in.** Click **Sign in with Google**. Use the account that created the Personal mode client. Review the requested access to **all files in your Drive**. If you consent, complete authorization and return to FylSync. The app checks Drive access before saving the sign-in in Keychain. If access fails, use **Back** to check the API settings. A newly enabled API can take a few minutes to become available.

[Google’s Personal mode guide](https://support.google.com/cloud/answer/15544987) explains the single-account restriction. Existing External projects cannot be converted to Personal mode. Personal mode does not use an External project’s tester list or seven-day testing authorization. Your organization may limit Drive access. The JSON alone cannot establish the project’s audience or whether the Drive API is enabled.

## Existing connections and Desktop clients

If you already have a Desktop app JSON, skip creation with **I have the JSON**. If your Mac already has a configured client, use **Sign in with Google** directly or choose **Set up a personal connection…** to use the wizard. A working connection needs no changes. To switch clients, disconnect the current account first. Verify the new account has access to the folders you intend to sync.

**Reconnect** starts a browser sign-in with the client saved in Keychain. FylSync compares the Google account ID with the ID captured at sign-in. Choosing another account leaves the saved connection in place. For older credentials without an ID, double-check the account on the first reconnect.

## Share a folder

Share a dedicated Drive folder with the other account as Editor. In **New Folder Pair**, click **Choose…** under **Google Drive folder** and browse to the project in **My Drive**, **Shared with me** or **Starred**. You can also use **Paste folder link…**. Verify the resolved name before saving.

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
- By default both clients use the connected test account. In Personal mode, leave **Second account** off because only the creator can authorize this client. The optional **Second account** setting opens a separate browser sign-in with full Drive permission for that test only. Use a distinct authorized tester with edit access to the same empty folder. Its temporary access token stays in memory. The primary Keychain entry does not change. Do not share passwords, tokens or credential files.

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
