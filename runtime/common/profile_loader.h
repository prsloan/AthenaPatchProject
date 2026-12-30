// profile_loader.h: zero-dependency runtime loader for Athena Patch per-game `.env` profiles.
//
// Reads `~/Library/Application Support/AthenaPatch/profiles/<app_id>.env` (or `$ATHENA_PATCH_HOME/...`)
// inside a native dylib constructor BEFORE D3DMetal, Wine, or the game initializes, and applies
// each `KEY=VALUE` via `setenv(key, value, 0)` (respecting explicit user overrides in Steam).
//
// Format rules (matches AthenaPatchInterface's `GameProfile.serializeEnv` / `parseEnv`):
// - Blank lines and lines whose first non-whitespace byte is `#` are ignored.
// - Keys match `[A-Za-z_][A-Za-z0-9_]*`, max 127 bytes.
// - Values may be unquoted (inline `#` comments stripped, trailing whitespace trimmed) or
//   double-quoted with `\"`, `\\`, and `\n` escapes (supports empty `KEY=""` values).
// - Safe for dyld constructors: stack-only buffers, no heap allocation, bounded line lengths.
//
// Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef ATHENA_PROFILE_LOADER_H
#define ATHENA_PROFILE_LOADER_H

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ATHENA_PROFILE_MAX_LINE 2048
#define ATHENA_PROFILE_MAX_KEY  128
#define ATHENA_PROFILE_MAX_VAL  1024

typedef void (*athena_env_setter_fn)(const char *key, const char *value, void *ctx);

static int athena_is_valid_env_key(const char *key)
{
    size_t i;
    if (!key || !key[0]) return 0;
    if (!(isalpha((unsigned char)key[0]) || key[0] == '_')) return 0;
    for (i = 1; key[i]; i++) {
        unsigned char c = (unsigned char)key[i];
        if (!(isalnum(c) || c == '_')) return 0;
    }
    return 1;
}

// Parses a single `.env` line into `key_out` and `val_out`.
// Returns 1 if a valid KEY=VALUE pair was parsed, 0 for blank/comment/malformed lines.
static int athena_parse_env_line(const char *line, char *key_out, size_t key_cap,
                                char *val_out, size_t val_cap)
{
    const char *p = line;
    const char *eq, *kstart, *kend, *vstart, *vend;
    size_t klen, vlen = 0;

    if (!line || !key_out || !val_out || key_cap < 2 || val_cap < 1) return 0;
    while (*p == ' ' || *p == '\t') p++;
    if (!*p || *p == '#' || *p == '\r' || *p == '\n') return 0;

    eq = strchr(p, '=');
    if (!eq) return 0;

    kstart = p;
    kend = eq;
    while (kend > kstart && (kend[-1] == ' ' || kend[-1] == '\t')) kend--;
    klen = (size_t)(kend - kstart);
    if (klen == 0 || klen >= key_cap) return 0;
    memcpy(key_out, kstart, klen);
    key_out[klen] = '\0';
    if (!athena_is_valid_env_key(key_out)) return 0;

    vstart = eq + 1;
    while (*vstart == ' ' || *vstart == '\t') vstart++;

    // Strip trailing CR/LF first.
    vend = vstart + strlen(vstart);
    while (vend > vstart && (vend[-1] == '\r' || vend[-1] == '\n')) vend--;
    while (vend > vstart && (vend[-1] == ' ' || vend[-1] == '\t')) vend--;

    if (vstart < vend && vstart[0] == '"') {
        const char *q = vstart + 1;
        int escaping = 0;
        const char *closing = NULL;
        while (q < vend) {
            char c = *q;
            if (escaping) {
                escaping = 0;
            } else if (c == '\\') {
                escaping = 1;
            } else if (c == '"') {
                closing = q;
                break;
            }
            q++;
        }
        if (closing) {
            // Confirm nothing non-comment follows the closing quote.
            const char *after = closing + 1;
            while (after < vend && (*after == ' ' || *after == '\t')) after++;
            if (after == vend || *after == '#') {
                q = vstart + 1;
                escaping = 0;
                while (q < closing && vlen + 1 < val_cap) {
                    char c = *q++;
                    if (escaping) {
                        if (c == 'n') val_out[vlen++] = '\n';
                        else if (c == '"' || c == '\\') val_out[vlen++] = c;
                        else {
                            if (vlen + 2 < val_cap) {
                                val_out[vlen++] = '\\';
                                val_out[vlen++] = c;
                            }
                        }
                        escaping = 0;
                    } else if (c == '\\') {
                        escaping = 1;
                    } else {
                        val_out[vlen++] = c;
                    }
                }
                if (escaping && vlen + 1 < val_cap) val_out[vlen++] = '\\';
                val_out[vlen] = '\0';
                return 1;
            }
        }
    }

    // Unquoted value: strip inline `#` comment and trailing spaces before `#`.
    {
        const char *scan = vstart;
        while (scan < vend && *scan != '#') scan++;
        while (scan > vstart && (scan[-1] == ' ' || scan[-1] == '\t')) scan--;
        vlen = (size_t)(scan - vstart);
        if (vlen >= val_cap) vlen = val_cap - 1;
        memcpy(val_out, vstart, vlen);
        val_out[vlen] = '\0';
    }
    return 1;
}

// Loads all KEY=VALUE pairs from `path`, invoking `setter` for each valid entry.
// Returns the number of entries applied, or -1 if the file could not be opened.
static int athena_load_env_file(const char *path, athena_env_setter_fn setter, void *ctx)
{
    FILE *fp;
    char line[ATHENA_PROFILE_MAX_LINE];
    char key[ATHENA_PROFILE_MAX_KEY];
    char val[ATHENA_PROFILE_MAX_VAL];
    int applied = 0;

    if (!path || !setter) return -1;
    fp = fopen(path, "r");
    if (!fp) return -1;
    while (fgets(line, (int)sizeof line, fp)) {
        if (!strchr(line, '\n') && !feof(fp)) {
            // Drain oversized line so its tail cannot be parsed as a separate KEY=VALUE entry.
            int ch;
            while ((ch = fgetc(fp)) != '\n' && ch != EOF) {}
            continue;
        }
        if (athena_parse_env_line(line, key, sizeof key, val, sizeof val)) {
            setter(key, val, ctx);
            applied++;
        }
    }
    fclose(fp);
    return applied;
}

static void athena_posix_setenv_no_overwrite(const char *key, const char *value, void *ctx)
{
    int *actually_set = (int *)ctx;
    if (getenv(key) == NULL) {
        if (setenv(key, value, 0) == 0 && actually_set) (*actually_set)++;
    }
}

// Resolves `~/Library/Application Support/AthenaPatch/profiles/<app_id>.env` (honoring `$ATHENA_PATCH_HOME`)
// and applies every unset variable via `setenv(..., 0)`. Returns count newly applied, or -1 if absent.
static int athena_apply_profile_for_app(unsigned app_id)
{
    const char *home = getenv("ATHENA_PATCH_HOME");
    char path[1024];
    int n, newly_set = 0;

    if (!app_id) return -1;
    if (!home || !*home) home = getenv("HOME");
    if (!home || !*home) return -1;

    n = snprintf(path, sizeof path, "%s/Library/Application Support/AthenaPatch/profiles/%u.env", home, app_id);
    if (n <= 0 || (size_t)n >= sizeof path) return -1;

    if (athena_load_env_file(path, athena_posix_setenv_no_overwrite, &newly_set) < 0) return -1;
    return newly_set;
}

#endif // ATHENA_PROFILE_LOADER_H
