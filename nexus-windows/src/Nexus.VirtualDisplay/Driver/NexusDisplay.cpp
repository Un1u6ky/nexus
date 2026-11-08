// Nexus Display: an indirect display driver (IddCx, UMDF 2) that adds one monitor only while Nexus asks for it.
// It starts with no monitor. Nexus plugs one in with IOCTL_NEXUS_DISPLAY_ADD at the viewer's size and rate and
// unplugs it with IOCTL_NEXUS_DISPLAY_REMOVE, or when the handle that plugged it in closes (Nexus quit or crashed).
// The frames are only consumed here: Nexus captures the monitor like any other screen.
// Based on Microsoft's IddSampleDriver (Windows-driver-samples, MIT).

#define NOMINMAX
// wudfwdm.h brings ntstatus.h; keep windows.h from defining the same STATUS_ codes first.
#define WIN32_NO_STATUS
#include <windows.h>
#undef WIN32_NO_STATUS
#include <bugcodes.h>
#include <wudfwdm.h>
#include <wdf.h>
#include <iddcx.h>

#include <dxgi1_5.h>
#include <d3d11_2.h>
#include <avrt.h>
#include <wrl.h>

#include <algorithm>
#include <memory>
#include <mutex>
#include <vector>

#include <initguid.h>
#include "NexusDisplayControl.h"

using Microsoft::WRL::ComPtr;

namespace
{
    struct Mode
    {
        DWORD Width;
        DWORD Height;
        DWORD Rate;
    };

    // Windows keeps the monitor's settings under this container, so the same monitor comes back each time.
    // {DE9888F1-761C-4B72-BD9E-CDA92AAF180C}
    constexpr GUID MonitorContainer = { 0xde9888f1, 0x761c, 0x4b72, { 0xbd, 0x9e, 0xcd, 0xa9, 0x2a, 0xaf, 0x18, 0x0c } };

    // The requested mode first, so Windows starts the monitor in it, then the same size at the other rate and common sizes.
    std::vector<Mode> ModesFor(const Mode& wanted)
    {
        std::vector<Mode> list;
        auto add = [&list](DWORD width, DWORD height, DWORD rate)
        {
            for (const auto& mode : list)
            {
                if (mode.Width == width && mode.Height == height && mode.Rate == rate)
                {
                    return;
                }
            }

            list.push_back({ width, height, rate });
        };

        add(wanted.Width, wanted.Height, wanted.Rate);
        add(wanted.Width, wanted.Height, wanted.Rate == 60 ? 120 : 60);
        static const DWORD sizes[][2] = { { 3840, 2160 }, { 2560, 1600 }, { 2560, 1440 }, { 1920, 1200 }, { 1920, 1080 }, { 1600, 900 }, { 1280, 720 } };
        for (const auto& size : sizes)
        {
            add(size[0], size[1], 60);
        }

        return list;
    }

    void FillSignalInfo(DISPLAYCONFIG_VIDEO_SIGNAL_INFO& signal, const Mode& mode, bool monitorMode)
    {
        signal.totalSize.cx = signal.activeSize.cx = mode.Width;
        signal.totalSize.cy = signal.activeSize.cy = mode.Height;
        signal.AdditionalSignalInfo.vSyncFreqDivider = monitorMode ? 0 : 1;
        signal.AdditionalSignalInfo.videoStandard = 255;
        signal.vSyncFreq.Numerator = mode.Rate;
        signal.vSyncFreq.Denominator = 1;
        signal.hSyncFreq.Numerator = mode.Rate * mode.Height;
        signal.hSyncFreq.Denominator = 1;
        signal.scanLineOrdering = DISPLAYCONFIG_SCANLINE_ORDERING_PROGRESSIVE;
        signal.pixelRate = static_cast<UINT64>(mode.Rate) * mode.Width * mode.Height;
    }

    IDDCX_MONITOR_MODE MonitorMode(const Mode& mode, IDDCX_MONITOR_MODE_ORIGIN origin)
    {
        IDDCX_MONITOR_MODE result = {};
        result.Size = sizeof(result);
        result.Origin = origin;
        FillSignalInfo(result.MonitorVideoSignalInfo, mode, true);
        return result;
    }

    IDDCX_TARGET_MODE TargetMode(const Mode& mode)
    {
        IDDCX_TARGET_MODE result = {};
        result.Size = sizeof(result);
        FillSignalInfo(result.TargetVideoSignalInfo.targetVideoSignalInfo, mode, false);
        return result;
    }

    // A 128-byte EDID 1.4: maker NXS, name "Nexus Display", no timings (the driver lists the modes itself).
    void BuildEdid(BYTE (&edid)[128])
    {
        ZeroMemory(edid, sizeof(edid));
        const BYTE header[] = { 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00 };
        memcpy(edid, header, sizeof(header));
        // "NXS": five bits a letter, A = 1.
        const WORD maker = static_cast<WORD>((('N' - '@') << 10) | (('X' - '@') << 5) | ('S' - '@'));
        edid[8] = static_cast<BYTE>(maker >> 8);
        edid[9] = static_cast<BYTE>(maker & 0xFF);
        edid[10] = 0x01; // product 0x0001
        edid[12] = 0x01; // serial 1
        edid[17] = 2026 - 1990;
        edid[18] = 0x01; // EDID 1.4
        edid[19] = 0x04;
        edid[20] = 0x80; // digital input
        edid[21] = 0x3C; // 60 × 34 cm
        edid[22] = 0x22;
        edid[23] = 0x78; // gamma 2.2
        edid[24] = 0x02; // RGB colour
        const BYTE colour[] = { 0xEE, 0x91, 0xA3, 0x54, 0x4C, 0x99, 0x26, 0x0F, 0x50, 0x54 };
        memcpy(edid + 25, colour, sizeof(colour));
        for (int index = 38; index < 54; index++)
        {
            edid[index] = 0x01; // no standard timings
        }

        // Descriptor 1: monitor name.
        const char name[] = "Nexus Display";
        BYTE* descriptor = edid + 54;
        descriptor[3] = 0xFC;
        memset(descriptor + 5, ' ', 13);
        memcpy(descriptor + 5, name, sizeof(name) - 1);
        // Descriptor 2: serial text.
        const char serial[] = "NXS-1\n";
        descriptor = edid + 72;
        descriptor[3] = 0xFF;
        memset(descriptor + 5, ' ', 13);
        memcpy(descriptor + 5, serial, sizeof(serial) - 1);
        // Descriptors 3 and 4: dummy.
        edid[90 + 3] = 0x10;
        edid[108 + 3] = 0x10;

        BYTE sum = 0;
        for (int index = 0; index < 127; index++)
        {
            sum = static_cast<BYTE>(sum + edid[index]);
        }

        edid[127] = static_cast<BYTE>(0x100 - sum);
    }

    struct Direct3DDevice
    {
        explicit Direct3DDevice(LUID luid) : AdapterLuid(luid) {}

        HRESULT Init()
        {
            HRESULT hr = CreateDXGIFactory2(0, IID_PPV_ARGS(&Factory));
            if (FAILED(hr))
            {
                return hr;
            }

            hr = Factory->EnumAdapterByLuid(AdapterLuid, IID_PPV_ARGS(&Adapter));
            if (FAILED(hr))
            {
                return hr;
            }

            return D3D11CreateDevice(Adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                nullptr, 0, D3D11_SDK_VERSION, &Device, nullptr, &Context);
        }

        LUID AdapterLuid;
        ComPtr<IDXGIFactory5> Factory;
        ComPtr<IDXGIAdapter1> Adapter;
        ComPtr<ID3D11Device> Device;
        ComPtr<ID3D11DeviceContext> Context;
    };

    // Takes each frame Windows draws for the monitor and hands it straight back. Windows stops drawing if nobody does.
    class SwapChainProcessor
    {
    public:
        SwapChainProcessor(IDDCX_SWAPCHAIN swapChain, std::shared_ptr<Direct3DDevice> device, HANDLE frameEvent)
            : swapChain(swapChain), device(std::move(device)), frameEvent(frameEvent)
        {
            stopEvent = CreateEventW(nullptr, FALSE, FALSE, nullptr);
            thread = CreateThread(nullptr, 0, RunThread, this, 0, nullptr);
        }

        ~SwapChainProcessor()
        {
            SetEvent(stopEvent);
            if (thread)
            {
                WaitForSingleObject(thread, INFINITE);
                CloseHandle(thread);
            }

            CloseHandle(stopEvent);
        }

        SwapChainProcessor(const SwapChainProcessor&) = delete;
        SwapChainProcessor& operator=(const SwapChainProcessor&) = delete;

    private:
        static DWORD CALLBACK RunThread(LPVOID argument)
        {
            static_cast<SwapChainProcessor*>(argument)->Run();
            return 0;
        }

        void Run()
        {
            DWORD task = 0;
            HANDLE taskHandle = AvSetMmThreadCharacteristicsW(L"Distribution", &task);
            RunCore();
            // Deleting the swap chain makes Windows hand over a new one when it needs to.
            WdfObjectDelete(static_cast<WDFOBJECT>(swapChain));
            swapChain = nullptr;
            if (taskHandle)
            {
                AvRevertMmThreadCharacteristics(taskHandle);
            }
        }

        void RunCore()
        {
            ComPtr<IDXGIDevice> dxgiDevice;
            if (FAILED(device->Device.As(&dxgiDevice)))
            {
                return;
            }

            IDARG_IN_SWAPCHAINSETDEVICE setDevice = {};
            setDevice.pDevice = dxgiDevice.Get();
            if (FAILED(IddCxSwapChainSetDevice(swapChain, &setDevice)))
            {
                return;
            }

            for (;;)
            {
                IDARG_OUT_RELEASEANDACQUIREBUFFER buffer = {};
                HRESULT hr = IddCxSwapChainReleaseAndAcquireBuffer(swapChain, &buffer);
                if (hr == E_PENDING)
                {
                    HANDLE handles[] = { frameEvent, stopEvent };
                    DWORD wait = WaitForMultipleObjects(ARRAYSIZE(handles), handles, FALSE, 16);
                    if (wait == WAIT_OBJECT_0 || wait == WAIT_TIMEOUT)
                    {
                        continue;
                    }

                    break;
                }

                if (FAILED(hr))
                {
                    // The swap chain was abandoned, for example DXGI_ERROR_ACCESS_LOST.
                    break;
                }

                ComPtr<IDXGIResource> surface;
                surface.Attach(buffer.MetaData.pSurface);
                surface.Reset();
                if (FAILED(IddCxSwapChainFinishedProcessingFrame(swapChain)))
                {
                    break;
                }
            }
        }

        IDDCX_SWAPCHAIN swapChain;
        std::shared_ptr<Direct3DDevice> device;
        HANDLE frameEvent;
        HANDLE stopEvent = nullptr;
        HANDLE thread = nullptr;
    };

    struct MonitorState
    {
        std::unique_ptr<SwapChainProcessor> Processor;
    };

    struct MonitorWrapper
    {
        MonitorState* State;
    };

    class DeviceState;

    struct DeviceWrapper
    {
        DeviceState* State;
    };
}

WDF_DECLARE_CONTEXT_TYPE(DeviceWrapper);
WDF_DECLARE_CONTEXT_TYPE(MonitorWrapper);

namespace
{
    // One adapter with at most one monitor. Every call that changes the monitor holds `lock`.
    // IddCx calls back into the driver from inside IddCxMonitorArrival on the same thread (to read the modes),
    // so those callbacks take only `modesLock`, never `lock`: std::mutex throws when one thread locks it twice.
    class DeviceState
    {
    public:
        explicit DeviceState(WDFDEVICE device) : device(device)
        {
            BuildEdid(edid);
        }

        void InitAdapter()
        {
            IDDCX_ADAPTER_CAPS caps = {};
            caps.Size = sizeof(caps);
            caps.MaxMonitorsSupported = 1;
            caps.EndPointDiagnostics.Size = sizeof(caps.EndPointDiagnostics);
            caps.EndPointDiagnostics.GammaSupport = IDDCX_FEATURE_IMPLEMENTATION_NONE;
            caps.EndPointDiagnostics.TransmissionType = IDDCX_TRANSMISSION_TYPE_WIRED_OTHER;
            caps.EndPointDiagnostics.pEndPointFriendlyName = L"Nexus Display";
            caps.EndPointDiagnostics.pEndPointManufacturerName = L"Nexus";
            caps.EndPointDiagnostics.pEndPointModelName = L"Nexus Display";
            IDDCX_ENDPOINT_VERSION version = {};
            version.Size = sizeof(version);
            version.MajorVer = 1;
            caps.EndPointDiagnostics.pFirmwareVersion = &version;
            caps.EndPointDiagnostics.pHardwareVersion = &version;

            WDF_OBJECT_ATTRIBUTES attributes;
            WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attributes, DeviceWrapper);

            IDARG_IN_ADAPTER_INIT init = {};
            init.WdfDevice = device;
            init.pCaps = &caps;
            init.ObjectAttributes = &attributes;
            IDARG_OUT_ADAPTER_INIT result = {};
            if (NT_SUCCESS(IddCxAdapterInitAsync(&init, &result)))
            {
                std::lock_guard<std::mutex> guard(lock);
                adapter = result.AdapterObject;
                ready = false;
                monitor = nullptr;
                WdfObjectGet_DeviceWrapper(result.AdapterObject)->State = this;
            }
        }

        // The adapter is ready. If Nexus had a monitor before the device restarted, plug it in again.
        void AdapterReady(NTSTATUS status)
        {
            std::lock_guard<std::mutex> guard(lock);
            ready = NT_SUCCESS(status);
            if (ready && owner)
            {
                PlugIn();
            }
        }

        NTSTATUS Add(const NEXUS_DISPLAY_MODE& mode, WDFFILEOBJECT file)
        {
            if (mode.Version != NEXUS_DISPLAY_VERSION
                || mode.Width < 640 || mode.Width > 7680 || mode.Height < 480 || mode.Height > 4320
                || (mode.Width % 2) != 0 || (mode.Height % 2) != 0 || mode.Rate < 24 || mode.Rate > 240)
            {
                return STATUS_INVALID_PARAMETER;
            }

            std::lock_guard<std::mutex> guard(lock);
            if (!ready)
            {
                return STATUS_DEVICE_NOT_READY;
            }

            Unplug();
            {
                std::lock_guard<std::mutex> modesGuard(modesLock);
                wanted = { mode.Width, mode.Height, mode.Rate };
            }

            owner = file;
            NTSTATUS status = PlugIn();
            if (!NT_SUCCESS(status))
            {
                owner = nullptr;
            }

            return status;
        }

        void Remove()
        {
            std::lock_guard<std::mutex> guard(lock);
            Unplug();
            owner = nullptr;
        }

        // The handle that plugged the monitor in is gone: Nexus closed it, quit, or crashed.
        void FileClosed(WDFFILEOBJECT file)
        {
            std::lock_guard<std::mutex> guard(lock);
            if (owner == file)
            {
                Unplug();
                owner = nullptr;
            }
        }

        std::vector<Mode> Modes()
        {
            std::lock_guard<std::mutex> guard(modesLock);
            return ModesFor(wanted);
        }

    private:
        NTSTATUS PlugIn()
        {
            WDF_OBJECT_ATTRIBUTES attributes;
            WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attributes, MonitorWrapper);
            attributes.EvtCleanupCallback = [](WDFOBJECT object)
            {
                auto* wrapper = WdfObjectGet_MonitorWrapper(object);
                if (wrapper && wrapper->State)
                {
                    delete wrapper->State;
                    wrapper->State = nullptr;
                }
            };

            IDDCX_MONITOR_INFO info = {};
            info.Size = sizeof(info);
            info.MonitorType = DISPLAYCONFIG_OUTPUT_TECHNOLOGY_HDMI;
            info.ConnectorIndex = 0;
            info.MonitorDescription.Size = sizeof(info.MonitorDescription);
            info.MonitorDescription.Type = IDDCX_MONITOR_DESCRIPTION_TYPE_EDID;
            info.MonitorDescription.DataSize = sizeof(edid);
            info.MonitorDescription.pData = edid;
            info.MonitorContainerId = MonitorContainer;

            IDARG_IN_MONITORCREATE create = {};
            create.ObjectAttributes = &attributes;
            create.pMonitorInfo = &info;
            IDARG_OUT_MONITORCREATE created = {};
            NTSTATUS status = IddCxMonitorCreate(adapter, &create, &created);
            if (!NT_SUCCESS(status))
            {
                return status;
            }

            WdfObjectGet_MonitorWrapper(created.MonitorObject)->State = new MonitorState();
            IDARG_OUT_MONITORARRIVAL arrival = {};
            status = IddCxMonitorArrival(created.MonitorObject, &arrival);
            if (!NT_SUCCESS(status))
            {
                WdfObjectDelete(created.MonitorObject);
                return status;
            }

            monitor = created.MonitorObject;
            return STATUS_SUCCESS;
        }

        void Unplug()
        {
            if (monitor)
            {
                IddCxMonitorDeparture(monitor);
                monitor = nullptr;
            }
        }

        WDFDEVICE device;
        std::mutex lock;
        std::mutex modesLock;
        IDDCX_ADAPTER adapter = nullptr;
        IDDCX_MONITOR monitor = nullptr;
        WDFFILEOBJECT owner = nullptr;
        bool ready = false;
        Mode wanted = { 1920, 1080, 60 };
        BYTE edid[128];
    };

    // The EDID callback gets no adapter, and the driver has one device, so it reads the modes from here.
    DeviceState* g_state = nullptr;

    DeviceState* StateOf(WDFOBJECT object)
    {
        auto* wrapper = WdfObjectGet_DeviceWrapper(object);
        return wrapper ? wrapper->State : nullptr;
    }
}

extern "C" DRIVER_INITIALIZE DriverEntry;
EVT_WDF_DRIVER_DEVICE_ADD NexusDeviceAdd;
EVT_WDF_DEVICE_D0_ENTRY NexusDeviceD0Entry;
EVT_WDF_FILE_CLEANUP NexusFileCleanup;
EVT_IDD_CX_DEVICE_IO_CONTROL NexusIoControl;
EVT_IDD_CX_ADAPTER_INIT_FINISHED NexusAdapterInitFinished;
EVT_IDD_CX_ADAPTER_COMMIT_MODES NexusAdapterCommitModes;
EVT_IDD_CX_PARSE_MONITOR_DESCRIPTION NexusParseMonitorDescription;
EVT_IDD_CX_MONITOR_GET_DEFAULT_DESCRIPTION_MODES NexusMonitorGetDefaultModes;
EVT_IDD_CX_MONITOR_QUERY_TARGET_MODES NexusMonitorQueryModes;
EVT_IDD_CX_MONITOR_ASSIGN_SWAPCHAIN NexusMonitorAssignSwapChain;
EVT_IDD_CX_MONITOR_UNASSIGN_SWAPCHAIN NexusMonitorUnassignSwapChain;

extern "C" BOOL WINAPI DllMain(HINSTANCE, UINT, LPVOID)
{
    return TRUE;
}

_Use_decl_annotations_
extern "C" NTSTATUS DriverEntry(PDRIVER_OBJECT driverObject, PUNICODE_STRING registryPath)
{
    WDF_DRIVER_CONFIG config;
    WDF_DRIVER_CONFIG_INIT(&config, NexusDeviceAdd);
    WDF_OBJECT_ATTRIBUTES attributes;
    WDF_OBJECT_ATTRIBUTES_INIT(&attributes);
    return WdfDriverCreate(driverObject, registryPath, &attributes, &config, WDF_NO_HANDLE);
}

_Use_decl_annotations_
NTSTATUS NexusDeviceAdd(WDFDRIVER, PWDFDEVICE_INIT deviceInit)
{
    WDF_PNPPOWER_EVENT_CALLBACKS power;
    WDF_PNPPOWER_EVENT_CALLBACKS_INIT(&power);
    power.EvtDeviceD0Entry = NexusDeviceD0Entry;
    WdfDeviceInitSetPnpPowerEventCallbacks(deviceInit, &power);

    // Cleanup tells the driver when the handle that plugged the monitor in is closed.
    WDF_FILEOBJECT_CONFIG files;
    WDF_FILEOBJECT_CONFIG_INIT(&files, WDF_NO_EVENT_CALLBACK, WDF_NO_EVENT_CALLBACK, NexusFileCleanup);
    WdfDeviceInitSetFileObjectConfig(deviceInit, &files, WDF_NO_OBJECT_ATTRIBUTES);

    IDD_CX_CLIENT_CONFIG idd;
    IDD_CX_CLIENT_CONFIG_INIT(&idd);
    idd.EvtIddCxDeviceIoControl = NexusIoControl;
    idd.EvtIddCxAdapterInitFinished = NexusAdapterInitFinished;
    idd.EvtIddCxParseMonitorDescription = NexusParseMonitorDescription;
    idd.EvtIddCxMonitorGetDefaultDescriptionModes = NexusMonitorGetDefaultModes;
    idd.EvtIddCxMonitorQueryTargetModes = NexusMonitorQueryModes;
    idd.EvtIddCxAdapterCommitModes = NexusAdapterCommitModes;
    idd.EvtIddCxMonitorAssignSwapChain = NexusMonitorAssignSwapChain;
    idd.EvtIddCxMonitorUnassignSwapChain = NexusMonitorUnassignSwapChain;
    NTSTATUS status = IddCxDeviceInitConfig(deviceInit, &idd);
    if (!NT_SUCCESS(status))
    {
        return status;
    }

    WDF_OBJECT_ATTRIBUTES attributes;
    WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attributes, DeviceWrapper);
    attributes.EvtCleanupCallback = [](WDFOBJECT object)
    {
        auto* wrapper = WdfObjectGet_DeviceWrapper(object);
        if (wrapper && wrapper->State)
        {
            if (g_state == wrapper->State)
            {
                g_state = nullptr;
            }

            delete wrapper->State;
            wrapper->State = nullptr;
        }
    };

    WDFDEVICE device = nullptr;
    status = WdfDeviceCreate(&deviceInit, &attributes, &device);
    if (!NT_SUCCESS(status))
    {
        return status;
    }

    status = WdfDeviceCreateDeviceInterface(device, &GUID_NEXUS_DISPLAY_INTERFACE, nullptr);
    if (!NT_SUCCESS(status))
    {
        return status;
    }

    status = IddCxDeviceInitialize(device);
    auto* state = new DeviceState(device);
    WdfObjectGet_DeviceWrapper(device)->State = state;
    g_state = state;
    return status;
}

_Use_decl_annotations_
NTSTATUS NexusDeviceD0Entry(WDFDEVICE device, WDF_POWER_DEVICE_STATE)
{
    if (auto* state = StateOf(device))
    {
        state->InitAdapter();
    }

    return STATUS_SUCCESS;
}

_Use_decl_annotations_
VOID NexusFileCleanup(WDFFILEOBJECT file)
{
    if (auto* state = StateOf(WdfFileObjectGetDevice(file)))
    {
        state->FileClosed(file);
    }
}

_Use_decl_annotations_
VOID NexusIoControl(WDFDEVICE device, WDFREQUEST request, size_t, size_t, ULONG code)
{
    NTSTATUS status = STATUS_INVALID_DEVICE_REQUEST;
    auto* state = StateOf(device);
    if (!state)
    {
        status = STATUS_DEVICE_NOT_READY;
    }
    else if (code == IOCTL_NEXUS_DISPLAY_ADD)
    {
        NEXUS_DISPLAY_MODE* mode = nullptr;
        status = WdfRequestRetrieveInputBuffer(request, sizeof(NEXUS_DISPLAY_MODE), reinterpret_cast<PVOID*>(&mode), nullptr);
        if (NT_SUCCESS(status))
        {
            status = state->Add(*mode, WdfRequestGetFileObject(request));
        }
    }
    else if (code == IOCTL_NEXUS_DISPLAY_REMOVE)
    {
        state->Remove();
        status = STATUS_SUCCESS;
    }

    WdfRequestComplete(request, status);
}

_Use_decl_annotations_
NTSTATUS NexusAdapterInitFinished(IDDCX_ADAPTER adapter, const IDARG_IN_ADAPTER_INIT_FINISHED* args)
{
    if (auto* state = StateOf(adapter))
    {
        state->AdapterReady(args->AdapterInitStatus);
    }

    return STATUS_SUCCESS;
}

_Use_decl_annotations_
NTSTATUS NexusAdapterCommitModes(IDDCX_ADAPTER, const IDARG_IN_COMMITMODES*)
{
    // Nothing to set up: IddCx owns the swap chain.
    return STATUS_SUCCESS;
}

_Use_decl_annotations_
NTSTATUS NexusParseMonitorDescription(const IDARG_IN_PARSEMONITORDESCRIPTION* in, IDARG_OUT_PARSEMONITORDESCRIPTION* out)
{
    const auto modes = g_state ? g_state->Modes() : ModesFor({ 1920, 1080, 60 });
    out->MonitorModeBufferOutputCount = static_cast<UINT>(modes.size());
    if (in->MonitorModeBufferInputCount < modes.size())
    {
        // No buffer means Windows only asked for the count.
        return in->MonitorModeBufferInputCount > 0 ? STATUS_BUFFER_TOO_SMALL : STATUS_SUCCESS;
    }

    for (size_t index = 0; index < modes.size(); index++)
    {
        in->pMonitorModes[index] = MonitorMode(modes[index], IDDCX_MONITOR_MODE_ORIGIN_MONITORDESCRIPTOR);
    }

    out->PreferredMonitorModeIdx = 0;
    return STATUS_SUCCESS;
}

_Use_decl_annotations_
NTSTATUS NexusMonitorGetDefaultModes(IDDCX_MONITOR, const IDARG_IN_GETDEFAULTDESCRIPTIONMODES* in, IDARG_OUT_GETDEFAULTDESCRIPTIONMODES* out)
{
    const auto modes = g_state ? g_state->Modes() : ModesFor({ 1920, 1080, 60 });
    out->DefaultMonitorModeBufferOutputCount = static_cast<UINT>(modes.size());
    if (in->DefaultMonitorModeBufferInputCount == 0)
    {
        return STATUS_SUCCESS;
    }

    if (in->DefaultMonitorModeBufferInputCount < modes.size())
    {
        return STATUS_BUFFER_TOO_SMALL;
    }

    for (size_t index = 0; index < modes.size(); index++)
    {
        in->pDefaultMonitorModes[index] = MonitorMode(modes[index], IDDCX_MONITOR_MODE_ORIGIN_DRIVER);
    }

    out->PreferredMonitorModeIdx = 0;
    return STATUS_SUCCESS;
}

_Use_decl_annotations_
NTSTATUS NexusMonitorQueryModes(IDDCX_MONITOR, const IDARG_IN_QUERYTARGETMODES* in, IDARG_OUT_QUERYTARGETMODES* out)
{
    const auto modes = g_state ? g_state->Modes() : ModesFor({ 1920, 1080, 60 });
    out->TargetModeBufferOutputCount = static_cast<UINT>(modes.size());
    if (in->TargetModeBufferInputCount >= modes.size())
    {
        for (size_t index = 0; index < modes.size(); index++)
        {
            in->pTargetModes[index] = TargetMode(modes[index]);
        }
    }

    return STATUS_SUCCESS;
}

_Use_decl_annotations_
NTSTATUS NexusMonitorAssignSwapChain(IDDCX_MONITOR monitor, const IDARG_IN_SETSWAPCHAIN* args)
{
    auto* wrapper = WdfObjectGet_MonitorWrapper(monitor);
    if (!wrapper || !wrapper->State)
    {
        WdfObjectDelete(args->hSwapChain);
        return STATUS_SUCCESS;
    }

    wrapper->State->Processor.reset();
    auto device = std::make_shared<Direct3DDevice>(args->RenderAdapterLuid);
    if (FAILED(device->Init()))
    {
        // Deleting the swap chain makes Windows try again with a new one.
        WdfObjectDelete(args->hSwapChain);
    }
    else
    {
        wrapper->State->Processor = std::make_unique<SwapChainProcessor>(args->hSwapChain, device, args->hNextSurfaceAvailable);
    }

    return STATUS_SUCCESS;
}

_Use_decl_annotations_
NTSTATUS NexusMonitorUnassignSwapChain(IDDCX_MONITOR monitor)
{
    auto* wrapper = WdfObjectGet_MonitorWrapper(monitor);
    if (wrapper && wrapper->State)
    {
        wrapper->State->Processor.reset();
    }

    return STATUS_SUCCESS;
}
