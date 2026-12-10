/*
 * athena-aot3-proxy.c — Steamworks export-forwarding compatibility proxy for
 * Attack on Titan 3 / A.O.T. 3 (Steam AppID 2916700) and A.O.T. 3 DEMO
 * (Steam AppID 4517540) on Apple Silicon macOS under NotProton / CrossOver +
 * D3DMetal 4.
 *
 * Addresses four independent compatibility faults without modifying any game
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
 *    until Alt-Tab drops focus. The fix drops identical ClipCursor calls made
 *    within 250 ms, drops repeated identical SetCursorPos calls beyond 2 per
 *    16 ms frame, and ends a PeekMessageA drain after 16 consecutive cursor
 *    messages. Rendering is not touched.
 *    The server-side cause was identified by MacGameFix
 *    (MathiasKowoll/MacGameFix#333, which fixes it with setcursorpos.dll);
 *    Proton fixes it in the server itself (ValveSoftware/wine cb7dbb5605,
 *    Paul Gofman). The hooks below were written independently of both.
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
 * Carrier: original steam_api64.dll is preserved at steam_api64_real.dll and
 * all 1,046 Steamworks exports are forwarded via steam_api64.def.
 *
 * Optional opt-in diagnostics: set ATHENA_AOT3_LOG=1 to write C:\athena-aot3.log.
 *
 * The log writer, the vtable and import-table patch helpers, and the
 * IMMDevice::Activate refusal are adapted from MacGameFix's
 * godot-crossover-fix.c (runtime/proxies/buckshot/, GPL-3.0-or-later,
 * https://github.com/MathiasKowoll/MacGameFix).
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

    length = _snprintf(line, sizeof(line) - 2, "[%6lu.%03lu][t=%04lx] %s\r\n",
                       (unsigned long)(elapsed_ms / 1000), (unsigned long)(elapsed_ms % 1000),
                       (unsigned long)GetCurrentThreadId(), message);
    if (length < 0) return;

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

/* Points one vtable slot at a replacement, once; the original goes to *original. */
static int patch_slot(void *obj, int slot, void *replacement, void **original)
{
    if (!obj) return 0;
    void **vtbl = *(void ***)obj;
    if (!vtbl) return 0;
    if (vtbl[slot] == replacement) return 1;
    if (*original && *original != vtbl[slot]) return 0; /* another class; leave it */
    DWORD old_protect = 0;
    if (!VirtualProtect(&vtbl[slot], sizeof(void *), PAGE_READWRITE, &old_protect)) return 0;
    if (!*original) *original = vtbl[slot];
    vtbl[slot] = replacement;
    VirtualProtect(&vtbl[slot], sizeof(void *), old_protect, &old_protect);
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
        IMAGE_THUNK_DATA *orig = (IMAGE_THUNK_DATA *)(base +
            (import->OriginalFirstThunk ? import->OriginalFirstThunk : import->FirstThunk));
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
/* SetCursorPos calls are counted over one 60 Hz frame; past the limit, a call
 * that repeats the last position is dropped. */
#define SETPOS_BURST_WINDOW_MS  16
#define SETPOS_BURST_LIMIT      2
#define SETPOS_REPEAT_WINDOW_MS 100
/* Consecutive cursor messages one PeekMessageA drain may remove before a call
 * reports an empty queue, which lets the game's message loop return. */
#define CURSOR_MSG_STREAK_LIMIT 16
/* A position no SetCursorPos call can match, for before the first call. */
#define NO_CURSOR_POS           (-99999)

typedef BOOL (WINAPI *PFN_PeekMessageA)(LPMSG, HWND, UINT, UINT, UINT);
typedef BOOL (WINAPI *PFN_ClipCursor)(const RECT *);
typedef BOOL (WINAPI *PFN_SetCursorPos)(int, int);

static PFN_PeekMessageA real_PeekMessageA;
static PFN_ClipCursor   real_ClipCursor;
static PFN_SetCursorPos real_SetCursorPos;

/* What the last ClipCursor call that reached USER32 asked for. */
enum { LAST_CLIP_UNKNOWN, LAST_CLIP_RELEASED, LAST_CLIP_RECT };

static volatile LONG g_cursor_msg_streak = 0;
static volatile LONG g_storm_breaks = 0;
static volatile LONG g_clip_suppressed = 0;
static volatile LONG g_setpos_suppressed = 0;
static volatile LONG g_setpos_burst_count = 0;
static int   g_last_clip = LAST_CLIP_UNKNOWN;
static RECT  g_last_clip_rect;
static DWORD g_last_clip_tick = 0;
static int   g_last_setpos_x = NO_CURSOR_POS;
static int   g_last_setpos_y = NO_CURSOR_POS;
static DWORD g_last_setpos_tick = 0;

static BOOL WINAPI hook_ClipCursor(const RECT *rect)
{
    if (g_cursor_fix) {
        DWORD now = GetTickCount();
        int repeats_last = rect
            ? (g_last_clip == LAST_CLIP_RECT && memcmp(rect, &g_last_clip_rect, sizeof(RECT)) == 0)
            : (g_last_clip == LAST_CLIP_RELEASED);
        if (repeats_last && (now - g_last_clip_tick) < CLIP_REPEAT_WINDOW_MS) {
            LONG suppressed = InterlockedIncrement(&g_clip_suppressed);
            if (log_is_due(suppressed, 3, 10000)) {
                logf_("CURSOR suppressed duplicate ClipCursor #%ld (rect=%s)",
                      (long)suppressed, rect ? "RECT" : "NULL");
            }
            return TRUE;
        }
        g_last_clip_tick = now;
        if (rect) { g_last_clip = LAST_CLIP_RECT; g_last_clip_rect = *rect; }
        else      { g_last_clip = LAST_CLIP_RELEASED; }
    }
    return real_ClipCursor(rect);
}

static BOOL WINAPI hook_SetCursorPos(int x, int y)
{
    if (g_cursor_fix) {
        DWORD now = GetTickCount();
        if ((now - g_last_setpos_tick) >= SETPOS_BURST_WINDOW_MS) {
            InterlockedExchange(&g_setpos_burst_count, 0);
        }
        LONG calls_in_window = InterlockedIncrement(&g_setpos_burst_count);
        if (calls_in_window > SETPOS_BURST_LIMIT &&
            x == g_last_setpos_x && y == g_last_setpos_y &&
            (now - g_last_setpos_tick) < SETPOS_REPEAT_WINDOW_MS)
        {
            LONG suppressed = InterlockedIncrement(&g_setpos_suppressed);
            if (log_is_due(suppressed, 3, 10000)) {
                logf_("CURSOR suppressed repeated SetCursorPos(%d,%d) #%ld", x, y, (long)suppressed);
            }
            return TRUE;
        }
        g_last_setpos_x = x;
        g_last_setpos_y = y;
        g_last_setpos_tick = now;
    }
    return real_SetCursorPos(x, y);
}

static BOOL WINAPI hook_PeekMessageA(LPMSG msg, HWND hwnd, UINT filter_min, UINT filter_max,
                                     UINT remove_flags)
{
    BOOL found = real_PeekMessageA(msg, hwnd, filter_min, filter_max, remove_flags);
    if (!g_cursor_fix) return found;

    if (!found) {
        InterlockedExchange(&g_cursor_msg_streak, 0);
        return FALSE;
    }

    UINT message = msg ? msg->message : 0;
    int is_cursor_msg = (message == WM_MOUSEMOVE || message == WM_SETCURSOR ||
                         message == WM_NCMOUSEMOVE);
    if (!is_cursor_msg) {
        /* Never drop non-cursor messages (WM_SIZE, WM_WINDOWPOSCHANGED, input, etc.). */
        InterlockedExchange(&g_cursor_msg_streak, 0);
        return TRUE;
    }

    if (!(remove_flags & PM_REMOVE)) {
        return TRUE;
    }

    LONG streak = InterlockedIncrement(&g_cursor_msg_streak);
    if (streak > CURSOR_MSG_STREAK_LIMIT) {
        LONG breaks = InterlockedIncrement(&g_storm_breaks);
        if (log_is_due(breaks, 5, 500)) {
            logf_("CURSOR broke PeekMessageA storm #%ld (streak=%ld msg=0x%04x)",
                  (long)breaks, (long)streak, message);
        }
        InterlockedExchange(&g_cursor_msg_streak, 0);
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

static HRESULT STDMETHODCALLTYPE hook_FactoryQueryInterface(IUnknown *self, REFIID riid, void **out)
{
    HRESULT hr = real_FactoryQueryInterface(self, riid, out);
    if (SUCCEEDED(hr) && out && *out && *out != (void *)self) {
        wrap_factory(*out);
    }
    return hr;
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
    patch_slot(factory, FACTORY1_ENUM_ADAPTERS1,
               (void *)hook_EnumAdapters1, (void **)&real_EnumAdapters1);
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

static HRESULT WINAPI hook_D3D12CreateDevice(IUnknown *adapter, D3D_FEATURE_LEVEL min_level,
                                             REFIID riid, void **out)
{
    if (adapter && g_gpu_tier_fix) wrap_adapter(adapter);
    return real_D3D12CreateDevice(adapter, min_level, riid, out);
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

/* ---- Entry Point --------------------------------------------------------- */

static void install_audio_hooks(HMODULE exe)
{
    HMODULE ole32 = GetModuleHandleA("ole32.dll");
    if (!ole32) ole32 = LoadLibraryA("ole32.dll");
    if (ole32) {
        real_CoCreateInstance =
            (PFN_CoCreateInstance)(void *)GetProcAddress(ole32, "CoCreateInstance");
    }
    if (!real_CoCreateInstance) return;

    void *exe_import = hook_iat_in_module(
        exe, "ole32.dll", "CoCreateInstance", (void *)hook_CoCreateInstance);
    HMODULE xaudio = GetModuleHandleA("XAudio2_9.dll");
    void *xaudio_import = xaudio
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

static void install_gpu_tier_hooks(HMODULE exe)
{
    /* The game imports DXGI and D3D12 through NVIDIA Streamline's interposer. */
    static const char dll[] = "sl.interposer.dll";
    real_CreateDXGIFactory = (PFN_CreateDXGIFactory)hook_iat_in_module(
        exe, dll, "CreateDXGIFactory", (void *)hook_CreateDXGIFactory);
    real_CreateDXGIFactory1 = (PFN_CreateDXGIFactory1)hook_iat_in_module(
        exe, dll, "CreateDXGIFactory1", (void *)hook_CreateDXGIFactory1);
    real_CreateDXGIFactory2 = (PFN_CreateDXGIFactory2)hook_iat_in_module(
        exe, dll, "CreateDXGIFactory2", (void *)hook_CreateDXGIFactory2);
    real_D3D12CreateDevice = (PFN_D3D12CreateDevice)hook_iat_in_module(
        exe, dll, "D3D12CreateDevice", (void *)hook_D3D12CreateDevice);
    logf_("IAT GPU_TIER: CreateDXGIFactory=%d CreateDXGIFactory1=%d CreateDXGIFactory2=%d "
          "D3D12CreateDevice=%d",
          real_CreateDXGIFactory != NULL, real_CreateDXGIFactory1 != NULL,
          real_CreateDXGIFactory2 != NULL, real_D3D12CreateDevice != NULL);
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

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, void *reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(inst);
        InitializeCriticalSection(&g_log_cs);
        g_start_tick = GetTickCount();

        g_log_enabled  = env_flag("ATHENA_AOT3_LOG", 0);
        g_audio_fix    = env_flag("ATHENA_AOT3_AUDIO_FIX", 1);
        g_cursor_fix   = env_flag("ATHENA_AOT3_CURSOR_FIX", 1);
        g_gpu_tier_fix = env_flag("ATHENA_AOT3_GPU_TIER_FIX", 1);
        g_skip_pso_bin = env_flag("ATHENA_AOT3_SKIP_PSO_BIN", 1);

        logf_("=== athena-aot3-proxy attached (audio=%d cursor=%d gpu_tier=%d skip_pso_bin=%d) ===",
              g_audio_fix, g_cursor_fix, g_gpu_tier_fix, g_skip_pso_bin);

        HMODULE exe = GetModuleHandleA(NULL);
        if (g_audio_fix)    install_audio_hooks(exe);
        if (g_cursor_fix)   install_cursor_hooks(exe);
        if (g_gpu_tier_fix) install_gpu_tier_hooks(exe);
        if (g_skip_pso_bin) install_pso_bin_hooks(exe);
    }
    return TRUE;
}
