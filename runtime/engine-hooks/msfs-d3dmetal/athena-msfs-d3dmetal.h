// Athena Patch -- Counters of the MSFS 2024 D3DMetal fixes (athena-msfs-d3dmetal.m), for its test.
//
// Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
// SPDX-License-Identifier: GPL-3.0-or-later

#ifndef ATHENA_MSFS_D3DMETAL_H
#define ATHENA_MSFS_D3DMETAL_H

#include <stdint.h>

// Which methods were replaced when the fixes armed (`armed` below).
#define ATHENA_MSFS_D3DM_ARMED_VIEW_SWIZZLE (1u << 0)  // newTextureViewWithPixelFormat:...:swizzle:
#define ATHENA_MSFS_D3DM_ARMED_VIEW_RANGED (1u << 1)   // newTextureViewWithPixelFormat:...:slices:
#define ATHENA_MSFS_D3DM_ARMED_VIEW_FORMAT (1u << 2)   // newTextureViewWithPixelFormat:
#define ATHENA_MSFS_D3DM_ARMED_BLIT (1u << 3)          // the blit encoder's texture-to-texture copy
#define ATHENA_MSFS_D3DM_ARMED_COMMIT (1u << 4)        // -[MTLCommandBuffer commit]
#define ATHENA_MSFS_D3DM_ARMED_MTL4_COMMIT (1u << 5)   // -[MTL4CommandQueue commit:count:]
#define ATHENA_MSFS_D3DM_ARMED_MTL4_COMMIT_OPTS (1u << 6)  // -[MTL4CommandQueue commit:count:options:]
#define ATHENA_MSFS_D3DM_ARMED_WATCHDOG (1u << 7)      // the thread that releases a stalled wait

struct athena_msfs_d3dmetal_stats {
    uint32_t armed;            // ATHENA_MSFS_D3DM_ARMED_* bits
    uint32_t bc_aliased;       // BC -> uncompressed views answered with a heap alias
    uint32_t bc_unaliasable;   // BC -> uncompressed views that could not be aliased
    uint32_t writer_commits;   // shared-video command buffers put in order
    uint32_t reader_commits;   // commits put in order behind them
    uint32_t forced_signals;   // stalled waits the watchdog released
    uint32_t sync_activations; // times the video sync switched on
    uint32_t sync_active;      // 1 while it is on
    uint64_t sequence;         // the last value handed out
    uint64_t signaled;         // the event's value now
};

// Fills `out`. Safe to call from any thread, armed or not.
void athena_msfs_d3dmetal_stats(struct athena_msfs_d3dmetal_stats *out);

#endif
