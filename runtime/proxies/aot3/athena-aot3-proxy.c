/*
 * athena-aot3-proxy.c — Steamworks export-forwarding compatibility proxy for
 * Attack on Titan 3 / A.O.T. 3 (Steam AppID 2916700) and A.O.T. 3 DEMO
 * (Steam AppID 4517540) on Apple Silicon macOS under NotProton / CrossOver +
 * D3DMetal 4.
 *
 * Addresses five independent compatibility faults without modifying any game
 * asset files on disk:
 *
 * 1. WASAPI / Spatial Audio crackle & IOProc teardown loop
 *    (ATHENA_AOT3_AUDIO_FIX=1, default ON):
 *    Hooks ole32.dll!CoCreateInstance in the game EXE (and XAudio2_9.dll if
 *    loaded) to intercept IMMDeviceEnumerator -> IMMDevice::Activate and refuse
 *    IID_ISpatialAudioClient, IID_ISpatialAudioClient2, and IID_IAudioClient3
 *    with E_NOINTERFACE. Katana Engine falls back to standard stereo
 *    IAudioClient, which ends the Wine SAO_* stub spam and CoreAudio IOProc
 *    churn.
 *
 * 2. Battle black screen & main-thread cursor-message storm
 *    (ATHENA_AOT3_CURSOR_FIX=1, default ON):
 *    In battle, Katana Engine's window procedure calls ClipCursor and
 *    SetCursorPos(centre) on almost every message, and its pump,
 *    while (PeekMessageA(PM_REMOVE)), draws a frame only once the queue is
 *    empty. Wine's server in CrossOver 27.0.0.41303 queues a WM_MOUSEMOVE for
 *    every SetCursorPos, even one that does not move the cursor, so the queue
 *    never empties and the main thread sits at 100% CPU mid-fade-to-black
 *    until Alt-Tab drops focus. The fix does not make a SetCursorPos call
 *    whose target is where the cursor already is, so the server has nothing
 *    to queue. That check and the diagnosis behind it are MacGameFix's
 *    (setcursorpos.c, MathiasKowoll/MacGameFix#333); it replaces this proxy's
 *    earlier timing-based throttle, which let some no-op calls through and
 *    could delay a real one. Two guards from that earlier approach remain:
 *    identical ClipCursor calls made within 250 ms are dropped, and a
 *    PeekMessageA drain ends after 16 consecutive cursor messages. Rendering
 *    is not touched. Proton fixes the cause in the server itself
 *    (ValveSoftware/wine cb7dbb5605, Paul Gofman).
 *
 * 3. Graphics settings locked to Low / "exceeds recommended settings" revert
 *    (ATHENA_AOT3_GPU_TIER_FIX=1, default ON):
 *    D3DMetal reports VendorId=0x1002 ("AMD Compatibility Mode") with real
 *    unified VRAM, but macOS has no amdadlx64.dll. Katana's GPU tier check
 *    (get_gpu_tier) sees VendorId=0x1002, reads 0.0 TFLOPS from ADLX, fails
 *    every tier threshold, and falls back to Tier 0 (clamping all 19 settings
 *    to Low / FSR Performance). Mapping D3DMetal's generic compatibility string
 *    into the engine's own AMD tier table based on real DedicatedVideoMemory
 *    (>= 12 GB -> "AMD Radeon RX 6900 XT" High/unlocked; 8-12 GB -> "AMD Radeon
 *    RX 6700 XT" Medium) keeps VendorId=0x1002 intact while unlocking High,
 *    Custom, and Native AA settings. Also guards CreateDXGIFactory(IDXGIFactory6)
 *    and IDXGIAdapter3::QueryVideoMemoryInfo against driver fallback failures.
 *
 * 4. 192k-PSO pre-warm memory bloat (asset/shader/pso.bin)
 *    (ATHENA_AOT3_SKIP_PSO_BIN=1, default ON):
 *    Katana pre-compiles ~192,793 PSOs from asset/shader/pso.bin at startup,
 *    inflating unified memory by ~4.5-5.3 GB and triggering Metal's
 *    "AGX: exceeded compiled variants footprint limit" warning. The proxy hides
 *    pso.bin from the game: CreateFileW, CreateFileA, GetFileAttributesW,
 *    FindFirstFileW and FindFirstFileExW report ERROR_FILE_NOT_FOUND for it,
 *    and FindFirstFileW, FindFirstFileExW and FindNextFileW leave it out of
 *    directory listings. The engine then skips pre-warm and compiles only the
 *    PSOs it uses, on demand, with no game file changed or renamed on disk.
 *
 * 5. Post-battle exit hang in D3DMetal 4.0b3 command-queue worker
 *    (ATHENA_AOT3_COPY_QUEUE_FIX=1, default ON):
 *    D3DMetal 4.0b3's D3DMCommandQueueWorker::RunThread() stores its batch
 *    cursor as a uint16_t while comparing against a 64-bit std::vector size.
 *    Katana's sparse-tile worker thread calls ID3D12CommandQueue::Signal() on
 *    its COPY queue at ~350k+ calls/second. Whenever Metal 4 falls behind by
 *    >180 ms (such as unmapping battle sparse tiles on exit), the worker swaps
 *    >=65,536 queued commands into its batch, nulls slots 0..65535, wraps its
 *    uint16_t index back to 0, and spins at 100% CPU forever skipping NULLs
 *    while never reaching the shutdown fence at index >=65536. Draining COPY
 *    queues every 4,096 submitted operations keeps D3DMetal's batch well below
 *    65,536 and lets the game exit cleanly.
 *
 * Carrier: original steam_api64.dll is preserved at steam_api64_real.dll and
 * all 1,046 Steamworks exports are forwarded via steam_api64.def.
 *
 * Optional opt-in diagnostics: set ATHENA_AOT3_LOG=1 to write C:\athena-aot3.log.
 *
 * The log writer, the vtable and import-table patch helpers, and the
 * IMMDevice::Activate refusal are adapted from MacGameFix's
 * godot-crossover-fix.c (runtime/proxies/buckshot/), and the SetCursorPos
 * check from its setcursorpos.c (MathiasKowoll/MacGameFix#333). Both are
 * GPL-3.0-or-later, https://github.com/MathiasKowoll/MacGameFix.
 *
 * Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#include <windows.h>
#include <dxgi1_4.h>
#include <dxgi1_6.h>
#include <d3d12.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <wchar.h>
#include <ctype.h>
#include <wctype.h>

#define ATHENA_AOT3_LOGFILE "C:\\athena-aot3.log"

#define GIB(n) ((UINT64)(n) << 30)

/* ---- Configuration & Optional Diagnostics -------------------------------- */

static CRITICAL_SECTION g_log_cs;
static DWORD g_start_tick;
static int g_log_enabled = 0;
static int g_audio_fix = 1;
static int g_cursor_fix = 1;
static int g_gpu_tier_fix = 1;
static int g_skip_pso_bin = 1;
static int g_copy_queue_fix = 1;

/* Reads an on/off environment variable. Unset keeps the default; a value that
 * starts with 0, n or f turns the flag off; anything else turns it on. */
static int env_flag(const char *name, int default_value)
{
    char value[32];
    DWORD length = GetEnvironmentVariableA(name, value, sizeof(value));
    if (length == 0 || length >= sizeof(value)) return default_value;
    if (value[0] == '0' || value[0] == 'n' || value[0] == 'N' ||
        value[0] == 'f' || value[0] == 'F')
    {
        return 0;
    }
    return 1;
}

static void logf_(const char *fmt, ...)
{
    if (!g_log_enabled) return;

    char message[512], line[640];
    va_list args;
    HANDLE file;
    DWORD written;
    int length;
    DWORD elapsed_ms = GetTickCount() - g_start_tick;

    va_start(args, fmt);
    length = vsnprintf(message, sizeof(message) - 2, fmt, args);
    va_end(args);
    if (length < 0) return;

    length = snprintf(line, sizeof(line), "[%6lu.%03lu][t=%04lx] %s\r\n",
                      (unsigned long)(elapsed_ms / 1000), (unsigned long)(elapsed_ms % 1000),
                      (unsigned long)GetCurrentThreadId(), message);
    if (length < 0) return;
    if ((size_t)length >= sizeof(line)) length = (int)(sizeof(line) - 1);

    EnterCriticalSection(&g_log_cs);
    file = CreateFileA(ATHENA_AOT3_LOGFILE, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                       NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file != INVALID_HANDLE_VALUE) {
        SetFilePointer(file, 0, NULL, FILE_END);
        WriteFile(file, line, (DWORD)length, &written, NULL);
        CloseHandle(file);
    }
    LeaveCriticalSection(&g_log_cs);
}

/* Keeps a hook on a hot path from flooding the log: true for the first `first`
 * occurrences, then for every `every`-th one (never again when `every` is 0). */
static int log_is_due(LONG occurrence, LONG first, LONG every)
{
    return occurrence <= first || (every > 0 && occurrence % every == 0);
}

/* ---- Safe Vtable & IAT Patching Helpers ---------------------------------- */

/* Slot of IUnknown::QueryInterface in every COM vtable. The interface-specific
 * slots below count on from it. */
#define UNKNOWN_QUERY_INTERFACE 0

static CRITICAL_SECTION g_patch_cs;

/* Points one vtable slot at a replacement, once; the original goes to *original. */
static int patch_slot(void *obj, int slot, void *replacement, void **original)
{
    if (!obj) return 0;
    void **vtbl = *(void ***)obj;
    if (!vtbl) return 0;
    EnterCriticalSection(&g_patch_cs);
    if (vtbl[slot] == replacement) { LeaveCriticalSection(&g_patch_cs); return 1; }
    if (*original && *original != vtbl[slot]) { LeaveCriticalSection(&g_patch_cs); return 0; }
    DWORD old_protect = 0;
    if (!VirtualProtect(&vtbl[slot], sizeof(void *), PAGE_READWRITE, &old_protect)) {
        LeaveCriticalSection(&g_patch_cs);
        return 0;
    }
    if (!*original) *original = vtbl[slot];
    vtbl[slot] = replacement;
    VirtualProtect(&vtbl[slot], sizeof(void *), old_protect, &old_protect);
    LeaveCriticalSection(&g_patch_cs);
    return 1;
}

/* Rewrites one function that `module` imports from `dll`, in the module's own
 * import table. Returns the address it replaced, or NULL if there is no such import. */
static void *hook_iat_in_module(HMODULE module, const char *dll, const char *function,
                                void *replacement)
{
    if (!module) return NULL;
    char *base = (char *)module;
    IMAGE_DOS_HEADER *dos = (IMAGE_DOS_HEADER *)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return NULL;
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return NULL;
    DWORD rva = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress;
    if (!rva) return NULL;

    for (IMAGE_IMPORT_DESCRIPTOR *import = (IMAGE_IMPORT_DESCRIPTOR *)(base + rva);
         import->Name; ++import)
    {
        if (lstrcmpiA(base + import->Name, dll) != 0) continue;
        if (!import->OriginalFirstThunk) continue;
        IMAGE_THUNK_DATA *orig = (IMAGE_THUNK_DATA *)(base + import->OriginalFirstThunk);
        IMAGE_THUNK_DATA *iat = (IMAGE_THUNK_DATA *)(base + import->FirstThunk);
        for (; orig->u1.AddressOfData; ++orig, ++iat) {
            if (IMAGE_SNAP_BY_ORDINAL(orig->u1.Ordinal)) continue;
            IMAGE_IMPORT_BY_NAME *by_name = (IMAGE_IMPORT_BY_NAME *)(base + orig->u1.AddressOfData);
            if (lstrcmpiA((const char *)by_name->Name, function) != 0) continue;
            DWORD old_protect = 0;
            if (!VirtualProtect(&iat->u1.Function, sizeof(void *), PAGE_READWRITE, &old_protect))
                continue;
            void *previous = (void *)(ULONG_PTR)iat->u1.Function;
            iat->u1.Function = (ULONG_PTR)replacement;
            VirtualProtect(&iat->u1.Function, sizeof(void *), old_protect, &old_protect);
            return previous;
        }
    }
    return NULL;
}

/* ---- 1. WASAPI / Spatial Audio Fix --------------------------------------- */

static const GUID CLSID_MMDeviceEnumerator_ =
    {0xBCDE0395, 0xE52F, 0x467C, {0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E}};
static const GUID IID_IAudioClient3_ =
    {0x7ED4EE07, 0x8E67, 0x4CD4, {0x8C, 0x1A, 0x2B, 0x7A, 0x59, 0x87, 0xAD, 0x42}};
static const GUID IID_ISpatialAudioClient_ =
    {0xBBF8E066, 0xAAAA, 0x49BE, {0x9A, 0x4D, 0xFD, 0x2A, 0x85, 0x8E, 0xA2, 0x7F}};
static const GUID IID_ISpatialAudioClient2_ =
    {0xCAABE452, 0xA66A, 0x4BEE, {0xA9, 0x3E, 0xE3, 0x20, 0x46, 0x3F, 0x6A, 0x53}};

/* Vtable slots of IMMDeviceEnumerator and IMMDevice. */
#define ENUM_GET_DEFAULT_AUDIO_ENDPOINT 4
#define ENUM_GET_DEVICE                 5
#define DEVICE_ACTIVATE                 3

typedef HRESULT (WINAPI *PFN_CoCreateInstance)(const GUID *, void *, DWORD, const GUID *, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_GetDefaultAudioEndpoint)(void *, int, int, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_GetDevice)(void *, const WCHAR *, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_Activate)(void *, const GUID *, DWORD, void *, void **);

static PFN_CoCreateInstance real_CoCreateInstance;
static PFN_GetDefaultAudioEndpoint real_GetDefaultAudioEndpoint;
static PFN_GetDevice real_GetDevice;
static PFN_Activate real_Activate;
static volatile LONG g_audio_refusals = 0;

static HRESULT STDMETHODCALLTYPE hook_Activate(void *self, const GUID *iid, DWORD ctx,
                                               void *params, void **out)
{
    if (g_audio_fix && iid &&
        (memcmp(iid, &IID_ISpatialAudioClient_, sizeof(GUID)) == 0 ||
         memcmp(iid, &IID_ISpatialAudioClient2_, sizeof(GUID)) == 0 ||
         memcmp(iid, &IID_IAudioClient3_, sizeof(GUID)) == 0))
    {
        if (out) *out = NULL;
        if (log_is_due(InterlockedIncrement(&g_audio_refusals), 16, 0)) {
            logf_("AUDIO refused Spatial/IAudioClient3 -> E_NOINTERFACE");
        }
        return E_NOINTERFACE;
    }
    return real_Activate(self, iid, ctx, params, out);
}

static void wrap_audio_device(void *dev)
{
    if (dev) patch_slot(dev, DEVICE_ACTIVATE, (void *)hook_Activate, (void **)&real_Activate);
}

static HRESULT STDMETHODCALLTYPE hook_GetDefaultAudioEndpoint(void *self, int flow, int role, void **dev)
{
    HRESULT hr = real_GetDefaultAudioEndpoint(self, flow, role, dev);
    if (SUCCEEDED(hr) && dev && *dev) wrap_audio_device(*dev);
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_GetDevice(void *self, const WCHAR *id, void **dev)
{
    HRESULT hr = real_GetDevice(self, id, dev);
    if (SUCCEEDED(hr) && dev && *dev) wrap_audio_device(*dev);
    return hr;
}

static HRESULT WINAPI hook_CoCreateInstance(const GUID *clsid, void *outer, DWORD ctx,
                                            const GUID *iid, void **out)
{
    HRESULT hr = real_CoCreateInstance(clsid, outer, ctx, iid, out);
    if (SUCCEEDED(hr) && out && *out && clsid &&
        memcmp(clsid, &CLSID_MMDeviceEnumerator_, sizeof(GUID)) == 0)
    {
        int endpoint_patched = patch_slot(*out, ENUM_GET_DEFAULT_AUDIO_ENDPOINT,
                                          (void *)hook_GetDefaultAudioEndpoint,
                                          (void **)&real_GetDefaultAudioEndpoint);
        int device_patched = patch_slot(*out, ENUM_GET_DEVICE,
                                        (void *)hook_GetDevice, (void **)&real_GetDevice);
        logf_("AUDIO wrapped MMDeviceEnumerator (GetDefaultAudioEndpoint=%d GetDevice=%d)",
              endpoint_patched, device_patched);
    }
    return hr;
}

/* ---- 2. USER32 Cursor-Message Storm Deadlock Fix ------------------------- */

/* An identical ClipCursor call this soon after the last one is dropped. */
#define CLIP_REPEAT_WINDOW_MS   250
/* Consecutive cursor messages one PeekMessageA drain may remove before a call
 * reports an empty queue, which lets the game's message loop return. */
#define CURSOR_MSG_STREAK_LIMIT 16

typedef BOOL (WINAPI *PFN_PeekMessageA)(LPMSG, HWND, UINT, UINT, UINT);
typedef BOOL (WINAPI *PFN_ClipCursor)(const RECT *);
typedef BOOL (WINAPI *PFN_SetCursorPos)(int, int);

static PFN_PeekMessageA real_PeekMessageA;
static PFN_ClipCursor   real_ClipCursor;
static PFN_SetCursorPos real_SetCursorPos;

/* What the last ClipCursor call that reached USER32 asked for. */
enum { LAST_CLIP_UNKNOWN, LAST_CLIP_RELEASED, LAST_CLIP_RECT };

static _Thread_local LONG g_cursor_msg_streak = 0;
static volatile LONG g_storm_breaks = 0;
static volatile LONG g_clip_suppressed = 0;
static volatile LONG g_setpos_skipped = 0;
static CRITICAL_SECTION g_clip_cs;
static int   g_last_clip = LAST_CLIP_UNKNOWN;
static RECT  g_last_clip_rect;
static DWORD g_last_clip_tick = 0;

static BOOL WINAPI hook_ClipCursor(const RECT *rect)
{
    if (g_cursor_fix) {
        DWORD now = GetTickCount();
        EnterCriticalSection(&g_clip_cs);
        int repeats_last = rect
            ? (g_last_clip == LAST_CLIP_RECT && memcmp(rect, &g_last_clip_rect, sizeof(RECT)) == 0)
            : (g_last_clip == LAST_CLIP_RELEASED);
        int suppress = repeats_last && (now - g_last_clip_tick) < CLIP_REPEAT_WINDOW_MS;
        LeaveCriticalSection(&g_clip_cs);
        if (suppress) {
            LONG suppressed = InterlockedIncrement(&g_clip_suppressed);
            if (log_is_due(suppressed, 3, 10000)) {
                logf_("CURSOR suppressed duplicate ClipCursor #%ld (rect=%s)",
                      (long)suppressed, rect ? "RECT" : "NULL");
            }
            return TRUE;
        }
        BOOL ok = real_ClipCursor(rect);
        if (ok) {
            EnterCriticalSection(&g_clip_cs);
            g_last_clip_tick = now;
            if (rect) { g_last_clip = LAST_CLIP_RECT; g_last_clip_rect = *rect; }
            else      { g_last_clip = LAST_CLIP_RELEASED; }
            LeaveCriticalSection(&g_clip_cs);
        }
        return ok;
    }
    return real_ClipCursor(rect);
}

/* A call that would not move the cursor is not made: nothing would change, and
 * the WM_MOUSEMOVE Wine's server queues for it is what keeps the game's message
 * loop from ending. Adapted from MacGameFix's setcursorpos.c
 * (MathiasKowoll/MacGameFix#333, GPL-3.0-or-later). */
static BOOL WINAPI hook_SetCursorPos(int x, int y)
{
    if (g_cursor_fix) {
        POINT current;
        if (GetCursorPos(&current) && current.x == x && current.y == y) {
            LONG skipped = InterlockedIncrement(&g_setpos_skipped);
            if (log_is_due(skipped, 3, 10000)) {
                logf_("CURSOR skipped no-op SetCursorPos(%d,%d) #%ld", x, y, (long)skipped);
            }
            return TRUE;
        }
    }
    return real_SetCursorPos(x, y);
}

static BOOL WINAPI hook_PeekMessageA(LPMSG msg, HWND hwnd, UINT filter_min, UINT filter_max,
                                     UINT remove_flags)
{
    BOOL found = real_PeekMessageA(msg, hwnd, filter_min, filter_max, remove_flags);
    if (!g_cursor_fix) return found;

    if (!found) {
        g_cursor_msg_streak = 0;
        return FALSE;
    }

    UINT message = msg ? msg->message : 0;
    int is_cursor_msg = (message == WM_MOUSEMOVE || message == WM_SETCURSOR ||
                         message == WM_NCMOUSEMOVE);
    if (!is_cursor_msg) {
        /* Never drop non-cursor messages (WM_SIZE, WM_WINDOWPOSCHANGED, input, etc.). */
        g_cursor_msg_streak = 0;
        return TRUE;
    }

    if (!(remove_flags & PM_REMOVE)) {
        return TRUE;
    }

    LONG streak = ++g_cursor_msg_streak;
    if (streak > CURSOR_MSG_STREAK_LIMIT) {
        LONG breaks = InterlockedIncrement(&g_storm_breaks);
        if (log_is_due(breaks, 5, 500)) {
            logf_("CURSOR broke PeekMessageA storm #%ld (streak=%ld msg=0x%04x)",
                  (long)breaks, (long)streak, message);
        }
        g_cursor_msg_streak = 0;
        return FALSE;
    }
    return TRUE;
}

/* ---- 3. GPU Tier & VRAM Budget Fix --------------------------------------- */

#define AMD_VENDOR_ID 0x1002u

static const GUID IID_IDXGIAdapter1_ =
    {0x29038F61, 0x3839, 0x4626, {0x91, 0xFD, 0x08, 0x68, 0x79, 0x01, 0x1A, 0x05}};
static const GUID IID_IDXGIAdapter3_ =
    {0x645967A4, 0x1392, 0x4310, {0xA7, 0x98, 0x80, 0x53, 0xCE, 0x3E, 0x93, 0xFD}};
static const GUID IID_IDXGIFactory6_ =
    {0xC1B6694F, 0xFF09, 0x44A9, {0xB0, 0x3C, 0x77, 0x90, 0x0A, 0x0A, 0x1D, 0x17}};

/* Vtable slots of the DXGI adapter and factory interfaces. */
#define ADAPTER_GET_DESC                        8
#define ADAPTER1_GET_DESC1                      10
#define ADAPTER3_QUERY_VIDEO_MEMORY_INFO        14
#define FACTORY_ENUM_ADAPTERS                   7
#define FACTORY1_ENUM_ADAPTERS1                 12
#define FACTORY6_ENUM_ADAPTER_BY_GPU_PREFERENCE 29

typedef HRESULT (WINAPI *PFN_CreateDXGIFactory)(REFIID, void **);
typedef HRESULT (WINAPI *PFN_CreateDXGIFactory1)(REFIID, void **);
typedef HRESULT (WINAPI *PFN_CreateDXGIFactory2)(UINT, REFIID, void **);
typedef HRESULT (WINAPI *PFN_D3D12CreateDevice)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_QueryInterface)(IUnknown *, REFIID, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_EnumAdapters)(IDXGIFactory *, UINT, IDXGIAdapter **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_EnumAdapters1)(IDXGIFactory1 *, UINT, IDXGIAdapter1 **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_EnumAdapterByGpuPreference)(
    IDXGIFactory6 *, UINT, DXGI_GPU_PREFERENCE, REFIID, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_AdapterGetDesc)(IDXGIAdapter *, DXGI_ADAPTER_DESC *);
typedef HRESULT (STDMETHODCALLTYPE *PFN_AdapterGetDesc1)(IDXGIAdapter1 *, DXGI_ADAPTER_DESC1 *);
typedef HRESULT (STDMETHODCALLTYPE *PFN_QueryVideoMemoryInfo)(
    IDXGIAdapter3 *, UINT, DXGI_MEMORY_SEGMENT_GROUP, DXGI_QUERY_VIDEO_MEMORY_INFO *);

static PFN_CreateDXGIFactory  real_CreateDXGIFactory;
static PFN_CreateDXGIFactory1 real_CreateDXGIFactory1;
static PFN_CreateDXGIFactory2 real_CreateDXGIFactory2;
static PFN_D3D12CreateDevice  real_D3D12CreateDevice;
static PFN_QueryInterface     real_FactoryQueryInterface;
static PFN_EnumAdapters       real_EnumAdapters;
static PFN_EnumAdapters1      real_EnumAdapters1;
static PFN_EnumAdapterByGpuPreference real_EnumAdapterByGpuPreference;
static PFN_QueryInterface     real_AdapterQueryInterface;
static PFN_AdapterGetDesc     real_AdapterGetDesc;
static PFN_AdapterGetDesc1    real_AdapterGetDesc1;
static PFN_QueryVideoMemoryInfo real_QueryVideoMemoryInfo;
static volatile LONG g_adapter_renames = 0;

/* The video memory budget to report when the driver gives none: three quarters
 * of physical memory, or 16 GiB when that cannot be read or is under 8 GiB. */
static UINT64 get_unified_gpu_budget_bytes(void)
{
    MEMORYSTATUSEX memory;
    memset(&memory, 0, sizeof(memory));
    memory.dwLength = sizeof(memory);
    if (GlobalMemoryStatusEx(&memory) && memory.ullTotalPhys >= GIB(8)) {
        return (memory.ullTotalPhys * 3ULL) / 4ULL;
    }
    return GIB(16);
}

/* The adapter name from Katana's own AMD tier table that matches this much
 * video memory, or NULL when the engine's lowest tier is the right one. */
static const WCHAR *katana_tier_adapter_name(SIZE_T vram_bytes)
{
    if (vram_bytes >= GIB(12)) return L"AMD Radeon RX 6900 XT";
    if (vram_bytes >= GIB(8))  return L"AMD Radeon RX 6700 XT";
    return NULL;
}

/* Replaces D3DMetal's "AMD Compatibility Mode" adapter name with one Katana
 * can place in a tier. The vendor ID and memory figures are left as reported. */
static void rename_compatibility_adapter(WCHAR *description, size_t capacity,
                                         UINT vendor_id, SIZE_T vram_bytes)
{
    if (!g_gpu_tier_fix || !description) return;
    if (vendor_id != AMD_VENDOR_ID || !wcsstr(description, L"Compatibility Mode")) return;

    const WCHAR *tier_name = katana_tier_adapter_name(vram_bytes);
    if (!tier_name) return;

    wcsncpy(description, tier_name, capacity - 1);
    description[capacity - 1] = 0;
    if (log_is_due(InterlockedIncrement(&g_adapter_renames), 4, 0)) {
        char name_utf8[128];
        WideCharToMultiByte(CP_UTF8, 0, description, -1, name_utf8, sizeof(name_utf8), NULL, NULL);
        logf_("GPU_TIER mapped 'AMD Compatibility Mode' (%llu MB) -> '%s'",
              (unsigned long long)(vram_bytes / (1024 * 1024)), name_utf8);
    }
}

static HRESULT STDMETHODCALLTYPE hook_AdapterGetDesc(IDXGIAdapter *self, DXGI_ADAPTER_DESC *desc)
{
    HRESULT hr = real_AdapterGetDesc(self, desc);
    if (SUCCEEDED(hr) && desc) {
        rename_compatibility_adapter(desc->Description, ARRAYSIZE(desc->Description),
                                     desc->VendorId, desc->DedicatedVideoMemory);
    }
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_AdapterGetDesc1(IDXGIAdapter1 *self, DXGI_ADAPTER_DESC1 *desc)
{
    HRESULT hr = real_AdapterGetDesc1(self, desc);
    if (SUCCEEDED(hr) && desc) {
        rename_compatibility_adapter(desc->Description, ARRAYSIZE(desc->Description),
                                     desc->VendorId, desc->DedicatedVideoMemory);
    }
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_QueryVideoMemoryInfo(
    IDXGIAdapter3 *self, UINT node, DXGI_MEMORY_SEGMENT_GROUP group,
    DXGI_QUERY_VIDEO_MEMORY_INFO *info)
{
    HRESULT hr = real_QueryVideoMemoryInfo(self, node, group, info);
    if (!g_gpu_tier_fix || group != DXGI_MEMORY_SEGMENT_GROUP_LOCAL || !info) return hr;
    if (SUCCEEDED(hr) && info->Budget != 0) return hr;

    /* The driver reported no local budget: supply the unified-memory one. */
    UINT64 budget = get_unified_gpu_budget_bytes();
    if (FAILED(hr)) memset(info, 0, sizeof(*info));
    info->Budget = budget;
    if (info->AvailableForReservation < budget / 2) {
        info->AvailableForReservation = budget / 2;
    }
    return S_OK;
}

static void patch_adapter1(void *adapter1)
{
    patch_slot(adapter1, ADAPTER1_GET_DESC1,
               (void *)hook_AdapterGetDesc1, (void **)&real_AdapterGetDesc1);
}

static void patch_adapter3(void *adapter3)
{
    patch_slot(adapter3, ADAPTER3_QUERY_VIDEO_MEMORY_INFO,
               (void *)hook_QueryVideoMemoryInfo, (void **)&real_QueryVideoMemoryInfo);
}

/* Asks `obj` for the interface `iid` and applies `patch` to it. Calls the saved
 * QueryInterface when one has been captured, bypassing the hook in slot 0. */
static void patch_interface(void *obj, PFN_QueryInterface real_query_interface,
                            const GUID *iid, void (*patch)(void *))
{
    void *iface = NULL;
    HRESULT hr = real_query_interface
        ? real_query_interface((IUnknown *)obj, iid, &iface)
        : IUnknown_QueryInterface((IUnknown *)obj, iid, &iface);
    if (SUCCEEDED(hr) && iface) {
        patch(iface);
        IUnknown_Release((IUnknown *)iface);
    }
}

static HRESULT STDMETHODCALLTYPE hook_AdapterQueryInterface(IUnknown *self, REFIID riid, void **out)
{
    HRESULT hr = real_AdapterQueryInterface(self, riid, out);
    if (SUCCEEDED(hr) && out && *out && riid) {
        if (memcmp(riid, &IID_IDXGIAdapter3_, sizeof(GUID)) == 0) {
            patch_adapter3(*out);
        } else if (memcmp(riid, &IID_IDXGIAdapter1_, sizeof(GUID)) == 0) {
            patch_adapter1(*out);
        }
    }
    return hr;
}

static void wrap_adapter(void *adapter)
{
    if (!adapter) return;
    patch_slot(adapter, UNKNOWN_QUERY_INTERFACE,
               (void *)hook_AdapterQueryInterface, (void **)&real_AdapterQueryInterface);
    patch_slot(adapter, ADAPTER_GET_DESC,
               (void *)hook_AdapterGetDesc, (void **)&real_AdapterGetDesc);
    patch_interface(adapter, real_AdapterQueryInterface, &IID_IDXGIAdapter1_, patch_adapter1);
    patch_interface(adapter, real_AdapterQueryInterface, &IID_IDXGIAdapter3_, patch_adapter3);
}

static void wrap_factory(void *factory);

static HRESULT STDMETHODCALLTYPE hook_EnumAdapters(IDXGIFactory *self, UINT idx, IDXGIAdapter **out)
{
    HRESULT hr = real_EnumAdapters(self, idx, out);
    if (SUCCEEDED(hr) && out && *out) wrap_adapter(*out);
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_EnumAdapters1(IDXGIFactory1 *self, UINT idx, IDXGIAdapter1 **out)
{
    HRESULT hr = real_EnumAdapters1(self, idx, out);
    if (SUCCEEDED(hr) && out && *out) wrap_adapter(*out);
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_EnumAdapterByGpuPreference(
    IDXGIFactory6 *self, UINT idx, DXGI_GPU_PREFERENCE pref, REFIID riid, void **out)
{
    HRESULT hr = real_EnumAdapterByGpuPreference(self, idx, pref, riid, out);
    if (SUCCEEDED(hr) && out && *out) wrap_adapter(*out);
    return hr;
}

static const GUID IID_IDXGIFactory_ =
    {0x7B7166EC, 0x21C7, 0x44AE, {0xB2, 0x1A, 0xC9, 0xAE, 0x32, 0x1A, 0xE3, 0x69}};
static const GUID IID_IDXGIFactory1_ =
    {0x770AAE78, 0xF26F, 0x4DBA, {0xA8, 0x29, 0x25, 0x3C, 0x83, 0xD1, 0xB3, 0x87}};
static const GUID IID_IDXGIFactory2_ =
    {0x50C83A1C, 0xE072, 0x4C48, {0x87, 0xB0, 0x36, 0x30, 0xFA, 0x36, 0xA6, 0xD0}};
static const GUID IID_IDXGIFactory3_ =
    {0x25483823, 0xCD46, 0x4C7D, {0x86, 0xCA, 0x47, 0xAA, 0x95, 0xB8, 0x37, 0xBD}};
static const GUID IID_IDXGIFactory4_ =
    {0x1BC6EA02, 0xEF36, 0x464F, {0xBF, 0x0C, 0x21, 0xCA, 0x39, 0xE5, 0x16, 0x8A}};
static const GUID IID_IDXGIFactory5_ =
    {0x7632E1F5, 0xEE65, 0x4DCA, {0x87, 0xFD, 0x84, 0xCD, 0x75, 0xF8, 0x83, 0x8D}};
static const GUID IID_IDXGIFactory7_ =
    {0xA4966EED, 0x76DB, 0x44DA, {0x84, 0xC1, 0xEE, 0x9A, 0x7A, 0xFB, 0x20, 0xA8}};

static int is_dxgi_factory_iid(REFIID riid)
{
    if (!riid) return 0;
    return memcmp(riid, &IID_IDXGIFactory_, sizeof(GUID)) == 0
        || memcmp(riid, &IID_IDXGIFactory1_, sizeof(GUID)) == 0
        || memcmp(riid, &IID_IDXGIFactory2_, sizeof(GUID)) == 0
        || memcmp(riid, &IID_IDXGIFactory3_, sizeof(GUID)) == 0
        || memcmp(riid, &IID_IDXGIFactory4_, sizeof(GUID)) == 0
        || memcmp(riid, &IID_IDXGIFactory5_, sizeof(GUID)) == 0
        || memcmp(riid, &IID_IDXGIFactory6_, sizeof(GUID)) == 0
        || memcmp(riid, &IID_IDXGIFactory7_, sizeof(GUID)) == 0;
}

static HRESULT STDMETHODCALLTYPE hook_FactoryQueryInterface(IUnknown *self, REFIID riid, void **out)
{
    HRESULT hr = real_FactoryQueryInterface(self, riid, out);
    if (SUCCEEDED(hr) && out && *out && *out != (void *)self && is_dxgi_factory_iid(riid)) {
        wrap_factory(*out);
    }
    return hr;
}

static void patch_factory1(void *factory1)
{
    patch_slot(factory1, FACTORY1_ENUM_ADAPTERS1,
               (void *)hook_EnumAdapters1, (void **)&real_EnumAdapters1);
}

static void patch_factory6(void *factory6)
{
    patch_slot(factory6, FACTORY6_ENUM_ADAPTER_BY_GPU_PREFERENCE,
               (void *)hook_EnumAdapterByGpuPreference,
               (void **)&real_EnumAdapterByGpuPreference);
}

static void wrap_factory(void *factory)
{
    if (!factory) return;
    patch_slot(factory, UNKNOWN_QUERY_INTERFACE,
               (void *)hook_FactoryQueryInterface, (void **)&real_FactoryQueryInterface);
    patch_slot(factory, FACTORY_ENUM_ADAPTERS,
               (void *)hook_EnumAdapters, (void **)&real_EnumAdapters);
    patch_interface(factory, real_FactoryQueryInterface, &IID_IDXGIFactory1_, patch_factory1);
    patch_interface(factory, real_FactoryQueryInterface, &IID_IDXGIFactory6_, patch_factory6);
}

static HRESULT WINAPI hook_CreateDXGIFactory(REFIID riid, void **out)
{
    HRESULT hr = real_CreateDXGIFactory(riid, out);
    if (FAILED(hr) && g_gpu_tier_fix) {
        if (real_CreateDXGIFactory1) hr = real_CreateDXGIFactory1(riid, out);
        if (FAILED(hr) && real_CreateDXGIFactory2) hr = real_CreateDXGIFactory2(0, riid, out);
    }
    if (SUCCEEDED(hr) && out && *out) wrap_factory(*out);
    return hr;
}

static HRESULT WINAPI hook_CreateDXGIFactory1(REFIID riid, void **out)
{
    HRESULT hr = real_CreateDXGIFactory1(riid, out);
    if (SUCCEEDED(hr) && out && *out) wrap_factory(*out);
    return hr;
}

static HRESULT WINAPI hook_CreateDXGIFactory2(UINT flags, REFIID riid, void **out)
{
    HRESULT hr = real_CreateDXGIFactory2(flags, riid, out);
    if (SUCCEEDED(hr) && out && *out) wrap_factory(*out);
    return hr;
}

static void wrap_d3d12_device_for_copy_queue(void *device); /* fix 5, below */

/* Shared by fixes 3 and 5; install_d3d12_create_device_hook() puts it in place. */
static HRESULT WINAPI hook_D3D12CreateDevice(IUnknown *adapter, D3D_FEATURE_LEVEL min_level,
                                             REFIID riid, void **out)
{
    if (adapter && g_gpu_tier_fix) wrap_adapter(adapter);
    HRESULT hr = real_D3D12CreateDevice(adapter, min_level, riid, out);
    if (g_copy_queue_fix && SUCCEEDED(hr) && out && *out) {
        wrap_d3d12_device_for_copy_queue(*out);
    }
    return hr;
}

/* ---- 4. pso.bin Pre-Warm Skip -------------------------------------------- */

/* The engine skips pre-warm when asset/shader/pso.bin is absent, so these hooks
 * hide that one file: opening or stat-ing it fails with ERROR_FILE_NOT_FOUND,
 * and directory listings pass over it. The file on disk is never touched. */

typedef HANDLE (WINAPI *PFN_CreateFileW)(
    LPCWSTR, DWORD, DWORD, LPSECURITY_ATTRIBUTES, DWORD, DWORD, HANDLE);
typedef HANDLE (WINAPI *PFN_CreateFileA)(
    LPCSTR, DWORD, DWORD, LPSECURITY_ATTRIBUTES, DWORD, DWORD, HANDLE);
typedef DWORD  (WINAPI *PFN_GetFileAttributesW)(LPCWSTR);
typedef HANDLE (WINAPI *PFN_FindFirstFileW)(LPCWSTR, LPWIN32_FIND_DATAW);
typedef HANDLE (WINAPI *PFN_FindFirstFileExW)(
    LPCWSTR, FINDEX_INFO_LEVELS, LPVOID, FINDEX_SEARCH_OPS, LPVOID, DWORD);
typedef BOOL   (WINAPI *PFN_FindNextFileW)(HANDLE, LPWIN32_FIND_DATAW);

static PFN_CreateFileW        real_CreateFileW;
static PFN_CreateFileA        real_CreateFileA;
static PFN_GetFileAttributesW real_GetFileAttributesW;
static PFN_FindFirstFileW     real_FindFirstFileW;
static PFN_FindFirstFileExW   real_FindFirstFileExW;
static PFN_FindNextFileW      real_FindNextFileW;
static volatile LONG g_pso_bin_refusals = 0;

static const WCHAR PSO_BIN_NAME_W[] = L"pso.bin";
static const char  PSO_BIN_NAME_A[] = "pso.bin";
#define PSO_BIN_NAME_LEN (ARRAYSIZE(PSO_BIN_NAME_A) - 1)

/* True when the path's file name is pso.bin, in any letter case: "...\pso.bin",
 * ".../pso.bin" or a bare "pso.bin". */
static int is_pso_bin_path_w(LPCWSTR path)
{
    if (!path) return 0;
    size_t length = wcslen(path);
    if (length < PSO_BIN_NAME_LEN) return 0;
    const WCHAR *name = path + (length - PSO_BIN_NAME_LEN);
    if (name != path && name[-1] != L'\\' && name[-1] != L'/') return 0;
    for (size_t i = 0; i < PSO_BIN_NAME_LEN; i++) {
        if (towlower(name[i]) != PSO_BIN_NAME_W[i]) return 0;
    }
    return 1;
}

static int is_pso_bin_path_a(LPCSTR path)
{
    if (!path) return 0;
    size_t length = strlen(path);
    if (length < PSO_BIN_NAME_LEN) return 0;
    const char *name = path + (length - PSO_BIN_NAME_LEN);
    if (name != path && name[-1] != '\\' && name[-1] != '/') return 0;
    for (size_t i = 0; i < PSO_BIN_NAME_LEN; i++) {
        if (tolower((unsigned char)name[i]) != PSO_BIN_NAME_A[i]) return 0;
    }
    return 1;
}

/* Records a refused request for pso.bin and sets the error the caller will read. */
static void refuse_pso_bin(const char *api)
{
    if (log_is_due(InterlockedIncrement(&g_pso_bin_refusals), 8, 0)) {
        logf_("PSO_SKIP refused %s(pso.bin) -> ERROR_FILE_NOT_FOUND", api);
    }
    SetLastError(ERROR_FILE_NOT_FOUND);
}

/* Moves `entry` on to the next directory entry that is not pso.bin. FALSE when
 * the listing has no more entries. */
static BOOL next_visible_entry(HANDLE find, LPWIN32_FIND_DATAW entry)
{
    while (real_FindNextFileW && real_FindNextFileW(find, entry)) {
        if (!is_pso_bin_path_w(entry->cFileName)) return TRUE;
    }
    return FALSE;
}

/* For a listing that opens on pso.bin: starts it at the next visible entry
 * instead, or closes it and reports no match when pso.bin was the only one. */
static HANDLE skip_leading_pso_bin(HANDLE find, LPWIN32_FIND_DATAW entry)
{
    if (find == INVALID_HANDLE_VALUE || !entry || !is_pso_bin_path_w(entry->cFileName)) {
        return find;
    }
    if (next_visible_entry(find, entry)) return find;
    FindClose(find);
    SetLastError(ERROR_FILE_NOT_FOUND);
    return INVALID_HANDLE_VALUE;
}

static HANDLE WINAPI hook_CreateFileW(
    LPCWSTR name, DWORD access, DWORD share, LPSECURITY_ATTRIBUTES security,
    DWORD disposition, DWORD flags, HANDLE template_file)
{
    if (g_skip_pso_bin && is_pso_bin_path_w(name)) {
        refuse_pso_bin("CreateFileW");
        return INVALID_HANDLE_VALUE;
    }
    return real_CreateFileW(name, access, share, security, disposition, flags, template_file);
}

static HANDLE WINAPI hook_CreateFileA(
    LPCSTR name, DWORD access, DWORD share, LPSECURITY_ATTRIBUTES security,
    DWORD disposition, DWORD flags, HANDLE template_file)
{
    if (g_skip_pso_bin && is_pso_bin_path_a(name)) {
        refuse_pso_bin("CreateFileA");
        return INVALID_HANDLE_VALUE;
    }
    return real_CreateFileA(name, access, share, security, disposition, flags, template_file);
}

static DWORD WINAPI hook_GetFileAttributesW(LPCWSTR name)
{
    if (g_skip_pso_bin && is_pso_bin_path_w(name)) {
        refuse_pso_bin("GetFileAttributesW");
        return INVALID_FILE_ATTRIBUTES;
    }
    return real_GetFileAttributesW(name);
}

static HANDLE WINAPI hook_FindFirstFileW(LPCWSTR name, LPWIN32_FIND_DATAW data)
{
    if (g_skip_pso_bin && is_pso_bin_path_w(name)) {
        refuse_pso_bin("FindFirstFileW");
        return INVALID_HANDLE_VALUE;
    }
    HANDLE find = real_FindFirstFileW(name, data);
    return g_skip_pso_bin ? skip_leading_pso_bin(find, data) : find;
}

static HANDLE WINAPI hook_FindFirstFileExW(
    LPCWSTR name, FINDEX_INFO_LEVELS info_level, LPVOID data,
    FINDEX_SEARCH_OPS search_op, LPVOID filter, DWORD flags)
{
    if (g_skip_pso_bin && is_pso_bin_path_w(name)) {
        refuse_pso_bin("FindFirstFileExW");
        return INVALID_HANDLE_VALUE;
    }
    HANDLE find = real_FindFirstFileExW(name, info_level, data, search_op, filter, flags);
    /* Both of these levels fill a WIN32_FIND_DATAW. */
    if (g_skip_pso_bin && (info_level == FindExInfoStandard || info_level == FindExInfoBasic)) {
        return skip_leading_pso_bin(find, (LPWIN32_FIND_DATAW)data);
    }
    return find;
}

static BOOL WINAPI hook_FindNextFileW(HANDLE find, LPWIN32_FIND_DATAW data)
{
    BOOL found = real_FindNextFileW(find, data);
    if (g_skip_pso_bin && found && data && is_pso_bin_path_w(data->cFileName)) {
        found = next_visible_entry(find, data);
    }
    return found;
}

/* ---- 5. D3DMetal 4.0b3 COPY-Queue Overflow Fix --------------------------- */

/* D3DMetal 4.0b3's D3DMCommandQueueWorker::RunThread() indexes its command
 * batch with a uint16_t (max 65,535). Draining a COPY queue every 4,096
 * submitted operations (UpdateTileMappings, CopyTileMappings,
 * ExecuteCommandLists, Signal, Wait) keeps the worker's pending batch well
 * below 65,536 entries. That is a wide margin, not a hard bound: a drain that
 * times out lets the next 4,096 operations through, and other threads can keep
 * submitting while one of them drains. */
#define COPY_QUEUE_DRAIN_INTERVAL   4096u
#define COPY_QUEUE_DRAIN_TIMEOUT_MS 2000
#define MAX_TRACKED_COPY_QUEUES     32

_Static_assert((COPY_QUEUE_DRAIN_INTERVAL & (COPY_QUEUE_DRAIN_INTERVAL - 1)) == 0,
               "COPY_QUEUE_DRAIN_INTERVAL must be a power of two");

/* Slot of `method` in the vtable of the COM interface `iface`. */
#define VTBL_SLOT(iface, method) ((int)(offsetof(iface##Vtbl, method) / sizeof(void *)))

static const GUID IID_ID3D12Device_ =
    {0x189819F1, 0x1DB6, 0x4B57, {0xBE, 0x54, 0x18, 0x21, 0x33, 0x9B, 0x85, 0xF7}};
static const GUID IID_ID3D12Fence_ =
    {0x0A753DCF, 0xC4D8, 0x4B91, {0xAD, 0xF6, 0xBE, 0x5A, 0x60, 0xD9, 0x5A, 0x76}};

typedef HRESULT (STDMETHODCALLTYPE *PFN_CreateCommandQueue)(
    ID3D12Device *, const D3D12_COMMAND_QUEUE_DESC *, REFIID, void **);
typedef void (STDMETHODCALLTYPE *PFN_UpdateTileMappings)(
    ID3D12CommandQueue *,
    ID3D12Resource *,
    UINT,
    const D3D12_TILED_RESOURCE_COORDINATE *,
    const D3D12_TILE_REGION_SIZE *,
    ID3D12Heap *,
    UINT,
    const D3D12_TILE_RANGE_FLAGS *,
    const UINT *,
    const UINT *,
    D3D12_TILE_MAPPING_FLAGS);
typedef void (STDMETHODCALLTYPE *PFN_CopyTileMappings)(
    ID3D12CommandQueue *,
    ID3D12Resource *,
    const D3D12_TILED_RESOURCE_COORDINATE *,
    ID3D12Resource *,
    const D3D12_TILED_RESOURCE_COORDINATE *,
    const D3D12_TILE_REGION_SIZE *,
    D3D12_TILE_MAPPING_FLAGS);
typedef void (STDMETHODCALLTYPE *PFN_ExecuteCommandLists)(
    ID3D12CommandQueue *, UINT, ID3D12CommandList *const *);
typedef HRESULT (STDMETHODCALLTYPE *PFN_QueueSignal)(
    ID3D12CommandQueue *, ID3D12Fence *, UINT64);
typedef HRESULT (STDMETHODCALLTYPE *PFN_QueueWait)(
    ID3D12CommandQueue *, ID3D12Fence *, UINT64);

/* The hooked ID3D12CommandQueue methods. Each one queues work for the worker. */
typedef enum {
    COPY_OP_UPDATE_TILES,
    COPY_OP_COPY_TILES,
    COPY_OP_EXECUTE,
    COPY_OP_SIGNAL,
    COPY_OP_WAIT,
    COPY_OP_KINDS
} CopyQueueOp;

typedef enum {
    DRAIN_OK,        /* the worker caught up */
    DRAIN_TIMED_OUT, /* the worker was still behind after COPY_QUEUE_DRAIN_TIMEOUT_MS */
    DRAIN_FAILED     /* the wait could not be set up, so nothing was drained */
} DrainResult;

typedef struct {
    void *volatile queue;                /* NULL marks a free slot */
    volatile LONG ops;                   /* hooked calls since the queue was registered */
    volatile LONG by_kind[COPY_OP_KINDS]; /* the same, per method; counted only when logging */
    volatile LONG timeouts;
    volatile LONG failures;
} CopyQueueTracker;

static PFN_CreateCommandQueue  real_CreateCommandQueue;
static PFN_UpdateTileMappings  real_UpdateTileMappings;
static PFN_CopyTileMappings    real_CopyTileMappings;
static PFN_ExecuteCommandLists real_ExecuteCommandLists;
static PFN_QueueSignal         real_QueueSignal;
static PFN_QueueWait           real_QueueWait;

static CopyQueueTracker g_copy_queues[MAX_TRACKED_COPY_QUEUES];
/* Slots [0, g_copy_queue_slots_used) have been claimed at some point. */
static volatile LONG g_copy_queue_slots_used = 0;
static volatile LONG g_copy_queue_drains = 0;

static CopyQueueTracker *find_copy_queue(void *queue)
{
    LONG used = g_copy_queue_slots_used;
    for (LONG i = 0; i < used; i++) {
        if (g_copy_queues[i].queue == queue) return &g_copy_queues[i];
    }
    return NULL;
}

static void reset_copy_queue_counts(CopyQueueTracker *tracker)
{
    tracker->ops = 0;
    for (int kind = 0; kind < COPY_OP_KINDS; kind++) tracker->by_kind[kind] = 0;
    tracker->timeouts = 0;
    tracker->failures = 0;
}

/* Starts tracking a COPY queue that CreateCommandQueue has just made and not
 * yet handed to the game. Returns NULL when every slot is taken. */
static CopyQueueTracker *register_copy_queue(void *queue)
{
    /* A match here is a released COPY queue whose address the new one reuses. */
    CopyQueueTracker *tracker = find_copy_queue(queue);
    if (tracker) {
        reset_copy_queue_counts(tracker);
        return tracker;
    }
    for (LONG i = 0; i < MAX_TRACKED_COPY_QUEUES; i++) {
        tracker = &g_copy_queues[i];
        if (InterlockedCompareExchangePointer(&tracker->queue, queue, NULL) != NULL) continue;
        reset_copy_queue_counts(tracker);
        for (;;) {
            LONG used = g_copy_queue_slots_used;
            if (used > i) break;
            if (InterlockedCompareExchange(&g_copy_queue_slots_used, i + 1, used) == used) break;
        }
        return tracker;
    }
    return NULL;
}

/* Stops tracking `queue`. Nothing tells the proxy that a COPY queue has been
 * released, so a tracked address can come back as a queue of another type;
 * without this the proxy would drain a graphics queue as if it were the COPY
 * queue that used to live there. */
static void forget_copy_queue(void *queue)
{
    CopyQueueTracker *tracker = find_copy_queue(queue);
    if (!tracker) return;
    InterlockedCompareExchangePointer(&tracker->queue, NULL, queue);
    logf_("COPY_QUEUE forgot queue=%p (address reused by a queue of another type)", queue);
}

/* Blocks until `fence` reaches `value` or the drain timeout passes. */
static DrainResult wait_for_fence_value(ID3D12Fence *fence, UINT64 value)
{
    if (ID3D12Fence_GetCompletedValue(fence) >= value) return DRAIN_OK;

    HANDLE event = CreateEventA(NULL, FALSE, FALSE, NULL);
    if (!event) return DRAIN_FAILED;
    if (FAILED(ID3D12Fence_SetEventOnCompletion(fence, value, event))) {
        CloseHandle(event);
        return DRAIN_FAILED;
    }
    if (WaitForSingleObject(event, COPY_QUEUE_DRAIN_TIMEOUT_MS) == WAIT_OBJECT_0) {
        CloseHandle(event);
        return DRAIN_OK;
    }
    /* The fence still holds `event` and sets it once it completes. Closing it
     * here would free the handle value for reuse, and the fence could then set
     * an unrelated object of the game's. Leave it open: one handle per timeout. */
    return DRAIN_TIMED_OUT;
}

/* Queues a Signal on a fence made for the purpose and waits for it. Nothing
 * from it outlives the call, so the proxy keeps no reference on the device. */
static DrainResult drain_with_temporary_fence(ID3D12CommandQueue *queue)
{
    ID3D12Device *device = NULL;
    if (FAILED(ID3D12CommandQueue_GetDevice(queue, &IID_ID3D12Device_, (void **)&device)) ||
        !device)
    {
        return DRAIN_FAILED;
    }

    DrainResult result = DRAIN_FAILED;
    ID3D12Fence *fence = NULL;
    HRESULT hr = ID3D12Device_CreateFence(
        device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence_, (void **)&fence);
    if (SUCCEEDED(hr) && fence) {
        hr = real_QueueSignal
            ? real_QueueSignal(queue, fence, 1)
            : ID3D12CommandQueue_Signal(queue, fence, 1);
        if (SUCCEEDED(hr)) result = wait_for_fence_value(fence, 1);
        ID3D12Fence_Release(fence);
    }
    ID3D12Device_Release(device);
    return result;
}

/* Waits for D3DMetal's worker to work through everything queued so far. A hook
 * that has just queued a Signal passes its fence and value, and the wait is on
 * those; any other hook goes through a temporary fence. */
static DrainResult drain_copy_queue(ID3D12CommandQueue *queue,
                                    ID3D12Fence *signaled_fence, UINT64 signaled_value)
{
    return signaled_fence
        ? wait_for_fence_value(signaled_fence, signaled_value)
        : drain_with_temporary_fence(queue);
}

/* Counts a drain's outcome and logs it. A timeout is always logged: it is the
 * one sign that the worker's batch is growing, and at most one can happen per
 * timeout period on a thread. The other outcomes are rate-limited. */
static void report_drain(ID3D12CommandQueue *queue, CopyQueueTracker *tracker,
                         ULONG ops, DrainResult result)
{
    static const char *const outcome[] = {"ok", "TIMED OUT", "FAILED"};
    int due;
    switch (result) {
    case DRAIN_TIMED_OUT:
        InterlockedIncrement(&tracker->timeouts);
        due = 1;
        break;
    case DRAIN_FAILED:
        due = log_is_due(InterlockedIncrement(&tracker->failures), 8, 1000);
        break;
    default:
        due = log_is_due(InterlockedIncrement(&g_copy_queue_drains), 4, 1000);
        break;
    }
    if (!due) return;
    logf_("COPY_QUEUE drain %s queue=%p ops=%lu (upd=%ld copy=%ld exec=%ld sig=%ld wait=%ld) "
          "timeouts=%ld failures=%ld",
          outcome[result], (void *)queue, (unsigned long)ops,
          (long)tracker->by_kind[COPY_OP_UPDATE_TILES], (long)tracker->by_kind[COPY_OP_COPY_TILES],
          (long)tracker->by_kind[COPY_OP_EXECUTE], (long)tracker->by_kind[COPY_OP_SIGNAL],
          (long)tracker->by_kind[COPY_OP_WAIT],
          (long)tracker->timeouts, (long)tracker->failures);
}

/* The tail of every hook below: counts the call the hook has just forwarded
 * and, on every COPY_QUEUE_DRAIN_INTERVAL-th one, drains the queue. Queues of
 * other types share the hooked vtable and return at the lookup.
 * `signaled_fence` and `signaled_value` are what the call queued when it was a
 * Signal that succeeded, and NULL and 0 otherwise. */
static void after_copy_queue_op(ID3D12CommandQueue *queue, CopyQueueOp kind,
                                ID3D12Fence *signaled_fence, UINT64 signaled_value)
{
    CopyQueueTracker *tracker = find_copy_queue(queue);
    if (!tracker) return;
    if (g_log_enabled) InterlockedIncrement(&tracker->by_kind[kind]);
    /* Unsigned, so the count stays meaningful once it passes LONG_MAX. */
    ULONG ops = (ULONG)InterlockedIncrement(&tracker->ops);
    if ((ops & (COPY_QUEUE_DRAIN_INTERVAL - 1)) != 0) return;
    report_drain(queue, tracker, ops, drain_copy_queue(queue, signaled_fence, signaled_value));
}

static void STDMETHODCALLTYPE hook_UpdateTileMappings(
    ID3D12CommandQueue *self,
    ID3D12Resource *resource,
    UINT region_count,
    const D3D12_TILED_RESOURCE_COORDINATE *region_start_coordinates,
    const D3D12_TILE_REGION_SIZE *region_sizes,
    ID3D12Heap *heap,
    UINT range_count,
    const D3D12_TILE_RANGE_FLAGS *range_flags,
    const UINT *heap_range_offsets,
    const UINT *range_tile_counts,
    D3D12_TILE_MAPPING_FLAGS flags)
{
    real_UpdateTileMappings(
        self, resource, region_count, region_start_coordinates, region_sizes,
        heap, range_count, range_flags, heap_range_offsets, range_tile_counts, flags);
    after_copy_queue_op(self, COPY_OP_UPDATE_TILES, NULL, 0);
}

static void STDMETHODCALLTYPE hook_CopyTileMappings(
    ID3D12CommandQueue *self,
    ID3D12Resource *dst_resource,
    const D3D12_TILED_RESOURCE_COORDINATE *dst_coord,
    ID3D12Resource *src_resource,
    const D3D12_TILED_RESOURCE_COORDINATE *src_coord,
    const D3D12_TILE_REGION_SIZE *region_size,
    D3D12_TILE_MAPPING_FLAGS flags)
{
    real_CopyTileMappings(self, dst_resource, dst_coord, src_resource, src_coord, region_size, flags);
    after_copy_queue_op(self, COPY_OP_COPY_TILES, NULL, 0);
}

static void STDMETHODCALLTYPE hook_ExecuteCommandLists(
    ID3D12CommandQueue *self, UINT count, ID3D12CommandList *const *lists)
{
    real_ExecuteCommandLists(self, count, lists);
    after_copy_queue_op(self, COPY_OP_EXECUTE, NULL, 0);
}

static HRESULT STDMETHODCALLTYPE hook_QueueSignal(
    ID3D12CommandQueue *self, ID3D12Fence *fence, UINT64 value)
{
    HRESULT hr = real_QueueSignal(self, fence, value);
    after_copy_queue_op(self, COPY_OP_SIGNAL, SUCCEEDED(hr) ? fence : NULL, value);
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_QueueWait(
    ID3D12CommandQueue *self, ID3D12Fence *fence, UINT64 value)
{
    HRESULT hr = real_QueueWait(self, fence, value);
    after_copy_queue_op(self, COPY_OP_WAIT, NULL, 0);
    return hr;
}

/* Hooks the submission methods in the queue's vtable, which every queue of the
 * same class shares. Returns how many of them are hooked. */
static int patch_command_queue(void *queue)
{
    const struct {
        int slot;
        void *hook;
        void **real;
    } patches[COPY_OP_KINDS] = {
        [COPY_OP_UPDATE_TILES] = {VTBL_SLOT(ID3D12CommandQueue, UpdateTileMappings),
                                  (void *)hook_UpdateTileMappings,
                                  (void **)&real_UpdateTileMappings},
        [COPY_OP_COPY_TILES]   = {VTBL_SLOT(ID3D12CommandQueue, CopyTileMappings),
                                  (void *)hook_CopyTileMappings,
                                  (void **)&real_CopyTileMappings},
        [COPY_OP_EXECUTE]      = {VTBL_SLOT(ID3D12CommandQueue, ExecuteCommandLists),
                                  (void *)hook_ExecuteCommandLists,
                                  (void **)&real_ExecuteCommandLists},
        [COPY_OP_SIGNAL]       = {VTBL_SLOT(ID3D12CommandQueue, Signal),
                                  (void *)hook_QueueSignal,
                                  (void **)&real_QueueSignal},
        [COPY_OP_WAIT]         = {VTBL_SLOT(ID3D12CommandQueue, Wait),
                                  (void *)hook_QueueWait,
                                  (void **)&real_QueueWait},
    };
    int patched = 0;
    for (int kind = 0; kind < COPY_OP_KINDS; kind++) {
        patched += patch_slot(queue, patches[kind].slot, patches[kind].hook, patches[kind].real);
    }
    return patched;
}

static HRESULT STDMETHODCALLTYPE hook_CreateCommandQueue(
    ID3D12Device *self, const D3D12_COMMAND_QUEUE_DESC *desc, REFIID riid, void **out)
{
    HRESULT hr = real_CreateCommandQueue(self, desc, riid, out);
    if (FAILED(hr) || !out || !*out) return hr;

    int patched = patch_command_queue(*out);
    if (desc && desc->Type == D3D12_COMMAND_LIST_TYPE_COPY) {
        CopyQueueTracker *tracker = register_copy_queue(*out);
        logf_("COPY_QUEUE tracking queue=%p hooks=%d/%d%s", *out, patched, (int)COPY_OP_KINDS,
              tracker ? "" : " (all tracker slots taken; this queue is NOT drained)");
    } else {
        forget_copy_queue(*out);
    }
    return hr;
}

static void wrap_d3d12_device_for_copy_queue(void *device)
{
    if (!device) return;
    int patched = patch_slot(
        device,
        VTBL_SLOT(ID3D12Device, CreateCommandQueue),
        (void *)hook_CreateCommandQueue,
        (void **)&real_CreateCommandQueue);
    logf_("COPY_QUEUE wrapped ID3D12Device::CreateCommandQueue=%d", patched);
}

/* ---- Entry Point --------------------------------------------------------- */

static void install_audio_hooks(HMODULE exe)
{
    HMODULE ole32 = GetModuleHandleA("ole32.dll");
    if (ole32) {
        real_CoCreateInstance =
            (PFN_CoCreateInstance)(void *)GetProcAddress(ole32, "CoCreateInstance");
    }
    void *exe_import = hook_iat_in_module(
        exe, "ole32.dll", "CoCreateInstance", (void *)hook_CoCreateInstance);
    if (!real_CoCreateInstance && exe_import) {
        real_CoCreateInstance = (PFN_CoCreateInstance)exe_import;
    }
    HMODULE xaudio = GetModuleHandleA("XAudio2_9.dll");
    void *xaudio_import = (xaudio && real_CoCreateInstance)
        ? hook_iat_in_module(xaudio, "ole32.dll", "CoCreateInstance", (void *)hook_CoCreateInstance)
        : NULL;
    logf_("IAT AUDIO: exe=%d XAudio2_9=%d", exe_import != NULL, xaudio_import != NULL);
}

static void install_cursor_hooks(HMODULE exe)
{
    static const char dll[] = "USER32.dll";
    real_PeekMessageA = (PFN_PeekMessageA)hook_iat_in_module(
        exe, dll, "PeekMessageA", (void *)hook_PeekMessageA);
    real_ClipCursor = (PFN_ClipCursor)hook_iat_in_module(
        exe, dll, "ClipCursor", (void *)hook_ClipCursor);
    real_SetCursorPos = (PFN_SetCursorPos)hook_iat_in_module(
        exe, dll, "SetCursorPos", (void *)hook_SetCursorPos);
    logf_("IAT CURSOR: PeekMessageA=%d ClipCursor=%d SetCursorPos=%d",
          real_PeekMessageA != NULL, real_ClipCursor != NULL, real_SetCursorPos != NULL);
}

/* The game imports DXGI and D3D12 through NVIDIA Streamline's interposer. */
static const char g_d3d_import_dll[] = "sl.interposer.dll";

/* Fixes 3 and 5 both need hook_D3D12CreateDevice. Hooking the import a second
 * time would hand back the hook itself as the "real" function, and the hook
 * would then call itself without end, so this hooks it once however many fixes
 * ask and in whatever order. Returns whether the hook is in place. */
static int install_d3d12_create_device_hook(HMODULE exe)
{
    if (!real_D3D12CreateDevice) {
        real_D3D12CreateDevice = (PFN_D3D12CreateDevice)hook_iat_in_module(
            exe, g_d3d_import_dll, "D3D12CreateDevice", (void *)hook_D3D12CreateDevice);
    }
    return real_D3D12CreateDevice != NULL;
}

static void install_gpu_tier_hooks(HMODULE exe)
{
    static const char *const dll = g_d3d_import_dll;
    real_CreateDXGIFactory = (PFN_CreateDXGIFactory)hook_iat_in_module(
        exe, dll, "CreateDXGIFactory", (void *)hook_CreateDXGIFactory);
    real_CreateDXGIFactory1 = (PFN_CreateDXGIFactory1)hook_iat_in_module(
        exe, dll, "CreateDXGIFactory1", (void *)hook_CreateDXGIFactory1);
    real_CreateDXGIFactory2 = (PFN_CreateDXGIFactory2)hook_iat_in_module(
        exe, dll, "CreateDXGIFactory2", (void *)hook_CreateDXGIFactory2);
    int create_device = install_d3d12_create_device_hook(exe);
    logf_("IAT GPU_TIER: CreateDXGIFactory=%d CreateDXGIFactory1=%d CreateDXGIFactory2=%d "
          "D3D12CreateDevice=%d",
          real_CreateDXGIFactory != NULL, real_CreateDXGIFactory1 != NULL,
          real_CreateDXGIFactory2 != NULL, create_device);
}

static void install_pso_bin_hooks(HMODULE exe)
{
    static const char dll[] = "KERNEL32.dll";
    real_CreateFileW = (PFN_CreateFileW)hook_iat_in_module(
        exe, dll, "CreateFileW", (void *)hook_CreateFileW);
    real_CreateFileA = (PFN_CreateFileA)hook_iat_in_module(
        exe, dll, "CreateFileA", (void *)hook_CreateFileA);
    real_GetFileAttributesW = (PFN_GetFileAttributesW)hook_iat_in_module(
        exe, dll, "GetFileAttributesW", (void *)hook_GetFileAttributesW);
    real_FindFirstFileW = (PFN_FindFirstFileW)hook_iat_in_module(
        exe, dll, "FindFirstFileW", (void *)hook_FindFirstFileW);
    real_FindFirstFileExW = (PFN_FindFirstFileExW)hook_iat_in_module(
        exe, dll, "FindFirstFileExW", (void *)hook_FindFirstFileExW);
    real_FindNextFileW = (PFN_FindNextFileW)hook_iat_in_module(
        exe, dll, "FindNextFileW", (void *)hook_FindNextFileW);
    logf_("IAT PSO_SKIP: CreateFileW=%d CreateFileA=%d GetFileAttributesW=%d FindFirstFileW=%d "
          "FindFirstFileExW=%d FindNextFileW=%d",
          real_CreateFileW != NULL, real_CreateFileA != NULL, real_GetFileAttributesW != NULL,
          real_FindFirstFileW != NULL, real_FindFirstFileExW != NULL, real_FindNextFileW != NULL);
}

static void install_copy_queue_hooks(HMODULE exe)
{
    logf_("IAT COPY_QUEUE: D3D12CreateDevice=%d", install_d3d12_create_device_hook(exe));
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, void *reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(inst);
        InitializeCriticalSection(&g_log_cs);
        InitializeCriticalSection(&g_patch_cs);
        InitializeCriticalSection(&g_clip_cs);
        g_start_tick = GetTickCount();

        g_log_enabled    = env_flag("ATHENA_AOT3_LOG", 0);
        g_audio_fix      = env_flag("ATHENA_AOT3_AUDIO_FIX", 1);
        g_cursor_fix     = env_flag("ATHENA_AOT3_CURSOR_FIX", 1);
        g_gpu_tier_fix   = env_flag("ATHENA_AOT3_GPU_TIER_FIX", 1);
        g_skip_pso_bin   = env_flag("ATHENA_AOT3_SKIP_PSO_BIN", 1);
        g_copy_queue_fix = env_flag("ATHENA_AOT3_COPY_QUEUE_FIX", 1);

        logf_("=== athena-aot3-proxy attached (audio=%d cursor=%d gpu_tier=%d skip_pso_bin=%d copy_queue=%d) ===",
              g_audio_fix, g_cursor_fix, g_gpu_tier_fix, g_skip_pso_bin, g_copy_queue_fix);

        HMODULE exe = GetModuleHandleA(NULL);
        if (g_audio_fix)      install_audio_hooks(exe);
        if (g_cursor_fix)     install_cursor_hooks(exe);
        if (g_gpu_tier_fix)   install_gpu_tier_hooks(exe);
        if (g_skip_pso_bin)   install_pso_bin_hooks(exe);
        if (g_copy_queue_fix) install_copy_queue_hooks(exe);
    }
    return TRUE;
}
