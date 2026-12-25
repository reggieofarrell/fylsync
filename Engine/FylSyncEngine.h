// SPDX-License-Identifier: GPL-3.0-only
#ifndef FYLSYNC_ENGINE_H
#define FYLSYNC_ENGINE_H
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

enum FylSyncDecision {
    FYLSYNC_EQUAL = 0,
    FYLSYNC_COPY_LEFT_TO_RIGHT = 1,
    FYLSYNC_COPY_RIGHT_TO_LEFT = 2,
    FYLSYNC_DELETE_LEFT = 3,
    FYLSYNC_DELETE_RIGHT = 4,
    FYLSYNC_CONFLICT = 5,
    FYLSYNC_INVALID = 6
};

// Each input is a NUL-terminated 64-character SHA-256 hex digest or "" for
// confirmed absence. A missing/failed scan is NOT confirmed absence. The
// caller must validate path identity and snapshot completeness first.
int fylsync_decide(const char *baseline, const char *left, const char *right);

// Two caller-owned, readable regular files. Offsets remain unchanged.
// 1 = byte identical, 0 = different, -1 = failed or unstable. Require == 1.
int fylsync_compare_fds(int first, int second);

// Same result codes plus -2 if cancelled. Polls the synchronous callback
// before each read. No callback or context is retained.
typedef int (*FylSyncCancelled)(void *context);
int fylsync_compare_fds_cancelable(int first, int second, void *context, FylSyncCancelled cancelled);

// Packed rows in input order. Each row contains four NUL-terminated fields
// (relative path UTF-8, baseline, left, right). Returns 0 on complete success,
// 6 on error. Discard all output if the status is nonzero.
int fylsync_plan_tree(const unsigned char *input, size_t length, int *output, size_t count);

// Execute one reviewed, resolved operation. All flags must be 0 or 1.
// An absent source and a present prior explicitly request deletion.
// The synchronous callback receives a validated target and operation.
// It must return 0 on success. No callback or context is retained.
// Overall result: 0 success, 6 invalid request, 7 callback failure.
enum FylSyncOperation {
    FYLSYNC_CREATE = 1,
    FYLSYNC_OVERWRITE = 2,
    FYLSYNC_REMOVE = 3
};
typedef int (*FylSyncOperationCallback)(void *context, int toLeft, int operation);
int fylsync_execute(int toLeft, int hasSource, int hasPrior,
                  void *context, FylSyncOperationCallback callback);

#ifdef __cplusplus
}
#endif
#endif
