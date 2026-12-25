// *****************************************************************************
// * This file is part of the FreeFileSync project. It is distributed under    *
// * GNU General Public License: https://www.gnu.org/licenses/gpl-3.0          *
// * Copyright (C) Zenju (zenju AT freefilesync DOT org) - All Rights Reserved *
// *****************************************************************************
// FylSync 2026-12-24. In-memory, regular-file adapters for comparison.cpp.
// SPDX-License-Identifier: GPL-3.0-only

using Zstring = std::string;
using Zstringc = std::string;
using FileAttributes = std::pair<size_t, Digest>;
struct FolderAttributes {};

[[noreturn]] void invalidTree() { throw std::invalid_argument("Invalid or ambiguous manifest"); }

Zstring transform(const Zstring& name, bool fold)
{
    using Text = std::unique_ptr<std::remove_pointer_t<CFMutableStringRef>, decltype(&CFRelease)>;
    Text text(CFStringCreateMutable(nullptr, 0), &CFRelease);
    if (!text) throw std::bad_alloc();
    CFStringRef original = CFStringCreateWithBytes(nullptr,
        reinterpret_cast<const UInt8*>(name.data()), name.size(), kCFStringEncodingUTF8, false);
    if (!original) invalidTree();
    CFStringAppend(text.get(), original);
    CFRelease(original);
    if (CFStringGetLength(text.get()) > 255) invalidTree();
    if (fold)
    {
        CFStringTrimWhitespace(text.get());
        CFStringUppercase(text.get(), nullptr);
    }
    CFStringNormalize(text.get(), kCFStringNormalizationFormC);
    Zstring result(CFStringGetMaximumSizeForEncoding(CFStringGetLength(text.get()), kCFStringEncodingUTF8) + 1, 0);
    if (!CFStringGetCString(text.get(), result.data(), result.size(), kCFStringEncodingUTF8))
        invalidTree();
    result.resize(std::strlen(result.c_str()));
    return result;
}

Zstring getUpperCase(const Zstring& name) { return transform(name, true); }
Zstring getUnicodeNormalForm(const Zstring& name) { return transform(name, false); }
Zstring trimCpy(Zstring alreadyTrimmed) { return alreadyTrimmed; }
int compareNoCase(const Zstring& a, const Zstring& b)
{
    return getUpperCase(a).compare(getUpperCase(b));
}
Zstringc getConflictAmbiguousItemName(const Zstring&) { return "Ambiguous item name"; }

struct FolderContainer
{
    using FileList = std::map<Zstring, FileAttributes>;
    using FolderList = std::map<Zstring, std::pair<FolderAttributes, FolderContainer>>;
    FileList files;
    FolderList folders;
};

// Check the union (including the baseline) before FFS attempts tolerant
// matching. Never turn spelling or file/directory changes into deletions.
struct Names
{
    struct Node
    {
        Zstring spelling;
        std::unique_ptr<Names> folder;
    };
    std::map<Zstring, Node> children;
    Names* add(const Zstring& name, bool folder)
    {
        if (name.empty() || name == "." || name == ".." || name.size() > 255 * 3 ||
            std::any_of(name.begin(), name.end(), [](unsigned char c) { return c < 32 || c == 127; }))
            invalidTree();
        const auto key = getUpperCase(name);
        if (key.empty()) invalidTree();
        auto [it, inserted] = children.try_emplace(key);
        Node& node = it->second;
        if (inserted)
        {
            node.spelling = name;
            if (folder) node.folder = std::make_unique<Names>();
        }
        else if (!folder || !node.folder || node.spelling != name)
            invalidTree();
        return node.folder.get();
    }
};

struct ContainerObject
{
    // Stable addresses for MergeSides::undefinedFiles_.
    std::list<FilePair> files;
    std::list<ContainerObject> folders;

    template<SelectSide side>
    FilePair& addFile(const Zstring&, const FileAttributes& attrib)
    {
        FilePair& file = files.emplace_back();
        file.row = attrib.first;
        selectParam<side>(file.left, file.right) = attrib.second;
        return file;
    }

    FilePair& addFile(const Zstring& a, const FileAttributes& l, const Zstring& b, const FileAttributes& r)
    {
        if (a != b || l.first != r.first) invalidTree();
        auto& file = addFile<SelectSide::left>(a, l);
        file.right = r.second;
        return file;
    }

    template<SelectSide side>
    ContainerObject& addFolder(const Zstring&, const FolderAttributes&) { return folders.emplace_back(); }
    ContainerObject& addFolder(const Zstring& a, const FolderAttributes&, const Zstring& b, const FolderAttributes&)
    {
        if (a != b) invalidTree();
        return folders.emplace_back();
    }
};
using FolderPair = ContainerObject;

class MergeSides
{
public:
    void execute(const FolderContainer& left, const FolderContainer& right, ContainerObject& out)
    {
        mergeFolders(left, right, nullptr, out);
        for (FilePair* file : undefinedFiles_) categorize(*file);
    }
private:
    std::vector<FilePair*> undefinedFiles_;
    void mergeFolders(const FolderContainer&, const FolderContainer&, const Zstringc*, ContainerObject&);
    template<SelectSide side>
    void fillOneSide(const FolderContainer&, const Zstringc*, ContainerObject&);
    // Scan failures abort the entire plan in FylSync. An ambiguous upstream
    // match must also abort, even if another row could have been scheduled.
    template<SelectSide side = SelectSide::left, typename Item>
    const Zstringc* checkFailedRead(Item&, const Zstringc* error)
    {
        if (error) invalidTree();
        return nullptr;
    }
};

#include "merge.inc"

struct Row
{
    Digest baseline;
    int result = FYLSYNC_INVALID;
};

void scheduleTree(ContainerObject& folder, std::vector<Row>& rows)
{
    for (FilePair& file : folder.files)
    {
        Row& row = rows.at(file.row);
        if (row.result != FYLSYNC_INVALID) invalidTree();
        row.result = schedule(file, row.baseline);
        if (row.result == FYLSYNC_INVALID) invalidTree();
    }
    for (FolderPair& child : folder.folders) scheduleTree(child, rows);
}

void compareTree(std::string_view packed, int* output, size_t count)
{
    if (count > packed.size() / 4) invalidTree();
    FolderContainer left, right;
    Names names;
    std::vector<Row> rows;
    rows.reserve(count);

    auto next = [&] {
        const auto pos = packed.find('\0');
        if (pos == std::string_view::npos) invalidTree();
        auto field = packed.substr(0, pos);
        packed.remove_prefix(pos + 1);
        return field;
    };
    for (size_t i = 0; i < count; ++i)
    {
        auto path = next();
        if (path.size() > 3000) invalidTree();
        Row& row = rows.emplace_back();
        row.baseline = parseDigest(next().data());
        const Digest a = parseDigest(next().data());
        const Digest b = parseDigest(next().data());
        if (!a && !b) row.result = FYLSYNC_EQUAL;
        FolderContainer* l = &left;
        FolderContainer* r = &right;
        Names* parent = &names;
        for (size_t depth = 1;; ++depth)
        {
            if (depth > 128) invalidTree();
            auto slash = path.find('/');
            Zstring name(path.substr(0, slash));
            parent = parent->add(name, slash != std::string_view::npos);
            if (slash == std::string_view::npos)
            {
                if (a) l->files.emplace(name, FileAttributes{i, a});
                if (b) r->files.emplace(name, FileAttributes{i, b});
                break;
            }
            if (a) l = &l->folders[name].second;
            if (b) r = &r->folders[name].second;
            path.remove_prefix(slash + 1);
        }
    }
    if (!packed.empty()) invalidTree();
    ContainerObject merged;
    MergeSides().execute(left, right, merged);
    scheduleTree(merged, rows);
    for (const Row& row : rows) if (row.result == FYLSYNC_INVALID) invalidTree();
    for (size_t i = 0; i < count; ++i) output[i] = rows[i].result;
}
