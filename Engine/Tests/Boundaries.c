// SPDX-License-Identifier: GPL-3.0-only
#include "../FylSyncEngine.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define D "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
#define ROW(path) path "\0" D "\0" D "\0\0"

static void reject(const unsigned char* payload, size_t length, size_t count)
{
    int out[2] = {55, 88};
    assert(fylsync_plan_tree(payload, length, out, count) == FYLSYNC_INVALID);
    assert(out[0] == 55 && out[1] == 88);
}

int main(void)
{
    const unsigned char pair[] = ROW("a") ROW("b");
    const unsigned char duplicate[] = ROW("a") ROW("a");
    const unsigned char badHash[] = "a\0" D "\0" "x\0\0";
    const unsigned char badPath[] = ROW("\xff\xff");
    const unsigned char traversal[] = ROW("../s");
    const unsigned char missingName[] = ROW("");
    const unsigned char absolute[] = ROW("/a");
    const unsigned char nameless[] = ROW("a//b");
    const unsigned char decomp[] = ROW("\xc3\xa9") ROW("e\xcc\x81");
    const unsigned char alias[] = ROW("Folder/f") ROW("folder/g");
    const unsigned char type[] = ROW("folder") ROW("folder/f");
    assert(fylsync_plan_tree(NULL, 0, NULL, 0) == 0);
    assert(fylsync_plan_tree(pair, sizeof(pair)-1, NULL, 2) == FYLSYNC_INVALID);
    reject(NULL, sizeof(pair)-1, 2);
    reject(pair, sizeof(pair)-1, SIZE_MAX);
    reject(pair, sizeof(pair), 2);
    reject(pair, sizeof(pair)-1, 1);
    reject(duplicate, sizeof(duplicate)-1, 2);
    reject(badHash, sizeof(badHash)-1, 1);
    reject(badPath, sizeof(badPath)-1, 1);
    reject(traversal, sizeof(traversal)-1, 1);
    reject(missingName, sizeof(missingName)-1, 1);
    reject(absolute, sizeof(absolute)-1, 1);
    reject(nameless, sizeof(nameless)-1, 1);
    reject(decomp, sizeof(decomp)-1, 2);
    reject(alias, sizeof(alias)-1, 2);
    reject(type, sizeof(type)-1, 2);
    for (size_t n = 1; n < sizeof(pair)-1; ++n) {
        unsigned char* p = malloc(n);
        assert(p);
        memcpy(p, pair, n);
        reject(p, n, 2);
        free(p);
    }
    int out[2] = {55,88};
    assert(fylsync_plan_tree(pair, sizeof(pair)-1, out, 2) == 0);
    assert(out[0] == 3 && out[1] == 3);
    puts("PASS: truncated input at each boundary, invalid UTF-8, unsafe names, no partial output");
    return 0;
}
