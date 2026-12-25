// *****************************************************************************
// * This file is part of the FreeFileSync project. It is distributed under    *
// * GNU General Public License: https://www.gnu.org/licenses/gpl-3.0          *
// * Copyright (C) Zenju (zenju AT freefilesync DOT org) - All Rights Reserved *
// *****************************************************************************
// Adapted for FylSync on macOS 2026-12-24. See extract.sh for original ranges.
// SPDX-License-Identifier: GPL-3.0-only

#include "FylSyncEngine.h"
#include <CoreFoundation/CoreFoundation.h>
#include <algorithm>
#include <list>
#include <map>
#include <span>
#include <vector>
#include <array>
#include <cassert>
#include <cerrno>
#include <cstring>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <string_view>
#include <sys/stat.h>
#include <unistd.h>

namespace {
#include "types.inc"

// Compatibility for contract diagnostics in verbatim upstream code.
namespace zen {
template<class T> T numberTo(int number) { return std::to_string(number); }
}
using zen::numberTo;

using Digest = std::optional<std::array<unsigned char, 32>>;

unsigned hexDigit(char c)
{
    if ('0' <= c && c <= '9') return c - '0';
    if ('a' <= c && c <= 'f') return c - 'a' + 10;
    if ('A' <= c && c <= 'F') return c - 'A' + 10;
    throw std::invalid_argument("Invalid SHA-256 digest");
}

Digest parseDigest(const char* s)
{
    if (!s) throw std::invalid_argument("Missing SHA-256 input");
    if (!*s) return std::nullopt;
    std::array<unsigned char, 32> value;
    for (auto& byte : value)
    {
        const unsigned hi = hexDigit(*s++);
        byte = (hi << 4) | hexDigit(*s++);
    }
    if (*s) throw std::invalid_argument("Overlong SHA-256 digest");
    return value;
}

// One regular file, pre-paired by an identical validated relative path.
// The port has no rename operation and never deletes a reserved suffix.
struct FilePair
{
    Digest left;
    Digest right;
    FileContentCategory contentCategory_ = FileContentCategory::unknown;
    SyncDirection syncDir = SyncDirection::none;
    std::string_view categoryDescr_ = {};
    std::string_view conflict = {};
    size_t row = 0;

    template<SelectSide side> bool isEmpty() const { return !selectParam<side>(left, right); }
    bool hasEquivalentItemNames() const { return true; }
    void setContentCategory(FileContentCategory);
    FileContentCategory getContentCategory() const;
    CompareFileResult getCategory() const;
    std::string_view getCategoryCustomDescription() const { return categoryDescr_; }
    void setSyncDir(SyncDirection dir) { syncDir = dir; conflict = {}; }
    void setSyncDirConflict(std::string_view why) { syncDir = SyncDirection::none; conflict = why; }
};
using FileSystemObject = FilePair;

#include "category.inc"

template<SelectSide side>
CudAction compareDbEntry(const FilePair& file, const Digest& dbFile)
{
    constexpr bool renamedOrMoved = false;
#include "change.inc"
    // Replace algorithm.cpp:236-241 (size and mtime) with digest equality.
    return selectParam<side>(file.left, file.right) == dbFile ?
           CudAction::noChange : CudAction::update;
}

class SetSyncDirViaChanges
{
public:
    void processFile(FilePair& file, const Digest& baseline) const
    {
#include "precheck.inc"
        const CudAction changeL = compareDbEntry<SelectSide::left >(file, baseline);
        const CudAction changeR = compareDbEntry<SelectSide::right>(file, baseline);
        setSyncDirForChange(file, changeL, changeR);
    }

private:
    const DirectionByChange dirs_ = getTwoWayDirSet();
    static constexpr std::string_view txtBothSidesChanged_ = "Both sides changed";
    static constexpr std::string_view txtNoSideChanged_ = "No side changed";
#include "direction.inc"
};

#include "Isolated.inc"
#include "Execution.inc"

void categorize(FilePair& file)
{
    const auto& left = file.left;
    const auto& right = file.right;
    if (left && right)
    {
        const bool haveSameContent = left == right;
#include "content.inc"
    }
}

int schedule(FilePair& file, const Digest& baseline)
{
    SetSyncDirViaChanges().processFile(file, baseline);
    switch (getIsolatedSyncOperation(file, true, file.syncDir, !file.conflict.empty()))
    {
        case SO_EQUAL: return FYLSYNC_EQUAL;
        case SO_CREATE_RIGHT:
        case SO_OVERWRITE_RIGHT: return FYLSYNC_COPY_LEFT_TO_RIGHT;
        case SO_CREATE_LEFT:
        case SO_OVERWRITE_LEFT: return FYLSYNC_COPY_RIGHT_TO_LEFT;
        case SO_DELETE_LEFT: return FYLSYNC_DELETE_LEFT;
        case SO_DELETE_RIGHT: return FYLSYNC_DELETE_RIGHT;
        case SO_UNRESOLVED_CONFLICT: return FYLSYNC_CONFLICT;
        default: return FYLSYNC_INVALID;
    }
}

// AFS::InputStream adapter. Use pread so the caller retains ownership of
// both descriptors and their current offsets. Reject any observed mutation.
struct ComparisonCancelled {};

class Stream
{
    void* context_;
    FylSyncCancelled cancelled_;
    int fd_;
    off_t offset_ = 0;
    struct stat initial_{};

    struct stat info() const
    {
        struct stat s{};
        if (::fstat(fd_, &s) || !S_ISREG(s.st_mode) || s.st_size < 0)
            throw std::runtime_error("Invalid regular file");
        return s;
    }
public:
    Stream(int fd, void* context, FylSyncCancelled cancelled) :
        context_(context), cancelled_(cancelled), fd_(fd), initial_(info()) {}
    size_t getBlockSize() const { return 256 * 1024; }
    size_t tryRead(std::byte* buffer, size_t count, std::nullptr_t)
    {
        if (cancelled_ && cancelled_(context_)) throw ComparisonCancelled{};
        ssize_t n;
        do { n = ::pread(fd_, buffer, count, offset_); } while (n < 0 && errno == EINTR);
        if (n < 0 || n > initial_.st_size - offset_ || (n == 0 && offset_ != initial_.st_size))
            throw std::runtime_error("Read failed or size changed");
        offset_ += n;
        return static_cast<size_t>(n);
    }
    void verify() const
    {
        const auto s = info();
        if (s.st_dev != initial_.st_dev || s.st_ino != initial_.st_ino || s.st_size != initial_.st_size ||
            s.st_mtimespec.tv_sec != initial_.st_mtimespec.tv_sec || s.st_mtimespec.tv_nsec != initial_.st_mtimespec.tv_nsec ||
            s.st_ctimespec.tv_sec != initial_.st_ctimespec.tv_sec || s.st_ctimespec.tv_nsec != initial_.st_ctimespec.tv_nsec)
            throw std::runtime_error("File changed during comparison");
    }
};

bool filesHaveSameContent(Stream* stream1, Stream* stream2)
{
    constexpr auto notifyIoDiv = nullptr;
#include "bytewise.inc"

#include "Tree.inc"

} // namespace

extern "C" int fylsync_decide(const char* baseline, const char* left, const char* right)
{
    try { FilePair file{parseDigest(left), parseDigest(right)}; categorize(file); return schedule(file, parseDigest(baseline)); }
    catch (...) { return FYLSYNC_INVALID; }
}

extern "C" int fylsync_compare_fds(int first, int second)
{
    return fylsync_compare_fds_cancelable(first, second, nullptr, nullptr);
}

extern "C" int fylsync_compare_fds_cancelable(int first, int second, void* context, FylSyncCancelled cancelled)
{
    try
    {
        Stream left(first, context, cancelled), right(second, context, cancelled);
        const bool same = filesHaveSameContent(&left, &right);
        left.verify();
        right.verify();
        return same ? 1 : 0;
    }
    catch (const ComparisonCancelled&) { return -2; }
    catch (...) { return -1; }
}

extern "C" int fylsync_plan_tree(const unsigned char* input, size_t length, int* output, size_t count)
{
    if (!count) return length ? FYLSYNC_INVALID : 0;
    if (!input || !output) return FYLSYNC_INVALID;
    try
    {
        compareTree({reinterpret_cast<const char*>(input), length}, output, count);
        return 0;
    }
    catch (...) { return FYLSYNC_INVALID; }
}

extern "C" int fylsync_execute(int toLeft, int hasSource, int hasPrior,
                             void* context, FylSyncOperationCallback callback)
{
    auto flag = [](int value) { return value == 0 || value == 1; };
    if (!flag(toLeft) || !flag(hasSource) || !flag(hasPrior) ||
        (!hasSource && !hasPrior) || !context || !callback)
        return FYLSYNC_INVALID;
    try
    {
        execution::FolderPairSyncer(toLeft, hasSource, hasPrior, context, callback).run();
        return 0;
    }
    catch (...) { return 7; }
}
