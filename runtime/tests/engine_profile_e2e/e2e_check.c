// e2e_check.c -- Target process verifying mgf-engine.dylib dyld constructor applies Athena Patch .env profiles.
// Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
// SPDX-License-Identifier: GPL-3.0-or-later

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int fail = 0;

static void expect_env(const char *key, const char *expected)
{
    const char *actual = getenv(key);
    if (!actual || strcmp(actual, expected) != 0) {
        fprintf(stderr, "FAIL: %s expected='%s' actual='%s'\n",
                key, expected, actual ? actual : "(null)");
        fail++;
    }
}

int main(void)
{
    expect_env("HB_TSSHIM_NARROW_SPARSE", "4");
    expect_env("D3DM_DEVICE_DESCRIPTION", "NVIDIA GeForce RTX 4070");
    expect_env("STEAM_DYLD_INSERT_LIBRARIES", "");
    expect_env("MGF_FH6_GUARDED_INTERP", "1");
    // Must respect pre-existing explicit Steam override over .env value ("0")
    expect_env("D3DM_SUPPORT_DXR", "1");

    if (fail == 0) {
        printf("PASS: mgf-engine.dylib dyld constructor applied Athena Patch profile cleanly (5/5)\n");
        return 0;
    }
    return 1;
}
