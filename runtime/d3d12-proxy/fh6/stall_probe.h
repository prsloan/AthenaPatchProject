// stall_probe.h -- Opt-in passive Rosetta + D3D12 submission stall correlation probe.
//
// Designed to diagnose recurring 200-600 ms CPU begin-to-present frame stalls (such as
// MacGameFix#310) even when MGF_FH6_ROSETTA_PACER is OFF.
//
// Activation (zero overhead and no thread/hook when unset or 0):
//   MGF_FH6_STALL_LOG=1     enables probe thread, DIRECT ExecuteCommandLists gap observer,
//                           and logs to C:\mgf\fh6-stalls-<pid>.log
//   MGF_FH6_STALL_MS=<ms>   optional stall event threshold in ms (default 80, range 10..5000)
//
// How it separates root causes during a frame stall:
//   1. Passive Rosetta translation probe (every 20 ms): writes and runs one tiny 6-byte
//      fresh x86-64 function (`mov eax, imm32; ret`) inside a 64 KB RWX region (~50 tiny
//      translations/s vs pacer's tens of thousands of 4 KB functions/s).
//      - `rosetta_us` >= 30,000 us while `cached_us` < 500 us => Rosetta translation-store
//        stop (FB25605182) or pacer translator contention.
//   2. Pre-translated cached function + Sleep(20) wakeup jitter (`sched_us`):
//      - `sched_us` >= 30,000 us => macOS scheduler starvation or thermal throttling.
//   3. DIRECT queue `ExecuteCommandLists` observer (lock-free ring buffer; zero I/O on render thread):
//      - `D3D_CALL` >= threshold => CPU stalled *inside* D3DMetal ExecuteCommandLists.
//      - `D3D_GAP` >= threshold with low `rosetta_us` and low `sched_us` => game-side,
//        overlay-shim, or input/haptics stall outside Rosetta translation.
//   4. Live `guarded_interp` calls/bailouts counters from `__mgf_guarded_interp_stats`.
//
// Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef ATHENA_STALL_PROBE_H
#define ATHENA_STALL_PROBE_H

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define STALL_RING_CAP 256
#define STALL_RING_MASK (STALL_RING_CAP - 1)
#define STALL_PROBE_REGION 65536u

enum stall_event_kind {
    STALL_EVT_NONE = 0,
    STALL_EVT_D3D_GAP = 1,
    STALL_EVT_D3D_CALL = 2,
    STALL_EVT_ROSETTA = 3,
    STALL_EVT_SCHED = 4
};

struct stall_event {
    volatile LONG ready;
    DWORD kind;
    DWORD tid;
    UINT64 uptime_ms;
    UINT64 duration_us;
    UINT64 recent_rosetta_us;
    UINT64 recent_sched_us;
    UINT64 recent_cached_us;
    LONG64 interp_calls;
    LONG64 interp_bailouts;
};

static volatile LONG sp_enabled;
static UINT64 sp_threshold_us = 80000;
static UINT64 sp_start_qpc;
static UINT64 sp_freq;

static volatile LONG64 sp_ring_head;
static LONG64 sp_ring_tail;
static struct stall_event sp_ring[STALL_RING_CAP];

static volatile LONG64 sp_last_direct_qpc;
static volatile LONG64 sp_win_d3d_calls;
static volatile LONG64 sp_win_gaps_thresh;
static volatile LONG64 sp_win_gaps_200ms;
static volatile LONG64 sp_win_max_gap_us;
static volatile LONG64 sp_win_max_call_us;

// Updated every ~20 ms by the background probe thread; read atomically by the D3D hook.
static volatile LONG64 sp_recent_rosetta_us;
static volatile LONG64 sp_recent_sched_us;
static volatile LONG64 sp_recent_cached_us;
static volatile LONG64 sp_recent_rosetta_qpc;

static inline UINT64 sp_now_qpc(void)
{
    LARGE_INTEGER q;
    QueryPerformanceCounter(&q);
    return (UINT64)q.QuadPart;
}

static inline UINT64 sp_qpc_to_us(UINT64 ticks)
{
    return sp_freq ? (ticks * 1000000ULL) / sp_freq : 0;
}

static inline void sp_atomic_max64(volatile LONG64 *dst, LONG64 val)
{
    LONG64 cur = *dst;
    while (val > cur) {
        LONG64 prev = InterlockedCompareExchange64(dst, val, cur);
        if (prev == cur) break;
        cur = prev;
    }
}

static const char *sp_kind_name(DWORD kind)
{
    switch (kind) {
    case STALL_EVT_D3D_GAP: return "D3D_GAP";
    case STALL_EVT_D3D_CALL: return "D3D_CALL";
    case STALL_EVT_ROSETTA: return "ROSETTA_STOP";
    case STALL_EVT_SCHED: return "SCHED_STALL";
    default: return "UNKNOWN";
    }
}

static const char *sp_classify_hint(DWORD kind, UINT64 rosetta_us, UINT64 sched_us)
{
    if (kind == STALL_EVT_ROSETTA || rosetta_us >= 30000) return "rosetta-store-stop";
    if (kind == STALL_EVT_SCHED || sched_us >= 30000) return "cpu-sched-or-thermal";
    if (kind == STALL_EVT_D3D_CALL) return "d3dmetal-submit-stall";
    return "game-or-overlay-stall";
}

static void sp_push_event(DWORD kind, UINT64 now_qpc, UINT64 duration_us)
{
    LONG64 slot = InterlockedIncrement64(&sp_ring_head) - 1;
    struct stall_event *ev = &sp_ring[slot & STALL_RING_MASK];
    if (InterlockedCompareExchange(&ev->ready, 0, 0) != 0) {
        return; // Ring full; drop rather than block the render thread.
    }
    ev->kind = kind;
    ev->tid = GetCurrentThreadId();
    ev->uptime_ms = sp_freq ? ((now_qpc - sp_start_qpc) * 1000ULL) / sp_freq : 0;
    ev->duration_us = duration_us;
    ev->recent_rosetta_us = (UINT64)sp_recent_rosetta_us;
    ev->recent_sched_us = (UINT64)sp_recent_sched_us;
    ev->recent_cached_us = (UINT64)sp_recent_cached_us;
#if MGF_FH6_PROFILE && defined(__x86_64__) && !defined(__arm64ec__)
    ev->interp_calls = __mgf_guarded_interp_stats[GI_STAT_CALLS];
    ev->interp_bailouts = __mgf_guarded_interp_stats[GI_STAT_BAILOUTS];
#else
    ev->interp_calls = 0;
    ev->interp_bailouts = 0;
#endif
    InterlockedExchange(&ev->ready, 1);
}

// ---- DIRECT CommandQueue ExecuteCommandLists observer --------------------------------------

struct sp_queue_vt {
    ID3D12CommandQueueVtbl *table;
    void (STDMETHODCALLTYPE *real_ExecuteCommandLists)(ID3D12CommandQueue *, UINT, ID3D12CommandList *const *);
    D3D12_COMMAND_QUEUE_DESC *(STDMETHODCALLTYPE *real_GetDesc)(ID3D12CommandQueue *, D3D12_COMMAND_QUEUE_DESC *);
    volatile LONG ready;
};

static struct sp_queue_vt sp_queues[16];
static SRWLOCK sp_queue_lock = SRWLOCK_INIT;

static struct sp_queue_vt *sp_find_queue(ID3D12CommandQueue *q)
{
    void *vt = *(void **)q;
    for (unsigned i = 0; i < 16; i++) {
        if (sp_queues[i].ready && sp_queues[i].table == vt) return &sp_queues[i];
    }
    return NULL;
}

static void STDMETHODCALLTYPE sp_hook_ExecuteCommandLists(
    ID3D12CommandQueue *q, UINT count, ID3D12CommandList *const *lists)
{
    struct sp_queue_vt *entry = sp_find_queue(q);
    if (!entry || !entry->real_ExecuteCommandLists) return;

    if (!sp_enabled) {
        entry->real_ExecuteCommandLists(q, count, lists);
        return;
    }

    D3D12_COMMAND_QUEUE_DESC desc;
    memset(&desc, 0, sizeof desc);
    if (entry->real_GetDesc) {
        entry->real_GetDesc(q, &desc);
    } else {
        desc.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
    }

    if (desc.Type != D3D12_COMMAND_LIST_TYPE_DIRECT) {
        entry->real_ExecuteCommandLists(q, count, lists);
        return;
    }

    UINT64 t0 = sp_now_qpc();
    LONG64 prev = InterlockedExchange64(&sp_last_direct_qpc, (LONG64)t0);
    InterlockedIncrement64(&sp_win_d3d_calls);

    if (prev > 0 && t0 > (UINT64)prev) {
        UINT64 gap_us = sp_qpc_to_us(t0 - (UINT64)prev);
        sp_atomic_max64(&sp_win_max_gap_us, (LONG64)gap_us);
        if (gap_us >= sp_threshold_us) {
            InterlockedIncrement64(&sp_win_gaps_thresh);
            if (gap_us >= 200000) InterlockedIncrement64(&sp_win_gaps_200ms);
            sp_push_event(STALL_EVT_D3D_GAP, t0, gap_us);
        }
    }

    entry->real_ExecuteCommandLists(q, count, lists);

    UINT64 t1 = sp_now_qpc();
    if (t1 > t0) {
        UINT64 call_us = sp_qpc_to_us(t1 - t0);
        sp_atomic_max64(&sp_win_max_call_us, (LONG64)call_us);
        if (call_us >= sp_threshold_us) {
            sp_push_event(STALL_EVT_D3D_CALL, t1, call_us);
        }
    }
}

static void stall_probe_patch_queue(void *iface)
{
    if (!sp_enabled || !iface) return;
    ID3D12CommandQueueVtbl *vt = *(ID3D12CommandQueueVtbl **)iface;
    struct sp_queue_vt *slot = NULL;
    void *orig_exec = NULL;

    AcquireSRWLockExclusive(&sp_queue_lock);
    for (unsigned i = 0; i < 16; i++) {
        if (sp_queues[i].ready && sp_queues[i].table == vt) goto done;
        if (!sp_queues[i].ready && !slot) slot = &sp_queues[i];
    }
    if (!slot) goto done;
    slot->table = vt;
    slot->real_ExecuteCommandLists = vt->ExecuteCommandLists;
    slot->real_GetDesc = vt->GetDesc;
    InterlockedExchange(&slot->ready, 1);
    patch_slot((void **)&vt->ExecuteCommandLists, (void *)sp_hook_ExecuteCommandLists, &orig_exec);
done:
    ReleaseSRWLockExclusive(&sp_queue_lock);
}

// ---- Background passive Rosetta / scheduler probe & log writer -----------------------------

static volatile unsigned sp_cached_sink;
static unsigned __attribute__((noinline)) sp_cached_fn(unsigned x)
{
    return (x ^ 0x5a5a5a5au) + 1u;
}

static DWORD WINAPI stall_probe_thread(LPVOID unused)
{
    static char path[MAX_PATH];
    unsigned char *region = NULL;
    unsigned offset = 0;
    unsigned value = 1;
    UINT64 last_summary = sp_now_qpc();
    UINT64 win_rosetta_max_us = 0;
    UINT64 win_sched_max_us = 0;
    UINT64 win_cached_max_us = 0;
    LONG64 prev_interp_calls = 0;
    LONG64 prev_interp_bail = 0;
    FILE *log = NULL;

    (void)unused;
    CreateDirectoryA("C:\\mgf", NULL);
    snprintf(path, sizeof path, "C:\\mgf\\fh6-stalls-%lu.log", (unsigned long)GetCurrentProcessId());
    log = fopen(path, "w");
    if (log) {
        fprintf(log,
            "# Athena Patch FH6 stall probe (MGF_FH6_STALL_LOG=1, threshold=%llu ms, pacer_duty=%u)\n"
            "# STALL   uptime_ms kind tid duration_us rosetta_us sched_us cached_us interp_calls interp_bail hint\n"
            "# SUMMARY uptime_ms d3d_calls gaps_thresh gaps_200ms max_gap_us max_call_us rosetta_max_us sched_max_us cached_max_us interp_calls_10s interp_bail_10s pacer_duty\n",
            (unsigned long long)(sp_threshold_us / 1000ULL),
            pacer_env_duty);
        fflush(log);
    }

#if defined(__x86_64__) && !defined(__arm64ec__)
    region = (unsigned char *)VirtualAlloc(NULL, STALL_PROBE_REGION, MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE);
#endif

    for (;;) {
        UINT64 s0 = sp_now_qpc();
        Sleep(20);
        UINT64 s1 = sp_now_qpc();
        UINT64 sleep_us = sp_qpc_to_us(s1 - s0);
        UINT64 sched_jitter_us = sleep_us > 20000ULL ? (sleep_us - 20000ULL) : 0ULL;

        // 1. Pre-translated cached function control check
        UINT64 c0 = sp_now_qpc();
        sp_cached_sink = sp_cached_fn(value);
        UINT64 c1 = sp_now_qpc();
        UINT64 cached_us = sp_qpc_to_us(c1 - c0);

        // 2. Minimal 6-byte fresh x86-64 function (passive Rosetta translator latency probe)
        UINT64 rosetta_us = 0;
        if (region) {
            unsigned char *p;
            if (offset + 16u > STALL_PROBE_REGION) offset = 0;
            p = region + offset;
            offset += 16u;
            p[0] = 0xb8;
            memcpy(p + 1, &value, 4);   // mov eax, imm32
            p[5] = 0xc3;                // ret
            UINT64 r0 = sp_now_qpc();
            sp_cached_sink = ((unsigned (*)(void))p)();
            UINT64 r1 = sp_now_qpc();
            rosetta_us = sp_qpc_to_us(r1 - r0);
            value += 7u;
        }

        // Maintain peak recent probe values over a sliding 500 ms correlation window.
        UINT64 now = sp_now_qpc();
        UINT64 age_us = sp_qpc_to_us(now - (UINT64)sp_recent_rosetta_qpc);
        if (age_us >= 500000ULL || rosetta_us >= (UINT64)sp_recent_rosetta_us) {
            InterlockedExchange64(&sp_recent_rosetta_us, (LONG64)rosetta_us);
            InterlockedExchange64(&sp_recent_sched_us, (LONG64)sched_jitter_us);
            InterlockedExchange64(&sp_recent_cached_us, (LONG64)cached_us);
            InterlockedExchange64(&sp_recent_rosetta_qpc, (LONG64)now);
        } else {
            sp_atomic_max64(&sp_recent_sched_us, (LONG64)sched_jitter_us);
            sp_atomic_max64(&sp_recent_cached_us, (LONG64)cached_us);
        }

        if (rosetta_us > win_rosetta_max_us) win_rosetta_max_us = rosetta_us;
        if (sched_jitter_us > win_sched_max_us) win_sched_max_us = sched_jitter_us;
        if (cached_us > win_cached_max_us) win_cached_max_us = cached_us;

        if (rosetta_us >= 30000ULL) {
            sp_push_event(STALL_EVT_ROSETTA, now, rosetta_us);
        } else if (sched_jitter_us >= 50000ULL) {
            sp_push_event(STALL_EVT_SCHED, now, sched_jitter_us);
        }

        // Drain lock-free ring buffer to log file.
        int wrote_any = 0;
        while (sp_ring_tail < sp_ring_head) {
            struct stall_event *ev = &sp_ring[sp_ring_tail & STALL_RING_MASK];
            if (InterlockedCompareExchange(&ev->ready, 0, 0) == 0) break;
            if (log) {
                fprintf(log, "STALL %llu %s %lu %llu %llu %llu %llu %lld %lld %s\n",
                    (unsigned long long)ev->uptime_ms,
                    sp_kind_name(ev->kind),
                    (unsigned long)ev->tid,
                    (unsigned long long)ev->duration_us,
                    (unsigned long long)ev->recent_rosetta_us,
                    (unsigned long long)ev->recent_sched_us,
                    (unsigned long long)ev->recent_cached_us,
                    (long long)ev->interp_calls,
                    (long long)ev->interp_bailouts,
                    sp_classify_hint(ev->kind, ev->recent_rosetta_us, ev->recent_sched_us));
                wrote_any = 1;
            }
            InterlockedExchange(&ev->ready, 0);
            sp_ring_tail++;
        }
        if (log && wrote_any) fflush(log);

        // 10-second periodic summary line.
        if (log && (now - last_summary) >= 10ULL * sp_freq) {
            LONG64 calls = InterlockedExchange64(&sp_win_d3d_calls, 0);
            LONG64 g_thr = InterlockedExchange64(&sp_win_gaps_thresh, 0);
            LONG64 g_200 = InterlockedExchange64(&sp_win_gaps_200ms, 0);
            LONG64 max_g = InterlockedExchange64(&sp_win_max_gap_us, 0);
            LONG64 max_c = InterlockedExchange64(&sp_win_max_call_us, 0);
#if MGF_FH6_PROFILE && defined(__x86_64__) && !defined(__arm64ec__)
            LONG64 cur_ic = __mgf_guarded_interp_stats[GI_STAT_CALLS];
            LONG64 cur_ib = __mgf_guarded_interp_stats[GI_STAT_BAILOUTS];
#else
            LONG64 cur_ic = 0, cur_ib = 0;
#endif
            UINT64 up_ms = sp_freq ? ((now - sp_start_qpc) * 1000ULL) / sp_freq : 0;
            fprintf(log, "SUMMARY %llu %lld %lld %lld %lld %lld %llu %llu %llu %lld %lld %u\n",
                (unsigned long long)up_ms,
                (long long)calls,
                (long long)g_thr,
                (long long)g_200,
                (long long)max_g,
                (long long)max_c,
                (unsigned long long)win_rosetta_max_us,
                (unsigned long long)win_sched_max_us,
                (unsigned long long)win_cached_max_us,
                (long long)(cur_ic - prev_interp_calls),
                (long long)(cur_ib - prev_interp_bail),
                pacer_env_duty);
            fflush(log);
            prev_interp_calls = cur_ic;
            prev_interp_bail = cur_ib;
            win_rosetta_max_us = 0;
            win_sched_max_us = 0;
            win_cached_max_us = 0;
            last_summary = now;
        }
    }
}

static void stall_probe_init(void)
{
    char v[32];
    LARGE_INTEGER f;
    DWORD n = GetEnvironmentVariableA("MGF_FH6_STALL_LOG", v, sizeof v);
    if (!n || n >= sizeof v || v[0] == '0') return;

    n = GetEnvironmentVariableA("MGF_FH6_STALL_MS", v, sizeof v);
    if (n && n < sizeof v) {
        unsigned ms = 0;
        if (sscanf(v, "%u", &ms) == 1 && ms >= 10 && ms <= 5000) {
            sp_threshold_us = (UINT64)ms * 1000ULL;
        }
    }

    QueryPerformanceFrequency(&f);
    sp_freq = (UINT64)f.QuadPart;
    sp_start_qpc = sp_now_qpc();
    InterlockedExchange(&sp_enabled, 1);
    CloseHandle(CreateThread(NULL, 0, stall_probe_thread, NULL, 0, NULL));
}

#endif // ATHENA_STALL_PROBE_H
