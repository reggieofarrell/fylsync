# Testing Drive transfers and moves

Run `Tests/Live/check.sh` from the source directory. This command uses synthetic files, a temporary local history and an in-memory Drive service. It never signs in or connects to Google.

The suite verifies that an interrupted upload and download report only the additional bytes on resume. It exercises the transfer diagnostic with one or two simulated identities, including rejection of a stale final upload block, corrupt bytes, invalid acknowledgments and an unexpected edit before cleanup. It also checks folder exclusions, changing parents with and without a rename, metadata-only operation, duplicate titles, insufficient permissions and failed preconditions.

## What the optional signed-in transfer check does

The app’s separately authorized transfer check uses a new empty Drive folder outside any project. One random filename begins with `FylSync transfer` and ends in `.bin`. The initial synthetic file is 8 MiB plus 773 bytes. The client interrupts an upload and download, restarts each from the saved position, and compares the full payload.

A second client makes a small competing edit between the first client’s final preflight and last upload block. The check requires HTTP 412, verifies the competing bytes, renames the test file to `FylSync verified` with the same random ID and extension, then moves that file to Trash. The check uses the signed-in identity for both clients unless a second authorized client is provided. The live folder test covers a same-parent rename. The mock suite also exercises moving between folders.

On any unexpected result, the check stops. Inspect both the dedicated folder and Trash for either test name. Passing a mock run does not establish how a real account will handle stale requests.
