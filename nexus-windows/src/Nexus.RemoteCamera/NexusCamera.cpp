#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfvirtualcamera.h>
#include <new>
#include <shellapi.h>
#include <sddl.h>
#include <stdio.h>
#include <windows.h>
#include <timeapi.h>

// The two frames Nexus Camera offers to other apps: upright, as a phone held upright sends it, and on its
// side. Both hold the same number of bytes, so one slot takes either. The Nexus app publishes each picture
// in the shape the phone holds it; an app that chose the other shape gets it fitted with black bars.
static const int kShort = 1080;
static const int kLong = 1920;
static const int kFrameBytes = kShort * kLong * 3 / 2;
// "NXC3": each slot carries the size of the picture in it, upright or on its side.
static const uint32_t kMagic = 0x3343584E;
static const wchar_t *kMapNames[] = {L"Global\\Nexus.Camera.Frames.3", L"Local\\Nexus.Camera.Frames.3"};
// Set by the Nexus app after each frame, so the camera source hands a frame to apps the moment it exists.
static const wchar_t kReadyEvent[] = L"Global\\Nexus.Camera.Ready.3";
// Everyone, Local Service and System may read and write. The low mandatory label lets the Nexus app, at medium
// integrity, write into a section and set an event that the Frame Server service created.
static const wchar_t kShareSddl[] = L"D:(A;;GA;;;WD)(A;;GA;;;LS)(A;;GA;;;SY)S:(ML;;NW;;;LW)";
static const wchar_t kFrameFile[] = L"C:\\ProgramData\\Nexus\\frames3.bin";
static const wchar_t *g_mapName = kMapNames[0];
static int g_mapKind = 0;
static const wchar_t kFriendlyName[] = L"Nexus Camera";
static const wchar_t kSourceId[] = L"{E4A1C7B2-6D58-4F93-9A20-3C8E5B1D7F04}";

static const GUID CLSID_NexusCamera = {0xE4A1C7B2, 0x6D58, 0x4F93, {0x9A, 0x20, 0x3C, 0x8E, 0x5B, 0x1D, 0x7F, 0x04}};
static const GUID IID_IKsControlLocal = {0x28F54685, 0x06FD, 0x11D2, {0xB2, 0x7A, 0x00, 0xA0, 0xC9, 0x22, 0x31, 0x96}};

struct __declspec(uuid("28F54685-06FD-11D2-B27A-00A0C9223196")) IKsControlLocal : IUnknown
{
    virtual HRESULT STDMETHODCALLTYPE KsProperty(void *request, ULONG requestLength, void *data, ULONG dataLength, ULONG *returned) = 0;
    virtual HRESULT STDMETHODCALLTYPE KsMethod(void *request, ULONG requestLength, void *data, ULONG dataLength, ULONG *returned) = 0;
    virtual HRESULT STDMETHODCALLTYPE KsEvent(void *request, ULONG requestLength, void *data, ULONG dataLength, ULONG *returned) = 0;
};

struct FrameHeader
{
    uint32_t magic;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    // Number of the newest frame, counting from 1; its pixels are in slot (published - 1) & 1. 0 means none yet.
    volatile LONG published;
    uint32_t frameBytes;
    // MFGetSystemTime() when that frame was published. Both processes read the same clock.
    volatile LONG64 time;
    // The size of the picture in each slot: 1080x1920 or 1920x1080.
    uint32_t slotWidth[2];
    uint32_t slotHeight[2];
};

static bool FrameShape(int width, int height)
{
    return (width == kShort && height == kLong) || (width == kLong && height == kShort);
}

static const DWORD kMapBytes = sizeof(FrameHeader) + static_cast<DWORD>(kFrameBytes) * 2;
static HANDLE g_ready = nullptr;
static ULONGLONG g_lastLook = 0;

static long g_objects = 0;
static CRITICAL_SECTION g_lock;
static bool g_lockReady = false;
static HANDLE g_mapping = nullptr;
static FrameHeader *g_frame = nullptr;
static IMFVirtualCamera *g_camera = nullptr;

static uint8_t *FrameSlot(FrameHeader *header, int slot)
{
    return reinterpret_cast<uint8_t *>(header + 1) + static_cast<size_t>(slot) * kFrameBytes;
}

// Black NV12 into a frame of `width` x `height` whose rows are `pitch` bytes apart.
static void Black(uint8_t *pixels, int pitch, int width, int height)
{
    (void)width;
    memset(pixels, 0, static_cast<size_t>(pitch) * height);
    memset(pixels + static_cast<size_t>(pitch) * height, 128, static_cast<size_t>(pitch) * height / 2);
}

static void InitFrame(FrameHeader *header)
{
    header->magic = kMagic;
    header->width = kShort;
    header->height = kLong;
    header->stride = kShort;
    header->published = 0;
    header->frameBytes = kFrameBytes;
    header->time = 0;
    for (int slot = 0; slot < 2; slot++)
    {
        header->slotWidth[slot] = kShort;
        header->slotHeight[slot] = kLong;
        Black(FrameSlot(header, slot), kShort, kShort, kLong);
    }
}

static bool EnsureLock()
{
    if (g_lockReady)
    {
        return true;
    }

    InitializeCriticalSection(&g_lock);
    g_lockReady = true;
    return true;
}

static bool EnableGlobalPrivilege()
{
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token))
    {
        return false;
    }

    TOKEN_PRIVILEGES privileges{};
    privileges.PrivilegeCount = 1;
    privileges.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    auto found = LookupPrivilegeValueW(nullptr, SE_CREATE_GLOBAL_NAME, &privileges.Privileges[0].Luid);
    auto adjusted = found && AdjustTokenPrivileges(token, FALSE, &privileges, 0, nullptr, nullptr);
    auto ok = adjusted && GetLastError() == ERROR_SUCCESS;
    CloseHandle(token);
    return ok;
}

static bool ShareAttributes(SECURITY_ATTRIBUTES *attributes, PSECURITY_DESCRIPTOR *descriptor)
{
    *descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(kShareSddl, SDDL_REVISION_1, descriptor, nullptr))
    {
        return false;
    }

    attributes->nLength = sizeof(*attributes);
    attributes->lpSecurityDescriptor = *descriptor;
    attributes->bInheritHandle = FALSE;
    return true;
}

// One more named event carries one bit from the Nexus app to the camera source in the Frame Server: it
// exists or it does not, and nobody waits on it. The app holds it while the phone lies on its side, and the
// source then offers the landscape frame first.
static const wchar_t kSidewaysEvent[] = L"Global\\Nexus.Camera.Sideways.3";

static HANDLE CreateSharedEvent(const wchar_t *name);

static bool EventExists(const wchar_t *name)
{
    auto event = OpenEventW(SYNCHRONIZE, FALSE, name);
    if (event == nullptr)
    {
        return false;
    }

    CloseHandle(event);
    return true;
}

static HANDLE CreateReadyEvent()
{
    SECURITY_ATTRIBUTES attributes{};
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    auto shared = ShareAttributes(&attributes, &descriptor);
    auto event = CreateEventExW(shared ? &attributes : nullptr, kReadyEvent, 0, SYNCHRONIZE | EVENT_MODIFY_STATE);
    if (descriptor != nullptr)
    {
        LocalFree(descriptor);
    }

    return event;
}

static HANDLE CreateSharedEvent(const wchar_t *name)
{
    SECURITY_ATTRIBUTES attributes{};
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    auto shared = ShareAttributes(&attributes, &descriptor);
    auto event = CreateEventExW(shared ? &attributes : nullptr, name, 0, SYNCHRONIZE | EVENT_MODIFY_STATE);
    if (descriptor != nullptr)
    {
        LocalFree(descriptor);
    }

    return event;
}

static HRESULT CreateNamedMapping(const wchar_t *name)
{
    SECURITY_ATTRIBUTES attributes{};
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ShareAttributes(&attributes, &descriptor))
    {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    g_mapping = CreateFileMappingW(INVALID_HANDLE_VALUE, &attributes, PAGE_READWRITE, 0, kMapBytes, name);
    auto error = GetLastError();
    LocalFree(descriptor);
    if (g_mapping == nullptr)
    {
        return HRESULT_FROM_WIN32(error);
    }

    auto *view = MapViewOfFile(g_mapping, FILE_MAP_ALL_ACCESS, 0, 0, kMapBytes);
    if (view == nullptr)
    {
        auto hr = HRESULT_FROM_WIN32(GetLastError());
        CloseHandle(g_mapping);
        g_mapping = nullptr;
        return hr;
    }

    g_frame = static_cast<FrameHeader *>(view);
    InitFrame(g_frame);
    g_mapName = name;
    return S_OK;
}

static void AllowFrameFile(const wchar_t *path)
{
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"D:P(A;;GRGWGX;;;WD)(A;;GRGWGX;;;LS)(A;;GRGWGX;;;SY)", SDDL_REVISION_1, &descriptor, nullptr))
    {
        return;
    }

    SetFileSecurityW(path, DACL_SECURITY_INFORMATION, descriptor);
    LocalFree(descriptor);
}

static HRESULT CreateFileBacked()
{
    CreateDirectoryW(L"C:\\ProgramData\\Nexus", nullptr);
    AllowFrameFile(L"C:\\ProgramData\\Nexus");
    SECURITY_DESCRIPTOR security;
    if (!InitializeSecurityDescriptor(&security, SECURITY_DESCRIPTOR_REVISION))
    {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    if (!SetSecurityDescriptorDacl(&security, TRUE, nullptr, FALSE))
    {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    SECURITY_ATTRIBUTES attributes{sizeof(attributes), &security, FALSE};
    HANDLE file = CreateFileW(kFrameFile, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &attributes, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE)
    {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    AllowFrameFile(kFrameFile);
    LARGE_INTEGER end{};
    end.QuadPart = kMapBytes;
    if (!SetFilePointerEx(file, end, nullptr, FILE_BEGIN) || !SetEndOfFile(file))
    {
        auto hr = HRESULT_FROM_WIN32(GetLastError());
        CloseHandle(file);
        return hr;
    }

    const DWORD bytes = static_cast<DWORD>(end.QuadPart);
    g_mapping = CreateFileMappingW(file, &attributes, PAGE_READWRITE, 0, bytes, nullptr);
    CloseHandle(file);
    if (g_mapping == nullptr)
    {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    auto *view = MapViewOfFile(g_mapping, FILE_MAP_ALL_ACCESS, 0, 0, bytes);
    if (view == nullptr)
    {
        auto hr = HRESULT_FROM_WIN32(GetLastError());
        CloseHandle(g_mapping);
        g_mapping = nullptr;
        return hr;
    }

    g_frame = static_cast<FrameHeader *>(view);
    InitFrame(g_frame);
    return S_OK;
}

// Writer side. Switches to the Global section that the camera source created, so frames no longer go through a file.
static bool OpenSourceMapping()
{
    auto mapping = OpenFileMappingW(FILE_MAP_READ | FILE_MAP_WRITE, FALSE, kMapNames[0]);
    if (mapping == nullptr)
    {
        return false;
    }

    auto *view = static_cast<FrameHeader *>(MapViewOfFile(mapping, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, kMapBytes));
    if (view == nullptr || view->magic != kMagic || view->frameBytes != static_cast<uint32_t>(kFrameBytes))
    {
        if (view != nullptr)
        {
            UnmapViewOfFile(view);
        }

        CloseHandle(mapping);
        return false;
    }

    if (g_frame != nullptr)
    {
        UnmapViewOfFile(g_frame);
    }

    if (g_mapping != nullptr)
    {
        CloseHandle(g_mapping);
    }

    g_mapping = mapping;
    g_frame = view;
    g_mapName = kMapNames[0];
    g_mapKind = 0;
    return true;
}

// Writer side, twice a second at most: find the source's event and, while frames still go to the file, its section.
static void LookForSource()
{
    auto now = GetTickCount64();
    if (g_lastLook != 0 && now - g_lastLook < 500)
    {
        return;
    }

    g_lastLook = now;
    if (g_ready == nullptr)
    {
        g_ready = OpenEventW(EVENT_MODIFY_STATE, FALSE, kReadyEvent);
    }

    if (g_frame == nullptr || g_mapKind != 0)
    {
        OpenSourceMapping();
    }
}

static HRESULT CreateMapping()
{
    if (g_frame != nullptr)
    {
        return S_OK;
    }

    // The camera source in the Frame Server creates the Global section when an app opens Nexus Camera.
    if (OpenSourceMapping())
    {
        return S_OK;
    }

    // An elevated Nexus may create it itself. A normal one cannot, and writes the file until the source appears.
    EnableGlobalPrivilege();
    auto hr = CreateNamedMapping(kMapNames[0]);
    if (SUCCEEDED(hr))
    {
        g_mapKind = 0;
        if (g_ready == nullptr)
        {
            g_ready = CreateReadyEvent();
        }

        return hr;
    }

    hr = CreateFileBacked();
    if (SUCCEEDED(hr))
    {
        g_mapKind = 1;
    }

    return hr;
}

static void WriteRows(uint8_t *destination, const uint8_t *source, int width, int height, int pitch)
{
    for (int y = 0; y < height; y++)
    {
        memcpy(destination + static_cast<size_t>(y) * width, source + static_cast<size_t>(y) * pitch, width);
    }

    auto *uvDestination = destination + static_cast<size_t>(width) * height;
    auto *uvSource = source + static_cast<size_t>(pitch) * height;
    for (int y = 0; y < height / 2; y++)
    {
        memcpy(uvDestination + static_cast<size_t>(y) * width, uvSource + static_cast<size_t>(y) * pitch, width);
    }
}

// Fits an NV12 picture of `width` x `height` (rows `pitch` apart) into an NV12 frame of `frameWidth` x
// `frameHeight` (rows `framePitch` apart), centered, with black bars.
static void Letterbox(uint8_t *destination, int framePitch, int frameWidth, int frameHeight, const uint8_t *source, int pitch, int width, int height)
{
    Black(destination, framePitch, frameWidth, frameHeight);
    if (width < 2 || height < 2 || pitch < width)
    {
        return;
    }

    auto scaleW = static_cast<double>(frameWidth) / width;
    auto scaleH = static_cast<double>(frameHeight) / height;
    auto scale = scaleW < scaleH ? scaleW : scaleH;
    auto destW = static_cast<int>(width * scale) & ~1;
    auto destH = static_cast<int>(height * scale) & ~1;
    if (destW < 2 || destH < 2)
    {
        return;
    }

    auto originX = ((frameWidth - destW) / 2) & ~1;
    auto originY = ((frameHeight - destH) / 2) & ~1;
    auto *uvSource = source + static_cast<size_t>(pitch) * height;
    auto *uvDestination = destination + static_cast<size_t>(framePitch) * frameHeight;
    for (int y = 0; y < destH; y++)
    {
        auto sourceY = y * height / destH;
        if (sourceY >= height)
        {
            sourceY = height - 1;
        }

        auto *row = destination + static_cast<size_t>(originY + y) * framePitch + originX;
        auto *from = source + static_cast<size_t>(sourceY) * pitch;
        for (int x = 0; x < destW; x++)
        {
            auto sourceX = x * width / destW;
            if (sourceX >= width)
            {
                sourceX = width - 1;
            }

            row[x] = from[sourceX];
        }
    }

    for (int y = 0; y < destH / 2; y++)
    {
        auto sourceY = y * (height / 2) / (destH / 2);
        if (sourceY >= height / 2)
        {
            sourceY = height / 2 - 1;
        }

        auto *row = uvDestination + static_cast<size_t>(originY / 2 + y) * framePitch + originX;
        auto *from = uvSource + static_cast<size_t>(sourceY) * pitch;
        for (int x = 0; x < destW; x += 2)
        {
            auto sourceX = x * width / destW;
            sourceX &= ~1;
            if (sourceX + 1 >= width)
            {
                sourceX = width - 2;
            }

            row[x] = from[sourceX];
            row[x + 1] = from[sourceX + 1];
        }
    }
}

static HANDLE g_sideways = nullptr;
static bool g_cameraSideways = false;
static ULONGLONG g_shapeLook = 0;
static HRESULT StartCamera();
static void StopCamera();

// Says which way the phone lies, for the source to read when it is created.
static void SetSideways(bool sideways)
{
    if (sideways && g_sideways == nullptr)
    {
        g_sideways = CreateSharedEvent(kSidewaysEvent);
    }
    else if (!sideways && g_sideways != nullptr)
    {
        CloseHandle(g_sideways);
        g_sideways = nullptr;
    }
}

// The Frame Server reads the camera's formats once, when the camera is created, and hands an app frames of
// the size it chose for as long as the app keeps the camera; a format change the stream announces does not
// reach the app, and the Frame Server stretches the new frames into the old size. So when the phone is
// turned, the camera is taken away and created again with the frame the picture fills first. An app that
// shows the camera loses it for a moment and opens it again. The phone has to hold the new position for
// most of a second first, so a phone passing through the other position while it is picked up does nothing.
static const ULONGLONG kTurnSettleMs = 700;

static void FollowShape(bool sideways)
{
    SetSideways(sideways);
    if (g_camera == nullptr || sideways == g_cameraSideways)
    {
        g_shapeLook = 0;
        return;
    }

    auto now = GetTickCount64();
    if (g_shapeLook == 0)
    {
        g_shapeLook = now;
        return;
    }

    if (now - g_shapeLook < kTurnSettleMs)
    {
        return;
    }

    g_shapeLook = 0;
    StopCamera();
    StartCamera();
}

static void Publish(const uint8_t *data, int rowPitch, int width, int height)
{
    LookForSource();
    if (g_frame == nullptr || data == nullptr || width < 2 || height < 2 || rowPitch < width)
    {
        return;
    }

    auto next = g_frame->published + 1;
    if (next <= 0)
    {
        next = 1;
    }

    auto slot = (next - 1) & 1;
    auto *pixels = FrameSlot(g_frame, slot);
    // The frame takes the shape of the picture: on its side for a phone on its side, upright otherwise.
    auto frameWidth = width > height ? kLong : kShort;
    auto frameHeight = width > height ? kShort : kLong;
    if (width == frameWidth && height == frameHeight)
    {
        WriteRows(pixels, data, width, height, rowPitch);
    }
    else
    {
        Letterbox(pixels, frameWidth, frameWidth, frameHeight, data, rowPitch, width, height);
    }

    g_frame->slotWidth[slot] = static_cast<uint32_t>(frameWidth);
    g_frame->slotHeight[slot] = static_cast<uint32_t>(frameHeight);
    FollowShape(frameWidth > frameHeight);

    InterlockedExchange64(&g_frame->time, static_cast<LONG64>(MFGetSystemTime()));
    MemoryBarrier();
    InterlockedExchange(&g_frame->published, next);
    if (g_ready != nullptr)
    {
        SetEvent(g_ready);
    }
}

static HANDLE g_readMapping = nullptr;
static FrameHeader *g_readFrame = nullptr;

static FrameHeader *MappedFrame()
{
    if (g_frame != nullptr)
    {
        return g_frame;
    }

    if (g_readFrame != nullptr)
    {
        return g_readFrame;
    }

    // The Frame Server runs as Local Service, which may create Global objects. A normal Nexus app may not, so the
    // source creates the section and the app opens it. Older or elevated setups may have made it already.
    auto created = false;
    g_readMapping = OpenFileMappingW(FILE_MAP_READ, FALSE, kMapNames[0]);
    if (g_readMapping == nullptr)
    {
        SECURITY_ATTRIBUTES attributes{};
        PSECURITY_DESCRIPTOR descriptor = nullptr;
        if (ShareAttributes(&attributes, &descriptor))
        {
            g_readMapping = CreateFileMappingW(INVALID_HANDLE_VALUE, &attributes, PAGE_READWRITE, 0, kMapBytes, kMapNames[0]);
            created = g_readMapping != nullptr && GetLastError() != ERROR_ALREADY_EXISTS;
            LocalFree(descriptor);
        }
    }

    if (g_readMapping == nullptr)
    {
        g_readMapping = OpenFileMappingW(FILE_MAP_READ, FALSE, kMapNames[1]);
    }

    if (g_readMapping == nullptr)
    {
        HANDLE file = CreateFileW(kFrameFile, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (file == INVALID_HANDLE_VALUE)
        {
            file = CreateFileW(kFrameFile, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
        }

        if (file != INVALID_HANDLE_VALUE)
        {
            g_readMapping = CreateFileMappingW(file, nullptr, PAGE_READWRITE, 0, 0, nullptr);
            if (g_readMapping == nullptr)
            {
                g_readMapping = CreateFileMappingW(file, nullptr, PAGE_READONLY, 0, 0, nullptr);
            }

            CloseHandle(file);
        }
    }
    if (g_readMapping == nullptr)
    {
        return nullptr;
    }

    auto *view = MapViewOfFile(g_readMapping, created ? FILE_MAP_ALL_ACCESS : FILE_MAP_READ, 0, 0, kMapBytes);
    if (view == nullptr)
    {
        CloseHandle(g_readMapping);
        g_readMapping = nullptr;
        return nullptr;
    }

    g_readFrame = static_cast<FrameHeader *>(view);
    if (created)
    {
        InitFrame(g_readFrame);
    }

    return g_readFrame;
}

static HANDLE g_fileMapping = nullptr;
static FrameHeader *g_fileFrame = nullptr;
static ULONGLONG g_fileLook = 0;

// Reader side. The frame file, for a Nexus app that has not opened the source's section yet.
static FrameHeader *FileFrame()
{
    if (g_fileFrame != nullptr)
    {
        return g_fileFrame;
    }

    auto now = GetTickCount64();
    if (g_fileLook != 0 && now - g_fileLook < 1000)
    {
        return nullptr;
    }

    g_fileLook = now;
    HANDLE file = CreateFileW(kFrameFile, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE)
    {
        return nullptr;
    }

    LARGE_INTEGER size{};
    if (!GetFileSizeEx(file, &size) || size.QuadPart < static_cast<LONGLONG>(kMapBytes))
    {
        CloseHandle(file);
        return nullptr;
    }

    g_fileMapping = CreateFileMappingW(file, nullptr, PAGE_READONLY, 0, 0, nullptr);
    CloseHandle(file);
    if (g_fileMapping == nullptr)
    {
        return nullptr;
    }

    auto *view = MapViewOfFile(g_fileMapping, FILE_MAP_READ, 0, 0, kMapBytes);
    if (view == nullptr)
    {
        CloseHandle(g_fileMapping);
        g_fileMapping = nullptr;
        return nullptr;
    }

    g_fileFrame = static_cast<FrameHeader *>(view);
    return g_fileFrame;
}

// Reader side. The section with frames in it: the shared one, or the file while the app still writes there.
static FrameHeader *ReadableFrame()
{
    auto *header = MappedFrame();
    if (header != nullptr && header->magic == kMagic && header->published != 0)
    {
        return header;
    }

    if (g_frame != nullptr)
    {
        return header;
    }

    auto *file = FileFrame();
    if (file != nullptr && file != header && file->magic == kMagic && file->published != 0)
    {
        return file;
    }

    return header;
}

static HANDLE g_sourceReady = nullptr;
static ULONGLONG g_readyLook = 0;

static HANDLE SourceReadyEvent()
{
    if (g_sourceReady != nullptr)
    {
        return g_sourceReady;
    }

    auto now = GetTickCount64();
    if (g_readyLook != 0 && now - g_readyLook < 1000)
    {
        return nullptr;
    }

    g_readyLook = now;
    g_sourceReady = CreateReadyEvent();
    return g_sourceReady;
}

static LONG CurrentFrame()
{
    auto *header = ReadableFrame();
    return header != nullptr && header->magic == kMagic ? header->published : 0;
}

// Copies the newest frame into a frame of `width` x `height`, or black. A picture of the other shape is
// fitted with black bars. Returns its number, 0 for black, and the time it was published.
static LONG CopyLatest(uint8_t *destination, int pitch, int width, int height, LONG64 *time)
{
    *time = 0;
    if (destination == nullptr || !FrameShape(width, height) || pitch < width || pitch > 4096)
    {
        return 0;
    }

    auto *header = ReadableFrame();
    if (header == nullptr || header->magic != kMagic)
    {
        Black(destination, pitch, width, height);
        return 0;
    }

    auto published = header->published;
    if (published == 0)
    {
        Black(destination, pitch, width, height);
        return 0;
    }

    MemoryBarrier();
    *time = header->time;
    auto slot = (published - 1) & 1;
    auto *pixels = FrameSlot(header, slot);
    auto sourceWidth = static_cast<int>(header->slotWidth[slot]);
    auto sourceHeight = static_cast<int>(header->slotHeight[slot]);
    if (!FrameShape(sourceWidth, sourceHeight))
    {
        Black(destination, pitch, width, height);
        return 0;
    }

    if (sourceWidth != width || sourceHeight != height)
    {
        Letterbox(destination, pitch, width, height, pixels, sourceWidth, sourceWidth, sourceHeight);
        return published;
    }

    auto *y = destination;
    auto *uv = destination + static_cast<size_t>(pitch) * height;
    for (int row = 0; row < height; row++)
    {
        memcpy(y + static_cast<size_t>(row) * pitch, pixels + static_cast<size_t>(row) * width, width);
    }

    auto *from = pixels + static_cast<size_t>(width) * height;
    for (int row = 0; row < height / 2; row++)
    {
        memcpy(uv + static_cast<size_t>(row) * pitch, from + static_cast<size_t>(row) * width, width);
    }

    return published;
}

static HRESULT RegisterClass(HKEY root, const wchar_t *path)
{
    wchar_t keyPath[160];
    wcscpy_s(keyPath, L"Software\\Classes\\CLSID\\");
    wcscat_s(keyPath, kSourceId);
    HKEY key = nullptr;
    auto created = RegCreateKeyExW(root, keyPath, 0, nullptr, 0, KEY_SET_VALUE, nullptr, &key, nullptr);
    if (created != ERROR_SUCCESS)
    {
        return HRESULT_FROM_WIN32(created);
    }

    RegSetValueExW(key, nullptr, 0, REG_SZ, reinterpret_cast<const BYTE *>(kFriendlyName), static_cast<DWORD>((wcslen(kFriendlyName) + 1) * sizeof(wchar_t)));
    RegCloseKey(key);
    wcscat_s(keyPath, L"\\InprocServer32");
    created = RegCreateKeyExW(root, keyPath, 0, nullptr, 0, KEY_SET_VALUE, nullptr, &key, nullptr);
    if (created != ERROR_SUCCESS)
    {
        return HRESULT_FROM_WIN32(created);
    }

    const wchar_t *model = L"Both";
    RegSetValueExW(key, nullptr, 0, REG_SZ, reinterpret_cast<const BYTE *>(path), static_cast<DWORD>((wcslen(path) + 1) * sizeof(wchar_t)));
    RegSetValueExW(key, L"ThreadingModel", 0, REG_SZ, reinterpret_cast<const BYTE *>(model), static_cast<DWORD>((wcslen(model) + 1) * sizeof(wchar_t)));
    RegCloseKey(key);
    return S_OK;
}

static void ShareWithServices(const wchar_t *path)
{
    PSECURITY_DESCRIPTOR security = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"D:P(A;;GRGWGX;;;BU)(A;;GRGX;;;SY)(A;;GRGX;;;LS)(A;;GRGX;;;BA)", SDDL_REVISION_1, &security, nullptr))
    {
        return;
    }

    SetFileSecurityW(path, DACL_SECURITY_INFORMATION, security);
    LocalFree(security);
}

static HRESULT PublishBinary(wchar_t *published, DWORD publishedCount)
{
    wchar_t path[MAX_PATH];
    if (GetModuleFileNameW(GetModuleHandleW(L"NexusCamera.dll"), path, MAX_PATH) == 0)
    {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    CreateDirectoryW(L"C:\\ProgramData\\Nexus", nullptr);
    ShareWithServices(L"C:\\ProgramData\\Nexus");
    wcscpy_s(published, publishedCount, L"C:\\ProgramData\\Nexus\\NexusCamera.dll");
    if (!CopyFileW(path, published, FALSE) && GetFileAttributesW(published) == INVALID_FILE_ATTRIBUTES)
    {
        wcscpy_s(published, publishedCount, path);
    }

    ShareWithServices(published);
    return S_OK;
}

static HRESULT RegisterElevated(const wchar_t *path)
{
    wchar_t parameters[1200];
    swprintf_s(
        parameters,
        L"/c reg add \"HKLM\\SOFTWARE\\Classes\\CLSID\\%s\\InprocServer32\" /ve /d \"%s\" /f & reg add \"HKLM\\SOFTWARE\\Classes\\CLSID\\%s\\InprocServer32\" /v ThreadingModel /d Both /f",
        kSourceId,
        path,
        kSourceId);
    SHELLEXECUTEINFOW info{};
    info.cbSize = sizeof(info);
    info.fMask = SEE_MASK_NOCLOSEPROCESS;
    info.lpVerb = L"runas";
    info.lpFile = L"cmd.exe";
    info.lpParameters = parameters;
    info.nShow = SW_HIDE;
    if (!ShellExecuteExW(&info))
    {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    if (info.hProcess != nullptr)
    {
        WaitForSingleObject(info.hProcess, 20000);
        CloseHandle(info.hProcess);
    }

    return S_OK;
}

static HRESULT RegisterServer()
{
    wchar_t path[MAX_PATH];
    auto hr = PublishBinary(path, MAX_PATH);
    if (FAILED(hr))
    {
        return hr;
    }

    hr = RegisterClass(HKEY_CURRENT_USER, path);
    if (FAILED(hr))
    {
        return hr;
    }

    hr = RegisterClass(HKEY_LOCAL_MACHINE, path);
    if (SUCCEEDED(hr))
    {
        return S_OK;
    }

    wchar_t keyPath[160];
    wcscpy_s(keyPath, L"Software\\Classes\\CLSID\\");
    wcscat_s(keyPath, kSourceId);
    wcscat_s(keyPath, L"\\InprocServer32");
    HKEY existing = nullptr;
    if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, keyPath, 0, KEY_QUERY_VALUE, &existing) == ERROR_SUCCESS)
    {
        RegCloseKey(existing);
        return S_OK;
    }

    auto elevated = RegisterElevated(path);
    if (FAILED(elevated))
    {
        return hr;
    }

    return RegisterClass(HKEY_LOCAL_MACHINE, path);
}

class Stream;

class Source : public IMFMediaSource2, public IMFGetService, public IMFSampleAllocatorControl, public IKsControlLocal
{
public:
    Source() : refs(1), events(nullptr), descriptor(nullptr), attributes(nullptr), profiles(nullptr), stream(nullptr), started(false), shutdown(false)
    {
        InitializeCriticalSection(&lock);
        InterlockedIncrement(&g_objects);
    }

    ~Source()
    {
        Shutdown();
        if (events != nullptr)
        {
            events->Release();
        }

        DeleteCriticalSection(&lock);
        InterlockedDecrement(&g_objects);
    }

    HRESULT Initialize();

    STDMETHODIMP QueryInterface(REFIID riid, void **object) override
    {
        if (object == nullptr)
        {
            return E_POINTER;
        }

        if (riid == __uuidof(IUnknown) || riid == __uuidof(IMFMediaEventGenerator) || riid == __uuidof(IMFMediaSource) || riid == __uuidof(IMFMediaSourceEx) || riid == __uuidof(IMFMediaSource2))
        {
            *object = static_cast<IMFMediaSource2 *>(this);
        }
        else if (riid == __uuidof(IMFGetService))
        {
            *object = static_cast<IMFGetService *>(this);
        }
        else if (riid == __uuidof(IMFSampleAllocatorControl))
        {
            *object = static_cast<IMFSampleAllocatorControl *>(this);
        }
        else if (riid == __uuidof(IMFAttributes))
        {
            auto hr = EnsureAttributes();
            if (FAILED(hr))
            {
                *object = nullptr;
                return hr;
            }

            return attributes->QueryInterface(riid, object);
        }
        else if (riid == __uuidof(IMFCollection) || riid == __uuidof(IMFSensorProfileCollection))
        {
            auto ready = EnsureAttributes();
            if (FAILED(ready) || profiles == nullptr)
            {
                *object = nullptr;
                return E_NOINTERFACE;
            }

            return profiles->QueryInterface(riid, object);
        }
        else if (riid == IID_IKsControlLocal)
        {
            *object = static_cast<IKsControlLocal *>(this);
        }
        else
        {
            *object = nullptr;
            return E_NOINTERFACE;
        }

        AddRef();
        return S_OK;
    }

    STDMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&refs); }

    STDMETHODIMP_(ULONG) Release() override
    {
        auto left = InterlockedDecrement(&refs);
        if (left == 0)
        {
            delete this;
        }

        return left;
    }

    STDMETHODIMP GetEvent(DWORD flags, IMFMediaEvent **event) override { return events == nullptr ? MF_E_SHUTDOWN : events->GetEvent(flags, event); }
    STDMETHODIMP BeginGetEvent(IMFAsyncCallback *callback, IUnknown *state) override { return events == nullptr ? MF_E_SHUTDOWN : events->BeginGetEvent(callback, state); }
    STDMETHODIMP EndGetEvent(IMFAsyncResult *result, IMFMediaEvent **event) override { return events == nullptr ? MF_E_SHUTDOWN : events->EndGetEvent(result, event); }
    STDMETHODIMP QueueEvent(MediaEventType type, REFGUID extended, HRESULT status, const PROPVARIANT *value) override
    {
        return events == nullptr ? MF_E_SHUTDOWN : events->QueueEventParamVar(type, extended, status, value);
    }

    STDMETHODIMP GetCharacteristics(DWORD *characteristics) override
    {
        if (characteristics == nullptr)
        {
            return E_POINTER;
        }

        *characteristics = MFMEDIASOURCE_IS_LIVE | MFMEDIASOURCE_DOES_NOT_USE_NETWORK;
        return S_OK;
    }

    STDMETHODIMP CreatePresentationDescriptor(IMFPresentationDescriptor **presentation) override
    {
        if (presentation == nullptr)
        {
            return E_POINTER;
        }

        EnterCriticalSection(&lock);
        auto hr = shutdown || descriptor == nullptr ? MF_E_SHUTDOWN : descriptor->Clone(presentation);
        LeaveCriticalSection(&lock);
        return hr;
    }

    STDMETHODIMP Start(IMFPresentationDescriptor *presentation, const GUID *timeFormat, const PROPVARIANT *startPosition) override;
    STDMETHODIMP Stop() override;
    STDMETHODIMP Pause() override;
    STDMETHODIMP Shutdown() override;

    STDMETHODIMP KsProperty(void *, ULONG, void *, ULONG, ULONG *returned) override
    {
        if (returned != nullptr)
        {
            *returned = 0;
        }

        return HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED);
    }

    STDMETHODIMP KsMethod(void *, ULONG, void *, ULONG, ULONG *returned) override
    {
        if (returned != nullptr)
        {
            *returned = 0;
        }

        return HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED);
    }

    STDMETHODIMP KsEvent(void *, ULONG, void *, ULONG, ULONG *returned) override
    {
        if (returned != nullptr)
        {
            *returned = 0;
        }

        return HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED);
    }

    STDMETHODIMP GetSourceAttributes(IMFAttributes **result) override
    {
        if (result == nullptr)
        {
            return E_POINTER;
        }

        *result = nullptr;
        auto hr = EnsureAttributes();
        if (FAILED(hr))
        {
            return hr;
        }

        attributes->AddRef();
        *result = attributes;
        return S_OK;
    }

    STDMETHODIMP GetStreamAttributes(DWORD, IMFAttributes **result) override
    {
        if (result == nullptr)
        {
            return E_POINTER;
        }

        *result = nullptr;
        IMFAttributes *store = nullptr;
        auto hr = MFCreateAttributes(&store, 4);
        if (FAILED(hr))
        {
            return hr;
        }

        const GUID capture = {0xFB6C4281, 0x0353, 0x11D1, {0x90, 0x5F, 0x00, 0x00, 0xC0, 0xCC, 0x16, 0xBA}};
        store->SetGUID(MF_DEVICESTREAM_STREAM_CATEGORY, capture);
        store->SetUINT32(MF_DEVICESTREAM_STREAM_ID, 0);
        store->SetUINT32(MF_DEVICESTREAM_FRAMESERVER_SHARED, 1);
        store->SetUINT32(MF_DEVICESTREAM_ATTRIBUTE_FRAMESOURCE_TYPES, MFFrameSourceTypes_Color);
        *result = store;
        return S_OK;
    }

    STDMETHODIMP SetD3DManager(IUnknown *) override { return S_OK; }

    STDMETHODIMP SetMediaType(DWORD, IMFMediaType *type) override;

    STDMETHODIMP GetService(REFGUID, REFIID, LPVOID *object) override
    {
        if (object != nullptr)
        {
            *object = nullptr;
        }

        return MF_E_UNSUPPORTED_SERVICE;
    }

    STDMETHODIMP SetDefaultAllocator(DWORD streamId, IUnknown *allocator) override;

    STDMETHODIMP GetAllocatorUsage(DWORD streamId, DWORD *inputStreamId, MFSampleAllocatorUsage *usage) override
    {
        if (inputStreamId == nullptr || usage == nullptr)
        {
            return E_POINTER;
        }

        *inputStreamId = streamId;
        *usage = MFSampleAllocatorUsage_DoesNotAllocate;
        return S_OK;
    }

    HRESULT NotifyStream(MediaEventType type, const PROPVARIANT *value);
    void RunStream(bool running);
    HRESULT EnsureAttributes();

private:
    long refs;
    CRITICAL_SECTION lock;
    IMFMediaEventQueue *events;
    IMFPresentationDescriptor *descriptor;
    IMFAttributes *attributes;
    IMFSensorProfileCollection *profiles;
    Stream *stream;
    bool started;
    bool shutdown;
};

class Stream : public IMFMediaStream
{
public:
    explicit Stream(Source *parent) : refs(1), source(parent), events(nullptr), descriptor(nullptr), allocator(nullptr), running(false), shutdown(false), wake(nullptr), pump(nullptr), tokenCount(0)
    {
        InitializeCriticalSection(&lock);
        wake = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    }

    ~Stream()
    {
        DropRequests();
        if (wake != nullptr)
        {
            CloseHandle(wake);
        }

        if (pump != nullptr)
        {
            CloseHandle(pump);
        }

        if (events != nullptr)
        {
            events->Release();
        }

        if (descriptor != nullptr)
        {
            descriptor->Release();
        }

        if (allocator != nullptr)
        {
            allocator->Release();
        }

        DeleteCriticalSection(&lock);
    }

    HRESULT Initialize(IMFStreamDescriptor *streamDescriptor)
    {
        descriptor = streamDescriptor;
        descriptor->AddRef();
        return MFCreateEventQueue(&events);
    }

    STDMETHODIMP QueryInterface(REFIID riid, void **object) override
    {
        if (object == nullptr)
        {
            return E_POINTER;
        }

        if (riid == __uuidof(IUnknown) || riid == __uuidof(IMFMediaEventGenerator) || riid == __uuidof(IMFMediaStream))
        {
            *object = static_cast<IMFMediaStream *>(this);
            AddRef();
            return S_OK;
        }

        *object = nullptr;
        return E_NOINTERFACE;
    }

    STDMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&refs); }

    STDMETHODIMP_(ULONG) Release() override
    {
        auto left = InterlockedDecrement(&refs);
        if (left == 0)
        {
            delete this;
        }

        return left;
    }

    STDMETHODIMP GetEvent(DWORD flags, IMFMediaEvent **event) override { return events == nullptr ? MF_E_SHUTDOWN : events->GetEvent(flags, event); }
    STDMETHODIMP BeginGetEvent(IMFAsyncCallback *callback, IUnknown *state) override { return events == nullptr ? MF_E_SHUTDOWN : events->BeginGetEvent(callback, state); }
    STDMETHODIMP EndGetEvent(IMFAsyncResult *result, IMFMediaEvent **event) override { return events == nullptr ? MF_E_SHUTDOWN : events->EndGetEvent(result, event); }
    STDMETHODIMP QueueEvent(MediaEventType type, REFGUID extended, HRESULT status, const PROPVARIANT *value) override
    {
        return events == nullptr ? MF_E_SHUTDOWN : events->QueueEventParamVar(type, extended, status, value);
    }

    STDMETHODIMP GetMediaSource(IMFMediaSource **mediaSource) override
    {
        if (mediaSource == nullptr)
        {
            return E_POINTER;
        }

        EnterCriticalSection(&lock);
        if (shutdown || source == nullptr)
        {
            LeaveCriticalSection(&lock);
            return MF_E_SHUTDOWN;
        }

        *mediaSource = source;
        source->AddRef();
        LeaveCriticalSection(&lock);
        return S_OK;
    }

    STDMETHODIMP GetStreamDescriptor(IMFStreamDescriptor **streamDescriptor) override
    {
        if (streamDescriptor == nullptr)
        {
            return E_POINTER;
        }

        EnterCriticalSection(&lock);
        if (shutdown || descriptor == nullptr)
        {
            LeaveCriticalSection(&lock);
            return MF_E_SHUTDOWN;
        }

        descriptor->AddRef();
        *streamDescriptor = descriptor;
        LeaveCriticalSection(&lock);
        return S_OK;
    }

    STDMETHODIMP RequestSample(IUnknown *token) override;

    HRESULT Notify(MediaEventType type, const PROPVARIANT *value)
    {
        return events == nullptr ? MF_E_SHUTDOWN : events->QueueEventParamVar(type, GUID_NULL, S_OK, value);
    }

    void Run(bool value)
    {
        EnterCriticalSection(&lock);
        running = value;
        LeaveCriticalSection(&lock);
        if (!value)
        {
            DropRequests();
        }
    }

    // The frame server asks for a sample before the frame exists. Each request waits here and is answered by the
    // pump thread when the Nexus app publishes the next frame, so apps get every phone frame once, on its own beat.
    void PumpLoop()
    {
        timeBeginPeriod(1);
        LONG sent = -1;
        ULONGLONG sentAt = 0;
        LONG64 lastTime = 0;
        for (;;)
        {
            EnterCriticalSection(&lock);
            auto stop = shutdown;
            auto waiting = running && tokenCount > 0;
            LeaveCriticalSection(&lock);
            if (stop)
            {
                break;
            }

            if (!waiting)
            {
                WaitForSingleObject(wake, 100);
                continue;
            }

            auto now = GetTickCount64();
            auto fresh = CurrentFrame() != sent;
            if (!fresh && sent != -1 && now - sentAt < kRepeatMs)
            {
                auto ready = SourceReadyEvent();
                if (ready != nullptr)
                {
                    HANDLE handles[2] = {wake, ready};
                    WaitForMultipleObjects(2, handles, FALSE, static_cast<DWORD>(kRepeatMs - (now - sentAt)));
                }
                else
                {
                    WaitForSingleObject(wake, 1);
                }

                continue;
            }

            IUnknown *token = nullptr;
            EnterCriticalSection(&lock);
            auto have = running && !shutdown && tokenCount > 0;
            if (have)
            {
                token = tokens[0];
                for (int index = 1; index < tokenCount; index++)
                {
                    tokens[index - 1] = tokens[index];
                }

                tokenCount--;
            }

            LeaveCriticalSection(&lock);
            if (!have)
            {
                continue;
            }

            LONG copied = 0;
            Send(token, &copied, &lastTime);
            if (token != nullptr)
            {
                token->Release();
            }

            sent = copied;
            sentAt = GetTickCount64();
        }

        timeEndPeriod(1);
    }

    void AcceptAllocator(IUnknown *unknown)
    {
        IMFVideoSampleAllocator *next = nullptr;
        if (unknown != nullptr)
        {
            unknown->QueryInterface(IID_PPV_ARGS(&next));
        }

        EnterCriticalSection(&lock);
        if (allocator != nullptr)
        {
            allocator->Release();
        }

        allocator = next;
        LeaveCriticalSection(&lock);
    }

    void Detach()
    {
        EnterCriticalSection(&lock);
        shutdown = true;
        running = false;
        source = nullptr;
        auto *thread = pump;
        LeaveCriticalSection(&lock);
        if (wake != nullptr)
        {
            SetEvent(wake);
        }

        if (thread != nullptr && GetThreadId(thread) != GetCurrentThreadId())
        {
            WaitForSingleObject(thread, 1000);
        }

        DropRequests();
        if (events != nullptr)
        {
            events->Shutdown();
        }
    }

private:
    // A frame is sent again after this long without a new one, so an app keeps getting pictures while the phone is paused.
    static const ULONGLONG kRepeatMs = 200;
    static const int kMaxTokens = 16;

    HRESULT Send(IUnknown *token, LONG *copied, LONG64 *lastTime);

    void DropRequests()
    {
        IUnknown *dropped[kMaxTokens] = {};
        EnterCriticalSection(&lock);
        auto count = tokenCount;
        for (int index = 0; index < count; index++)
        {
            dropped[index] = tokens[index];
            tokens[index] = nullptr;
        }

        tokenCount = 0;
        LeaveCriticalSection(&lock);
        for (int index = 0; index < count; index++)
        {
            if (dropped[index] != nullptr)
            {
                dropped[index]->Release();
            }
        }
    }

    static DWORD WINAPI PumpThread(void *self)
    {
        auto *stream = static_cast<Stream *>(self);
        stream->PumpLoop();
        stream->Release();
        return 0;
    }

    long refs;
    CRITICAL_SECTION lock;
    Source *source;
    IMFMediaEventQueue *events;
    IMFStreamDescriptor *descriptor;
    IMFVideoSampleAllocator *allocator;
    bool running;
    bool shutdown;
    HANDLE wake;
    HANDLE pump;
    IUnknown *tokens[kMaxTokens] = {};
    int tokenCount;
};

class Activation : public IMFActivate
{
public:
    Activation() : refs(1), store(nullptr), source(nullptr) { InterlockedIncrement(&g_objects); }

    ~Activation()
    {
        if (source != nullptr)
        {
            source->Release();
        }

        if (store != nullptr)
        {
            store->Release();
        }

        InterlockedDecrement(&g_objects);
    }

    HRESULT Initialize()
    {
        auto hr = MFCreateAttributes(&store, 4);
        if (SUCCEEDED(hr))
        {
            store->SetUINT32(MF_VIRTUALCAMERA_PROVIDE_ASSOCIATED_CAMERA_SOURCES, 0);
        }

        return hr;
    }

    STDMETHODIMP QueryInterface(REFIID riid, void **object) override
    {
        if (object == nullptr)
        {
            return E_POINTER;
        }

        if (riid == __uuidof(IUnknown) || riid == __uuidof(IMFAttributes) || riid == __uuidof(IMFActivate))
        {
            *object = static_cast<IMFActivate *>(this);
            AddRef();
            return S_OK;
        }

        *object = nullptr;
        return E_NOINTERFACE;
    }

    STDMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&refs); }

    STDMETHODIMP_(ULONG) Release() override
    {
        auto left = InterlockedDecrement(&refs);
        if (left == 0)
        {
            delete this;
        }

        return left;
    }

    STDMETHODIMP GetItem(REFGUID key, PROPVARIANT *value) override { return store->GetItem(key, value); }
    STDMETHODIMP GetItemType(REFGUID key, MF_ATTRIBUTE_TYPE *type) override { return store->GetItemType(key, type); }
    STDMETHODIMP CompareItem(REFGUID key, REFPROPVARIANT value, BOOL *result) override { return store->CompareItem(key, value, result); }
    STDMETHODIMP Compare(IMFAttributes *other, MF_ATTRIBUTES_MATCH_TYPE match, BOOL *result) override { return store->Compare(other, match, result); }
    STDMETHODIMP GetUINT32(REFGUID key, UINT32 *value) override { return store->GetUINT32(key, value); }
    STDMETHODIMP GetUINT64(REFGUID key, UINT64 *value) override { return store->GetUINT64(key, value); }
    STDMETHODIMP GetDouble(REFGUID key, double *value) override { return store->GetDouble(key, value); }
    STDMETHODIMP GetGUID(REFGUID key, GUID *value) override { return store->GetGUID(key, value); }
    STDMETHODIMP GetStringLength(REFGUID key, UINT32 *length) override { return store->GetStringLength(key, length); }
    STDMETHODIMP GetString(REFGUID key, LPWSTR value, UINT32 size, UINT32 *length) override { return store->GetString(key, value, size, length); }
    STDMETHODIMP GetAllocatedString(REFGUID key, LPWSTR *value, UINT32 *length) override { return store->GetAllocatedString(key, value, length); }
    STDMETHODIMP GetBlobSize(REFGUID key, UINT32 *size) override { return store->GetBlobSize(key, size); }
    STDMETHODIMP GetBlob(REFGUID key, UINT8 *buffer, UINT32 size, UINT32 *length) override { return store->GetBlob(key, buffer, size, length); }
    STDMETHODIMP GetAllocatedBlob(REFGUID key, UINT8 **buffer, UINT32 *size) override { return store->GetAllocatedBlob(key, buffer, size); }
    STDMETHODIMP GetUnknown(REFGUID key, REFIID riid, LPVOID *object) override { return store->GetUnknown(key, riid, object); }
    STDMETHODIMP SetItem(REFGUID key, REFPROPVARIANT value) override { return store->SetItem(key, value); }
    STDMETHODIMP DeleteItem(REFGUID key) override { return store->DeleteItem(key); }
    STDMETHODIMP DeleteAllItems() override { return store->DeleteAllItems(); }
    STDMETHODIMP SetUINT32(REFGUID key, UINT32 value) override { return store->SetUINT32(key, value); }
    STDMETHODIMP SetUINT64(REFGUID key, UINT64 value) override { return store->SetUINT64(key, value); }
    STDMETHODIMP SetDouble(REFGUID key, double value) override { return store->SetDouble(key, value); }
    STDMETHODIMP SetGUID(REFGUID key, REFGUID value) override { return store->SetGUID(key, value); }
    STDMETHODIMP SetString(REFGUID key, LPCWSTR value) override { return store->SetString(key, value); }
    STDMETHODIMP SetBlob(REFGUID key, const UINT8 *buffer, UINT32 size) override { return store->SetBlob(key, buffer, size); }
    STDMETHODIMP SetUnknown(REFGUID key, IUnknown *unknown) override { return store->SetUnknown(key, unknown); }
    STDMETHODIMP LockStore() override { return store->LockStore(); }
    STDMETHODIMP UnlockStore() override { return store->UnlockStore(); }
    STDMETHODIMP GetCount(UINT32 *count) override { return store->GetCount(count); }
    STDMETHODIMP GetItemByIndex(UINT32 index, GUID *key, PROPVARIANT *value) override { return store->GetItemByIndex(index, key, value); }
    STDMETHODIMP CopyAllItems(IMFAttributes *destination) override { return store->CopyAllItems(destination); }

    STDMETHODIMP ActivateObject(REFIID riid, void **object) override
    {
        if (object == nullptr)
        {
            return E_POINTER;
        }

        *object = nullptr;
        if (source == nullptr)
        {
            source = new (std::nothrow) Source();
            if (source == nullptr)
            {
                return E_OUTOFMEMORY;
            }

            auto hr = source->Initialize();
            if (FAILED(hr))
            {
                source->Release();
                source = nullptr;
                return hr;
            }
        }

        return source->QueryInterface(riid, object);
    }

    STDMETHODIMP ShutdownObject() override
    {
        if (source != nullptr)
        {
            source->Shutdown();
            source->Release();
            source = nullptr;
        }

        return S_OK;
    }

    STDMETHODIMP DetachObject() override
    {
        if (source != nullptr)
        {
            source->Release();
            source = nullptr;
        }

        return S_OK;
    }

private:
    long refs;
    IMFAttributes *store;
    Source *source;
};

class Factory : public IClassFactory
{
public:
    Factory() : refs(1) { InterlockedIncrement(&g_objects); }
    ~Factory() { InterlockedDecrement(&g_objects); }

    STDMETHODIMP QueryInterface(REFIID riid, void **object) override
    {
        if (object == nullptr)
        {
            return E_POINTER;
        }

        if (riid == __uuidof(IUnknown) || riid == __uuidof(IClassFactory))
        {
            *object = static_cast<IClassFactory *>(this);
            AddRef();
            return S_OK;
        }

        *object = nullptr;
        return E_NOINTERFACE;
    }

    STDMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&refs); }
    STDMETHODIMP_(ULONG) Release() override
    {
        auto left = InterlockedDecrement(&refs);
        if (left == 0)
        {
            delete this;
        }

        return left;
    }

    STDMETHODIMP CreateInstance(IUnknown *outer, REFIID riid, void **object) override
    {
        if (object == nullptr)
        {
            return E_POINTER;
        }

        *object = nullptr;
        if (outer != nullptr)
        {
            return CLASS_E_NOAGGREGATION;
        }

        if (riid == __uuidof(IMFActivate) || riid == __uuidof(IMFAttributes))
        {
            auto *activation = new (std::nothrow) Activation();
            if (activation == nullptr)
            {
                return E_OUTOFMEMORY;
            }

            auto hr = activation->Initialize();
            if (SUCCEEDED(hr))
            {
                hr = activation->QueryInterface(riid, object);
            }

            activation->Release();
            return hr;
        }

        auto *source = new (std::nothrow) Source();
        if (source == nullptr)
        {
            return E_OUTOFMEMORY;
        }

        auto hr = source->Initialize();
        if (SUCCEEDED(hr))
        {
            hr = source->QueryInterface(riid, object);
        }

        source->Release();
        return hr;
    }

    STDMETHODIMP LockServer(BOOL) override { return S_OK; }

private:
    long refs;
};

HRESULT Source::EnsureAttributes()
{
    if (attributes != nullptr)
    {
        return S_OK;
    }

    auto *activation = new (std::nothrow) Activation();
    if (activation == nullptr)
    {
        return E_OUTOFMEMORY;
    }

    auto hr = activation->Initialize();
    if (FAILED(hr))
    {
        activation->Release();
        return hr;
    }

    IMFSensorProfileCollection *collection = nullptr;
    if (SUCCEEDED(MFCreateSensorProfileCollection(&collection)))
    {
        const GUID legacy = {0xB4894D81, 0x62B7, 0x4EEC, {0x87, 0x40, 0x80, 0x65, 0x8C, 0x4A, 0x9D, 0x3E}};
        const GUID high = {0x566E6113, 0x8C35, 0x48E7, {0xB8, 0x9F, 0xD2, 0x3F, 0xDC, 0x12, 0x19, 0xDC}};
        IMFSensorProfile *profile = nullptr;
        if (SUCCEEDED(MFCreateSensorProfile(legacy, 0, nullptr, &profile)))
        {
            profile->AddProfileFilter(0, L"((RES==;FRT<=60,1;SUT==))");
            collection->AddProfile(profile);
            profile->Release();
        }

        if (SUCCEEDED(MFCreateSensorProfile(high, 0, nullptr, &profile)))
        {
            profile->AddProfileFilter(0, L"((RES==;FRT>=60,1;SUT==))");
            collection->AddProfile(profile);
            profile->Release();
        }

        activation->SetUnknown(MF_DEVICEMFT_SENSORPROFILE_COLLECTION, collection);
        profiles = collection;
        profiles->AddRef();
        collection->Release();
    }

    attributes = activation;
    return S_OK;
}

static HRESULT CreateFrameType(int width, int height, IMFMediaType **result)
{
    IMFMediaType *type = nullptr;
    auto hr = MFCreateMediaType(&type);
    if (FAILED(hr))
    {
        return hr;
    }

    type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
    MFSetAttributeSize(type, MF_MT_FRAME_SIZE, width, height);
    MFSetAttributeRatio(type, MF_MT_FRAME_RATE, 60, 1);
    MFSetAttributeRatio(type, MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    type->SetUINT32(MF_MT_ALL_SAMPLES_INDEPENDENT, TRUE);
    type->SetUINT32(MF_MT_FIXED_SIZE_SAMPLES, TRUE);
    type->SetUINT32(MF_MT_SAMPLE_SIZE, kFrameBytes);
    type->SetUINT32(MF_MT_DEFAULT_STRIDE, width);
    type->SetUINT32(MF_MT_AVG_BITRATE, static_cast<UINT32>(width) * height * 12 * 60);
    type->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_0_255);
    *result = type;
    return S_OK;
}

HRESULT Source::Initialize()
{
    auto hr = MFCreateEventQueue(&events);
    if (FAILED(hr))
    {
        return hr;
    }

    // Two shapes, the one the phone holds now first (the Nexus app says which with a named event): an app that takes the first, as most do, gets a
    // frame the picture fills. A phone turned later is fitted into the shape the app chose.
    auto sideways = EventExists(kSidewaysEvent);
    IMFMediaType *types[2] = {nullptr, nullptr};
    for (int index = 0; index < 2 && SUCCEEDED(hr); index++)
    {
        auto wide = (index == 0) == sideways;
        hr = CreateFrameType(wide ? kLong : kShort, wide ? kShort : kLong, &types[index]);
    }

    IMFStreamDescriptor *streamDescriptor = nullptr;
    if (SUCCEEDED(hr))
    {
        hr = MFCreateStreamDescriptor(0, 2, types, &streamDescriptor);
    }

    if (SUCCEEDED(hr))
    {
        IMFMediaTypeHandler *handler = nullptr;
        if (SUCCEEDED(streamDescriptor->GetMediaTypeHandler(&handler)))
        {
            handler->SetCurrentMediaType(types[0]);
            handler->Release();
        }
    }

    for (auto *type : types)
    {
        if (type != nullptr)
        {
            type->Release();
        }
    }

    if (FAILED(hr))
    {
        return hr;
    }

    hr = MFCreatePresentationDescriptor(1, &streamDescriptor, &descriptor);
    if (SUCCEEDED(hr))
    {
        descriptor->SelectStream(0);
        stream = new (std::nothrow) Stream(this);
        if (stream == nullptr)
        {
            hr = E_OUTOFMEMORY;
        }
        else
        {
            hr = stream->Initialize(streamDescriptor);
        }
    }

    streamDescriptor->Release();
    return hr;
}

// The app picked one of the two shapes. The stream reads it back when it fills a frame.
STDMETHODIMP Source::SetMediaType(DWORD, IMFMediaType *type)
{
    if (type == nullptr || descriptor == nullptr)
    {
        return S_OK;
    }

    UINT32 width = 0;
    UINT32 height = 0;
    if (FAILED(MFGetAttributeSize(type, MF_MT_FRAME_SIZE, &width, &height)) || !FrameShape(static_cast<int>(width), static_cast<int>(height)))
    {
        return MF_E_INVALIDMEDIATYPE;
    }

    BOOL selected = FALSE;
    IMFStreamDescriptor *streamDescriptor = nullptr;
    auto hr = descriptor->GetStreamDescriptorByIndex(0, &selected, &streamDescriptor);
    if (FAILED(hr))
    {
        return hr;
    }

    IMFMediaTypeHandler *handler = nullptr;
    hr = streamDescriptor->GetMediaTypeHandler(&handler);
    if (SUCCEEDED(hr))
    {
        hr = handler->SetCurrentMediaType(type);
        handler->Release();
    }

    streamDescriptor->Release();
    return hr;
}

HRESULT Source::NotifyStream(MediaEventType type, const PROPVARIANT *value)
{
    return stream == nullptr ? MF_E_SHUTDOWN : stream->Notify(type, value);
}

void Source::RunStream(bool running)
{
    if (stream != nullptr)
    {
        stream->Run(running);
    }
}

HRESULT Source::Start(IMFPresentationDescriptor *, const GUID *, const PROPVARIANT *startPosition)
{
    EnterCriticalSection(&lock);
    if (shutdown || stream == nullptr)
    {
        LeaveCriticalSection(&lock);
        return MF_E_SHUTDOWN;
    }

    auto first = !started;
    started = true;
    auto *local = stream;
    local->AddRef();
    LeaveCriticalSection(&lock);
    local->Run(true);
    PROPVARIANT empty{};
    PropVariantInit(&empty);
    auto *position = startPosition == nullptr ? &empty : startPosition;
    if (first)
    {
        events->QueueEventParamUnk(MENewStream, GUID_NULL, S_OK, local);
    }

    events->QueueEventParamVar(MESourceStarted, GUID_NULL, S_OK, position);
    local->Notify(MEStreamStarted, position);
    local->Release();
    return S_OK;
}

HRESULT Source::Stop()
{
    EnterCriticalSection(&lock);
    if (shutdown)
    {
        LeaveCriticalSection(&lock);
        return MF_E_SHUTDOWN;
    }

    LeaveCriticalSection(&lock);
    RunStream(false);
    PROPVARIANT empty{};
    PropVariantInit(&empty);
    if (events != nullptr)
    {
        events->QueueEventParamVar(MESourceStopped, GUID_NULL, S_OK, &empty);
    }

    NotifyStream(MEStreamStopped, &empty);
    return S_OK;
}

HRESULT Source::Pause()
{
    EnterCriticalSection(&lock);
    if (shutdown)
    {
        LeaveCriticalSection(&lock);
        return MF_E_SHUTDOWN;
    }

    LeaveCriticalSection(&lock);
    RunStream(false);
    PROPVARIANT empty{};
    PropVariantInit(&empty);
    if (events != nullptr)
    {
        events->QueueEventParamVar(MESourcePaused, GUID_NULL, S_OK, &empty);
    }

    NotifyStream(MEStreamPaused, &empty);
    return S_OK;
}

HRESULT Source::Shutdown()
{
    EnterCriticalSection(&lock);
    if (shutdown)
    {
        LeaveCriticalSection(&lock);
        return S_OK;
    }

    shutdown = true;
    auto *local = stream;
    stream = nullptr;
    LeaveCriticalSection(&lock);
    if (local != nullptr)
    {
        local->Detach();
        local->Release();
    }

    if (events != nullptr)
    {
        events->Shutdown();
    }

    if (descriptor != nullptr)
    {
        descriptor->Release();
        descriptor = nullptr;
    }

    if (attributes != nullptr)
    {
        attributes->Release();
        attributes = nullptr;
    }

    if (profiles != nullptr)
    {
        profiles->Release();
        profiles = nullptr;
    }

    return S_OK;
}

HRESULT Source::SetDefaultAllocator(DWORD, IUnknown *unknown)
{
    if (stream != nullptr)
    {
        stream->AcceptAllocator(unknown);
    }

    return S_OK;
}

HRESULT Stream::RequestSample(IUnknown *token)
{
    EnterCriticalSection(&lock);
    auto alive = !shutdown && running && events != nullptr;
    if (!alive)
    {
        LeaveCriticalSection(&lock);
        return MF_E_SHUTDOWN;
    }

    if (pump == nullptr && wake != nullptr)
    {
        AddRef();
        pump = CreateThread(nullptr, 0, PumpThread, this, 0, nullptr);
        if (pump == nullptr)
        {
            Release();
        }
    }

    auto queued = pump != nullptr && tokenCount < kMaxTokens;
    if (queued)
    {
        if (token != nullptr)
        {
            token->AddRef();
        }

        tokens[tokenCount++] = token;
    }

    LeaveCriticalSection(&lock);
    if (queued)
    {
        SetEvent(wake);
        return S_OK;
    }

    // No pump thread: answer at once with the newest frame, as before.
    LONG copied = 0;
    LONG64 lastTime = 0;
    return Send(token, &copied, &lastTime);
}

HRESULT Stream::Send(IUnknown *token, LONG *copied, LONG64 *lastTime)
{
    EnterCriticalSection(&lock);
    auto alive = !shutdown && running && events != nullptr;
    auto *queue = events;
    if (alive && queue != nullptr)
    {
        queue->AddRef();
    }

    // The shape the app chose: upright unless its media type says the frame lies on its side.
    int frameWidth = kShort;
    int frameHeight = kLong;
    IMFMediaTypeHandler *handler = nullptr;
    if (alive && descriptor != nullptr && SUCCEEDED(descriptor->GetMediaTypeHandler(&handler)) && handler != nullptr)
    {
        IMFMediaType *chosen = nullptr;
        if (SUCCEEDED(handler->GetCurrentMediaType(&chosen)) && chosen != nullptr)
        {
            UINT32 width = 0;
            UINT32 height = 0;
            if (SUCCEEDED(MFGetAttributeSize(chosen, MF_MT_FRAME_SIZE, &width, &height)) && FrameShape(static_cast<int>(width), static_cast<int>(height)))
            {
                frameWidth = static_cast<int>(width);
                frameHeight = static_cast<int>(height);
            }

            chosen->Release();
        }

        handler->Release();
    }

    LeaveCriticalSection(&lock);
    if (!alive || queue == nullptr)
    {
        if (queue != nullptr)
        {
            queue->Release();
        }

        return MF_E_SHUTDOWN;
    }

    IMFSample *sample = nullptr;
    auto hr = MFCreateSample(&sample);
    if (FAILED(hr))
    {
        queue->Release();
        return hr;
    }

    IMFMediaBuffer *created = nullptr;
    hr = MFCreate2DMediaBuffer(frameWidth, frameHeight, MFVideoFormat_NV12.Data1, FALSE, &created);
    if (FAILED(hr))
    {
        sample->Release();
        queue->Release();
        return hr;
    }

    sample->AddBuffer(created);
    IMF2DBuffer *plane = nullptr;
    hr = created->QueryInterface(IID_PPV_ARGS(&plane));
    if (FAILED(hr))
    {
        created->Release();
        sample->Release();
        queue->Release();
        return hr;
    }

    BYTE *scan = nullptr;
    LONG pitch = 0;
    LONG64 published = 0;
    hr = plane->Lock2D(&scan, &pitch);
    if (SUCCEEDED(hr))
    {
        if (scan == nullptr || pitch < frameWidth)
        {
            hr = E_FAIL;
        }
        else
        {
            *copied = CopyLatest(scan, static_cast<int>(pitch), frameWidth, frameHeight, &published);
        }

        plane->Unlock2D();
    }

    plane->Release();
    if (SUCCEEDED(hr))
    {
        // A new frame keeps the time the Nexus app published it, so apps see the phone's own spacing.
        auto now = static_cast<LONG64>(MFGetSystemTime());
        auto time = *copied != 0 && published > 0 && published <= now ? published : now;
        if (time <= *lastTime)
        {
            time = *lastTime + 1;
        }

        *lastTime = time;
        created->SetCurrentLength(kFrameBytes);
        sample->SetSampleTime(time);
        sample->SetSampleDuration(166667);
        sample->SetUINT32(MFSampleExtension_CleanPoint, TRUE);
        if (token != nullptr)
        {
            sample->SetUnknown(MFSampleExtension_Token, token);
        }

        hr = queue->QueueEventParamUnk(MEMediaSample, GUID_NULL, S_OK, sample);
    }

    created->Release();
    sample->Release();
    queue->Release();
    return hr;
}

extern "C" HRESULT WINAPI DllGetClassObject(REFCLSID clsid, REFIID riid, void **object)
{
    if (object == nullptr)
    {
        return E_POINTER;
    }

    *object = nullptr;
    if (clsid != CLSID_NexusCamera)
    {
        return CLASS_E_CLASSNOTAVAILABLE;
    }

    auto *factory = new (std::nothrow) Factory();
    if (factory == nullptr)
    {
        return E_OUTOFMEMORY;
    }

    auto hr = factory->QueryInterface(riid, object);
    factory->Release();
    return hr;
}

extern "C" HRESULT WINAPI DllCanUnloadNow()
{
    return g_objects == 0 ? S_OK : S_FALSE;
}

// Creates Nexus Camera and starts it. The source reads which frame to offer first while it is created.
static HRESULT StartCamera()
{
    auto sideways = g_sideways != nullptr;
    auto hr = MFCreateVirtualCamera(
        MFVirtualCameraType_SoftwareCameraSource,
        MFVirtualCameraLifetime_Session,
        MFVirtualCameraAccess_CurrentUser,
        kFriendlyName,
        kSourceId,
        nullptr,
        0,
        &g_camera);
    if (FAILED(hr))
    {
        g_camera = nullptr;
        return hr;
    }

    g_camera->SetUINT32(MF_VIRTUALCAMERA_PROVIDE_ASSOCIATED_CAMERA_SOURCES, 0);
    hr = g_camera->Start(nullptr);
    if (FAILED(hr))
    {
        g_camera->Release();
        g_camera = nullptr;
        return hr;
    }

    g_cameraSideways = sideways;
    return S_OK;
}

static void StopCamera()
{
    if (g_camera == nullptr)
    {
        return;
    }

    g_camera->Stop();
    g_camera->Remove();
    g_camera->Shutdown();
    g_camera->Release();
    g_camera = nullptr;
}

extern "C" __declspec(dllexport) int NexusCamera_Open()
{
    EnsureLock();
    EnterCriticalSection(&g_lock);
    if (g_camera != nullptr)
    {
        LeaveCriticalSection(&g_lock);
        return 0;
    }

    // Without a section of its own, for example while an older Frame Server still holds the frame file, the camera
    // is still registered: frames start once its source creates the Global section.
    auto hr = CreateMapping();
    if (FAILED(hr))
    {
        g_mapKind = 2;
    }

    hr = RegisterServer();
    if (FAILED(hr))
    {
        LeaveCriticalSection(&g_lock);
        return (2 << 16) | (static_cast<int>(hr) & 0xFFFF);
    }

    hr = MFStartup(MF_VERSION);
    if (FAILED(hr))
    {
        LeaveCriticalSection(&g_lock);
        return (3 << 16) | (static_cast<int>(hr) & 0xFFFF);
    }

    hr = StartCamera();
    if (FAILED(hr))
    {
        LeaveCriticalSection(&g_lock);
        return (4 << 16) | (static_cast<int>(hr) & 0xFFFF);
    }

    LeaveCriticalSection(&g_lock);
    return g_mapKind;
}

extern "C" __declspec(dllexport) void NexusCamera_Close()
{
    if (!g_lockReady)
    {
        return;
    }

    EnterCriticalSection(&g_lock);
    StopCamera();
    SetSideways(false);
    g_shapeLook = 0;

    if (g_frame != nullptr)
    {
        UnmapViewOfFile(g_frame);
        g_frame = nullptr;
    }

    if (g_mapping != nullptr)
    {
        CloseHandle(g_mapping);
        g_mapping = nullptr;
    }

    if (g_ready != nullptr)
    {
        CloseHandle(g_ready);
        g_ready = nullptr;
    }

    g_lastLook = 0;
    LeaveCriticalSection(&g_lock);
}

extern "C" __declspec(dllexport) int NexusCamera_Frame(const uint8_t *data, int rowPitch, int width, int height)
{
    if (!g_lockReady)
    {
        return static_cast<int>(E_FAIL);
    }

    EnterCriticalSection(&g_lock);
    Publish(data, rowPitch, width, height);
    LeaveCriticalSection(&g_lock);
    return 0;
}
