// SPDX-License-Identifier: GPL-3.0-only
// FylSync 2026-12-24. Adaptation of FreeFileSync file_hierarchy.cpp.
// File-only specialization of the upstream visitor.
#include "operation.inc"
    const auto& file = fsObj;
    std::optional<SyncOperation> result;
    [&] {
#include "overwrite.inc"
    }();
    return result.value();
}
