// *****************************************************************************
// * This file is part of the FreeFileSync project. It is distributed under    *
// * GNU General Public License: https://www.gnu.org/licenses/gpl-3.0          *
// * Copyright (C) Zenju (zenju AT freefilesync DOT org) - All Rights Reserved *
// *****************************************************************************
// FylSync 2026-12-24. Synchronous single-item execution over verified endpoint
// callbacks. Upstream synchronization.cpp ranges are pinned in extract.sh.
// SPDX-License-Identifier: GPL-3.0-only

namespace execution {
#include "effective.inc"

// The caller has resolved conflicts and pinned source and target snapshots.
// Model presence alone here. For two existing sides, the reviewed operation
// is a content replacement. There is no implicit delete or rename fallback.
struct FileSystemObject
{
    bool left, right;
    SyncDirection syncDir_;
    static constexpr bool selectedForSync_ = true;
    static constexpr std::string_view syncDirectionConflict_ = {};

    template<SelectSide side> bool isEmpty() const { return !selectParam<side>(left, right); }
    template<SelectSide side> void removeItem() { selectParam<side>(left, right) = false; }
    template<SelectSide side> void setSyncedTo() { selectParam<side>(left, right) = true; }
    bool hasEquivalentItemNames() const { return true; }
    FileContentCategory getContentCategory() const { return FileContentCategory::different; }
    SyncOperation getSyncOperation() const;
};
using FilePair = FileSystemObject;
#include "Isolated.inc"
#include "get-operation.inc"

struct CallbackFailure {};

class FolderPairSyncer
{
public:
    FolderPairSyncer(bool toLeft, bool hasSource, bool hasPrior, void* context, FylSyncOperationCallback apply) :
        toLeft_(toLeft), hasSource_(hasSource), hasPrior_(hasPrior), context_(context), apply_(apply) {}

    void run()
    {
        FilePair file{
            toLeft_ ? hasPrior_ : hasSource_,
            toLeft_ ? hasSource_ : hasPrior_,
            toLeft_ ? SyncDirection::left : SyncDirection::right
        };
        synchronizeFile(file);
        if (!called_ || file.left != hasSource_ || file.right != hasSource_)
            throw std::logic_error("Incomplete sync operation");
    }

private:
    const bool toLeft_, hasSource_, hasPrior_;
    void* const context_;
    const FylSyncOperationCallback apply_;
    bool called_ = false;

    void dispatch(SelectSide target, FylSyncOperation operation)
    {
        const bool toLeft = target == SelectSide::left;
        const auto expected = hasSource_ ? (hasPrior_ ? FYLSYNC_OVERWRITE : FYLSYNC_CREATE) : FYLSYNC_REMOVE;
        if (called_ || toLeft != toLeft_ || expected != operation || (!hasSource_ && !hasPrior_))
            throw std::logic_error("Unreviewed operation");
        called_ = true;
        if (apply_(context_, toLeft, operation) != 0) throw CallbackFailure{};
    }

    template<SelectSide source, SelectSide target>
    void copyFileWithCallback(FilePair& file, bool overwrite)
    {
        static_assert(source != target);
        if (file.isEmpty<source>() || file.isEmpty<target>() == overwrite)
            throw std::logic_error("Unexpected copy state");
        dispatch(target, overwrite ? FYLSYNC_OVERWRITE : FYLSYNC_CREATE);
        file.setSyncedTo<target>();
    }

#include "sync-declarations.inc"
};

// Upstream code obtains getSyncOperation(), selects the target side via
// getEffectiveSyncDir(), and enters the corresponding synchronizeFileInt
// branch. FylSync binds file paths, preconditions and I/O inside the callback.
// The call stack owns all state, so no worker-thread lock is required.
#include "create.inc"
            copyFileWithCallback<sideSrc, sideTrg>(file, false);
#include "remove.inc"
            if (!file.isEmpty<sideSrc>() || file.isEmpty<sideTrg>())
                throw std::logic_error("Unexpected delete state");
            dispatch(sideTrg, FYLSYNC_REMOVE);
#include "replace.inc"
            // FylSync replaces the destination atomically or conditionally.
            // Never pass an onDeleteTargetFile hook to the overwrite path.
            copyFileWithCallback<sideSrc, sideTrg>(file, true);
#include "finish.inc"
        default:
            throw std::logic_error("Unsupported operation");
    }
}
} // namespace execution
