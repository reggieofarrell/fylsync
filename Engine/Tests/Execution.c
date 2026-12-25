// SPDX-License-Identifier: GPL-3.0-only
#include "../FylSyncEngine.h"
#include <assert.h>
#include <stdio.h>

struct Probe {
    int calls;
    int left;
    int action;
    int result;
};
static int observe(void* context, int left, int action)
{
    struct Probe* p = context;
    p->calls++;
    p->left = left;
    p->action = action;
    return p->result;
}
int main(void)
{
    // Every valid operation in each direction. A callback error must abort
    // immediately, particularly on overwrite, with no second invocation.
    const int kind[2][2] = {{0, FYLSYNC_REMOVE}, {FYLSYNC_CREATE, FYLSYNC_OVERWRITE}};
    for (int left = -1; left <= 2; ++left)
        for (int source = -1; source <= 2; ++source)
            for (int prior = -1; prior <= 2; ++prior)
                for (int failure = -1; failure <= 1; ++failure) {
                    struct Probe p = {0, -1, -1, failure};
                    int code = fylsync_execute(left, source, prior, &p, observe);
                    if (left < 0 || left > 1 || source < 0 || source > 1 ||
                        prior < 0 || prior > 1 || (!source && !prior)) {
                        assert(code == FYLSYNC_INVALID && p.calls == 0);
                    } else {
                        assert(code == (failure ? 7 : 0));
                        assert(p.calls == 1 && p.left == left && p.action == kind[source][prior]);
                    }
                }
    struct Probe p = {0,-1,-1,0};
    assert(fylsync_execute(1, 0, 1, &p, NULL) == FYLSYNC_INVALID && p.calls == 0);
    assert(fylsync_execute(1, 0, 1, NULL, observe) == FYLSYNC_INVALID);
    puts("PASS: C dispatch, both targets, invalid requests, exactly one callback, no retry on failure");
}
