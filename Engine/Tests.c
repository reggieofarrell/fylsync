// SPDX-License-Identifier: GPL-3.0-only
// C consumer test of the exported ABI, independent of the C++ implementation.
#include "FylSyncEngine.h"
#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void decisions(void)
{
    // 0 absent, 1 original, 2 changed A, 3 changed B.
    // Row = left, column = right. Entries use the published integer ABI.
    const int first[4][4] = {
        {0,2,2,2}, {1,0,5,5}, {1,5,0,5}, {1,5,5,0}
    };
    const int known[4][4] = {
        {0,4,5,5}, {3,0,2,2}, {5,1,0,5}, {5,1,5,0}
    };
    char digest[4][65] = {0};
    for (int i = 1; i <= 3; ++i) {
        memset(digest[i], 'a', 64);
        digest[i][63] = '0' + i;
    }
    for (int b = 0; b < 4; ++b)
        for (int l = 0; l < 4; ++l)
            for (int r = 0; r < 4; ++r) {
                // Relabel so baseline always maps to 1 in known[].
                const int row = !b ? l : l == b ? 1 : l == 1 ? b : l;
                const int col = !b ? r : r == b ? 1 : r == 1 ? b : r;
                assert(fylsync_decide(digest[b], digest[l], digest[r]) ==
                       (b ? known[row][col] : first[row][col]));
            }
    char bad[66] = {0};
    memset(bad, 'A', 63);
    bad[63] = '1';
    assert(fylsync_decide("", bad, digest[1]) == FYLSYNC_EQUAL);
    for (int i = 0; i <= 65; ++i) {
        if (i == 64) continue;
        memset(bad, '0', i);
        bad[i] = 0;
        if (i == 0) continue;
        assert(fylsync_decide(bad, "", "") == FYLSYNC_INVALID);
        assert(fylsync_decide("", bad, "") == FYLSYNC_INVALID);
        assert(fylsync_decide("", "", bad) == FYLSYNC_INVALID);
    }
    for (int i = 0; i < 64; ++i) {
        strcpy(bad, digest[1]);
        bad[i] = 'G';
        assert(fylsync_decide(bad, bad, bad) == FYLSYNC_INVALID);
    }
    assert(fylsync_decide(NULL, "", "") == FYLSYNC_INVALID);
    assert(fylsync_decide("", NULL, "") == FYLSYNC_INVALID);
    assert(fylsync_decide("", "", NULL) == FYLSYNC_INVALID);
    puts("PASS: all 64 three-way states, digest case, invalid lengths/hex/null");
}

static void bytes(void)
{
    const size_t block = 256 * 1024;
    const size_t lengths[] = {0,1,block-1,block,block+1,3*block+23};
    int a = open("a", O_RDWR | O_CREAT | O_EXCL, 0600);
    int b = open("b", O_RDWR | O_CREAT | O_EXCL, 0600);
    int dir = open(".", O_RDONLY);
    int wo = open("a", O_WRONLY);
    assert(a >= 0 && b >= 0 && dir >= 0 && wo >= 0);
    assert(fylsync_compare_fds(a, -1) == -1);
    assert(fylsync_compare_fds(dir, b) == -1);
    assert(fylsync_compare_fds(wo, b) == -1);
    assert(lseek(a, 9, SEEK_SET) == 9);
    assert(lseek(b, 30, SEEK_SET) == 30);
    for (size_t i = 0; i < sizeof(lengths)/sizeof(lengths[0]); ++i) {
        off_t n = (off_t)lengths[i];
        assert(ftruncate(a, n) == 0 && ftruncate(b, n) == 0);
        assert(fylsync_compare_fds(a, b) == 1);
        assert(fylsync_compare_fds(a, a) == 1);
        if (n) {
            assert(pwrite(a, "x", 1, n-1) == 1);
            assert(fylsync_compare_fds(a, b) == 0);
            assert(pwrite(b, "x", 1, n-1) == 1);
            assert(fylsync_compare_fds(a, b) == 1);
        }
        assert(ftruncate(b, n+1) == 0);
        assert(fylsync_compare_fds(a, b) == 0);
        assert(fylsync_compare_fds(b, a) == 0);
        assert(lseek(a, 0, SEEK_CUR) == 9 && lseek(b, 0, SEEK_CUR) == 30);
    }
    close(a); close(b); close(wo); close(dir);
    puts("PASS: byte comparison, short/final blocks, mismatches, bad descriptors, unchanged offsets");
}

int main(void) { decisions(); bytes(); return 0; }
