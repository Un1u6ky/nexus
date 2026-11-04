#include <errno.h>
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugIn.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

enum {
    kBox = 2,
    kDevice = 3,
    kStream = 4
};

static const UInt32 kRate = 48000;
static const UInt32 kPeriod = 512;
static const UInt32 kCapacity = 48000;
static const UInt32 kMagic = 0x4E584D49;
static const char* kUID = "Nexus Microphone";
static const char* kBoxUID = "Nexus Microphone Box";

struct MicShare {
    UInt32 magic;
    UInt32 rate;
    UInt32 channels;
    volatile UInt32 write;
    SInt16 samples[48000];
};

static AudioServerPlugInDriverRef gDriver = NULL;
static AudioServerPlugInHostRef gHost = NULL;
static const UInt32 kLatency = 3840;
static const UInt32 kMaxLag = 7680;
static UInt32 gIOClients = 0;
static UInt64 gAnchorHost = 0;
static Float64 gTicksPerFrame = 0;
static struct MicShare* gShare = NULL;
static Float64 gCycleTime = -1.0;
static Float64 gCyclePos = 0;
static Boolean gCycleReady = false;
static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static _Atomic int gPublished = -1;
/* coreaudiod switches the input stream on and off for a client that sets stream
   usage. Discord and Telegram do. Refusing it stopped their capture from starting. */
static _Atomic UInt32 gStreamActive = 1;

/* The marker lives in this bundle. The audio host can read that directory and
   cannot read /tmp, so a marker there never showed or hid the device. */
static Boolean appAlive(void) {
    const char* path = "/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver/Contents/Resources/nexus-microphone-live";
    int fd = open(path, O_RDONLY);
    if (fd < 0) return false;
    char buffer[64];
    ssize_t count = read(fd, buffer, sizeof(buffer) - 1);
    close(fd);
    if (count <= 0) return false;
    buffer[count] = '\0';
    char* end = NULL;
    long pid = strtol(buffer, &end, 10);
    if (pid <= 1 || end == buffer) return false;
    char executable[PROC_PIDPATHINFO_MAXSIZE];
    int length = proc_pidpath((pid_t)pid, executable, sizeof(executable));
    if (length > 0) {
        const char* slash = strrchr(executable, '/');
        const char* name = slash ? slash + 1 : executable;
        return strcmp(name, "Nexus") == 0;
    }
    if (kill((pid_t)pid, 0) == 0) return true;
    return errno == EPERM;
}

static void publishChange(void) {
    if (!gHost || !gHost->PropertiesChanged) return;
    AudioObjectPropertyAddress plugin[] = {
        { kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
        { kAudioPlugInPropertyBoxList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
        { kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
    };
    gHost->PropertiesChanged(gHost, kAudioObjectPlugInObject, 3, plugin);
    AudioObjectPropertyAddress box[] = {
        { kAudioBoxPropertyAcquired, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
        { kAudioBoxPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
    };
    gHost->PropertiesChanged(gHost, kBox, 2, box);
    AudioObjectPropertyAddress device[] = {
        { kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
        { kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
    };
    gHost->PropertiesChanged(gHost, kDevice, 2, device);
}

static void* watchPresence(void* unused) {
    (void)unused;
    for (;;) {
        int now = appAlive() ? 1 : 0;
        int was = atomic_exchange_explicit(&gPublished, now, memory_order_acq_rel);
        if (was != now) publishChange();
        usleep(400000);
    }
    return NULL;
}

static void startWatch(void) {
    pthread_t thread;
    if (pthread_create(&thread, NULL, watchPresence, NULL) == 0) pthread_detach(thread);
}

static Boolean visible(void) {
    return appAlive();
}

static struct MicShare* mapShare(int fd) {
    if (fd < 0) return NULL;
    struct stat info;
    if (fstat(fd, &info) != 0 || info.st_size < (off_t)sizeof(struct MicShare)) {
        close(fd);
        return NULL;
    }
    void* pointer = mmap(NULL, sizeof(struct MicShare), PROT_READ, MAP_SHARED, fd, 0);
    close(fd);
    if (pointer == MAP_FAILED) return NULL;
    struct MicShare* share = pointer;
    if (share->magic != kMagic) {
        munmap(pointer, sizeof(struct MicShare));
        return NULL;
    }
    return share;
}

static void openShare(void) {
    if (gShare) return;
    const char* files[] = {
        "/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver/Contents/Resources/nexus-microphone",
        "/tmp/nexus-microphone"
    };
    for (size_t index = 0; index < 2; index++) {
        struct MicShare* share = mapShare(open(files[index], O_RDONLY));
        if (!share) continue;
        gShare = share;
        return;
    }
    struct MicShare* share = mapShare(shm_open("/nexus-microphone", O_RDONLY, 0));
    if (share) gShare = share;
}

static AudioStreamBasicDescription streamFormat(void) {
    AudioStreamBasicDescription format = {0};
    format.mSampleRate = kRate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    format.mBytesPerPacket = 8;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = 8;
    format.mChannelsPerFrame = 2;
    format.mBitsPerChannel = 32;
    return format;
}

static OSStatus writeBlock(const void* value, UInt32 valueSize, UInt32* size, void* data) {
    if (*size < valueSize) return kAudioHardwareBadPropertySizeError;
    if (data && valueSize > 0) memcpy(data, value, valueSize);
    *size = valueSize;
    return kAudioHardwareNoError;
}

static OSStatus writeString(CFStringRef string, UInt32* size, void* data) {
    return writeBlock(&string, sizeof(string), size, data);
}

static Boolean hasProperty(AudioObjectID object, const AudioObjectPropertyAddress* address) {
    switch (address->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyName:
        case kAudioObjectPropertyManufacturer:
        case kAudioObjectPropertyOwnedObjects:
            return true;
        default:
            break;
    }
    if (object == kAudioObjectPlugInObject) {
        switch (address->mSelector) {
            case kAudioPlugInPropertyDeviceList:
            case kAudioPlugInPropertyTranslateUIDToDevice:
            case kAudioPlugInPropertyBoxList:
            case kAudioPlugInPropertyTranslateUIDToBox:
            case kAudioPlugInPropertyClockDeviceList:
            case kAudioPlugInPropertyResourceBundle:
            case kAudioObjectPropertyCustomPropertyInfoList:
                return true;
            default:
                return false;
        }
    }
    if (object == kBox) {
        switch (address->mSelector) {
            case kAudioObjectPropertyModelName:
            case kAudioObjectPropertyIdentify:
            case kAudioObjectPropertySerialNumber:
            case kAudioObjectPropertyFirmwareVersion:
            case kAudioBoxPropertyBoxUID:
            case kAudioBoxPropertyTransportType:
            case kAudioBoxPropertyHasAudio:
            case kAudioBoxPropertyHasVideo:
            case kAudioBoxPropertyHasMIDI:
            case kAudioBoxPropertyIsProtected:
            case kAudioBoxPropertyAcquired:
            case kAudioBoxPropertyAcquisitionFailed:
            case kAudioBoxPropertyDeviceList:
                return true;
            default:
                return false;
        }
    }
    if (object == kDevice && (address->mSelector == kAudioDevicePropertyPreferredChannelsForStereo || address->mSelector == kAudioDevicePropertyPreferredChannelLayout)) {
        return address->mScope != kAudioObjectPropertyScopeOutput;
    }
    if (object == kDevice) {
        switch (address->mSelector) {
            case kAudioDevicePropertyDeviceUID:
            case kAudioDevicePropertyModelUID:
            case kAudioDevicePropertyTransportType:
            case kAudioDevicePropertyRelatedDevices:
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyDeviceIsRunning:
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
            case kAudioDevicePropertyNominalSampleRate:
            case kAudioDevicePropertyAvailableNominalSampleRates:
            case kAudioDevicePropertyZeroTimeStampPeriod:
            case kAudioDevicePropertyStreams:
            case kAudioObjectPropertyControlList:
            case kAudioDevicePropertyIsHidden:
            case kAudioDevicePropertyClockAlgorithm:
            case kAudioDevicePropertyClockIsStable:
            case kAudioObjectPropertyCustomPropertyInfoList:
                return true;
            default:
                return false;
        }
    }
    if (object == kStream) {
        switch (address->mSelector) {
            case kAudioStreamPropertyDirection:
            case kAudioStreamPropertyTerminalType:
            case kAudioStreamPropertyStartingChannel:
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats:
            case kAudioStreamPropertyIsActive:
            case kAudioStreamPropertyLatency:
                return true;
            default:
                return false;
        }
    }
    return false;
}

static OSStatus readProperty(AudioObjectID object, const AudioObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32* size, void* data) {
    if (address->mSelector == kAudioObjectPropertyBaseClass) {
        AudioClassID value = kAudioObjectClassID;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (address->mSelector == kAudioObjectPropertyClass) {
        AudioClassID value = kAudioStreamClassID;
        if (object == kAudioObjectPlugInObject) value = kAudioPlugInClassID;
        else if (object == kBox) value = kAudioBoxClassID;
        else if (object == kDevice) value = kAudioDeviceClassID;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (address->mSelector == kAudioObjectPropertyOwner) {
        AudioObjectID value = kAudioObjectUnknown;
        if (object == kBox || object == kDevice) value = kAudioObjectPlugInObject;
        else if (object == kStream) value = kDevice;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (address->mSelector == kAudioObjectPropertyName || address->mSelector == kAudioObjectPropertyManufacturer || address->mSelector == kAudioObjectPropertyModelName || address->mSelector == kAudioObjectPropertySerialNumber || address->mSelector == kAudioObjectPropertyFirmwareVersion || address->mSelector == kAudioBoxPropertyBoxUID || address->mSelector == kAudioPlugInPropertyResourceBundle) {
        const char* text = kUID;
        if (address->mSelector == kAudioObjectPropertyManufacturer || address->mSelector == kAudioObjectPropertyModelName) text = "Nexus";
        else if (address->mSelector == kAudioObjectPropertySerialNumber) text = "Nexus-Microphone-1";
        else if (address->mSelector == kAudioObjectPropertyFirmwareVersion) text = "1.0";
        else if (address->mSelector == kAudioBoxPropertyBoxUID) text = kBoxUID;
        else if (address->mSelector == kAudioPlugInPropertyResourceBundle) text = "";
        CFStringRef string = CFStringCreateWithCString(NULL, text, kCFStringEncodingUTF8);
        OSStatus status = writeString(string, size, data);
        if (status != kAudioHardwareNoError) CFRelease(string);
        return status;
    }
    if (address->mSelector == kAudioPlugInPropertyClockDeviceList || address->mSelector == kAudioObjectPropertyCustomPropertyInfoList) {
        *size = 0;
        return kAudioHardwareNoError;
    }
    if (object == kAudioObjectPlugInObject && address->mSelector == kAudioPlugInPropertyBoxList) {
        if (!visible()) {
            *size = 0;
            return kAudioHardwareNoError;
        }
        AudioObjectID value = kBox;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kAudioObjectPlugInObject && address->mSelector == kAudioPlugInPropertyDeviceList) {
        if (!visible()) {
            *size = 0;
            return kAudioHardwareNoError;
        }
        AudioObjectID value = kDevice;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kAudioObjectPlugInObject && (address->mSelector == kAudioPlugInPropertyTranslateUIDToDevice || address->mSelector == kAudioPlugInPropertyTranslateUIDToBox)) {
        AudioObjectID value = kAudioObjectUnknown;
        CFStringRef uid = NULL;
        if (qualifierSize == sizeof(CFStringRef) && qualifier) uid = *(CFStringRef*)qualifier;
        if (visible() && uid && address->mSelector == kAudioPlugInPropertyTranslateUIDToDevice && CFStringCompare(uid, CFSTR("Nexus Microphone"), 0) == kCFCompareEqualTo) value = kDevice;
        if (visible() && uid && address->mSelector == kAudioPlugInPropertyTranslateUIDToBox && CFStringCompare(uid, CFSTR("Nexus Microphone Box"), 0) == kCFCompareEqualTo) value = kBox;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kAudioObjectPlugInObject && address->mSelector == kAudioObjectPropertyOwnedObjects) {
        if (!visible()) {
            *size = 0;
            return kAudioHardwareNoError;
        }
        AudioObjectID values[2] = {kBox, kDevice};
        return writeBlock(values, sizeof(values), size, data);
    }
    if (object == kBox && address->mSelector == kAudioObjectPropertyOwnedObjects) {
        *size = 0;
        return kAudioHardwareNoError;
    }
    if (object == kBox && address->mSelector == kAudioObjectPropertyIdentify) {
        UInt32 value = 0;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kBox && address->mSelector == kAudioBoxPropertyHasAudio) {
        UInt32 value = 1;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kBox && address->mSelector == kAudioBoxPropertyAcquired) {
        UInt32 value = visible() ? 1 : 0;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kBox && (address->mSelector == kAudioBoxPropertyHasVideo || address->mSelector == kAudioBoxPropertyHasMIDI || address->mSelector == kAudioBoxPropertyIsProtected || address->mSelector == kAudioBoxPropertyAcquisitionFailed)) {
        UInt32 value = 0;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kBox && address->mSelector == kAudioBoxPropertyTransportType) {
        UInt32 value = kAudioDeviceTransportTypeVirtual;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kBox && address->mSelector == kAudioBoxPropertyDeviceList) {
        if (!visible()) {
            *size = 0;
            return kAudioHardwareNoError;
        }
        AudioObjectID value = kDevice;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioObjectPropertyOwnedObjects) {
        if (address->mScope == kAudioObjectPropertyScopeOutput) {
            *size = 0;
            return kAudioHardwareNoError;
        }
        AudioObjectID value = kStream;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyClockDomain) {
        UInt32 value = 0;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && (address->mSelector == kAudioDevicePropertyDeviceUID || address->mSelector == kAudioDevicePropertyModelUID)) {
        CFStringRef string = CFStringCreateWithCString(NULL, kUID, kCFStringEncodingUTF8);
        OSStatus status = writeString(string, size, data);
        if (status != kAudioHardwareNoError) CFRelease(string);
        return status;
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyTransportType) {
        UInt32 value = kAudioDeviceTransportTypeVirtual;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyRelatedDevices) {
        AudioObjectID value = kDevice;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyDeviceIsAlive) {
        UInt32 value = visible() ? 1 : 0;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyDeviceIsRunning) {
        UInt32 value = gIOClients > 0;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyDeviceCanBeDefaultDevice) {
        // Sound settings lists an input that can be selected. Saying yes on the output
        // scope makes Discord treat this microphone as a speaker and hide AirPods.
        // Only the output scope says no: coreaudiod and capture frameworks ask on the
        // global or wildcard scope, and a no there kept other apps from reading the input.
        UInt32 value = address->mScope == kAudioObjectPropertyScopeOutput ? 0 : 1;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyClockAlgorithm) {
        UInt32 value = kAudioDeviceClockAlgorithmRaw;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyClockIsStable) {
        UInt32 value = 1;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyDeviceCanBeDefaultSystemDevice) {
        UInt32 value = 0;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && (address->mSelector == kAudioDevicePropertyLatency || address->mSelector == kAudioDevicePropertySafetyOffset)) {
        UInt32 value = 0;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyNominalSampleRate) {
        Float64 value = kRate;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyAvailableNominalSampleRates) {
        AudioValueRange value = {kRate, kRate};
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyZeroTimeStampPeriod) {
        UInt32 value = kPeriod;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyStreams) {
        if (address->mScope == kAudioObjectPropertyScopeOutput) {
            *size = 0;
            return kAudioHardwareNoError;
        }
        AudioObjectID value = kStream;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioObjectPropertyControlList) {
        *size = 0;
        return kAudioHardwareNoError;
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyPreferredChannelsForStereo) {
        if (address->mScope == kAudioObjectPropertyScopeOutput) return kAudioHardwareUnknownPropertyError;
        UInt32 value[2] = {1, 2};
        return writeBlock(value, sizeof(value), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyPreferredChannelLayout) {
        if (address->mScope == kAudioObjectPropertyScopeOutput) return kAudioHardwareUnknownPropertyError;
        AudioChannelLayout layout = {0};
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo;
        return writeBlock(&layout, offsetof(AudioChannelLayout, mChannelDescriptions), size, data);
    }
    if (object == kDevice && address->mSelector == kAudioDevicePropertyIsHidden) {
        UInt32 value = visible() ? 0 : 1;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kStream && address->mSelector == kAudioStreamPropertyDirection) {
        UInt32 value = 1;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kStream && address->mSelector == kAudioStreamPropertyTerminalType) {
        UInt32 value = kAudioStreamTerminalTypeMicrophone;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kStream && address->mSelector == kAudioStreamPropertyStartingChannel) {
        UInt32 value = 1;
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kStream && (address->mSelector == kAudioStreamPropertyVirtualFormat || address->mSelector == kAudioStreamPropertyPhysicalFormat)) {
        AudioStreamBasicDescription format = streamFormat();
        return writeBlock(&format, sizeof(format), size, data);
    }
    if (object == kStream && (address->mSelector == kAudioStreamPropertyAvailableVirtualFormats || address->mSelector == kAudioStreamPropertyAvailablePhysicalFormats)) {
        AudioStreamRangedDescription format = {0};
        format.mFormat = streamFormat();
        format.mSampleRateRange.mMinimum = kRate;
        format.mSampleRateRange.mMaximum = kRate;
        return writeBlock(&format, sizeof(format), size, data);
    }
    if (object == kStream && address->mSelector == kAudioStreamPropertyIsActive) {
        UInt32 value = atomic_load(&gStreamActive);
        return writeBlock(&value, sizeof(value), size, data);
    }
    if (object == kStream && address->mSelector == kAudioStreamPropertyLatency) {
        // coreaudiod reads this while it starts IO and does not ask first whether it exists.
        UInt32 value = 0;
        return writeBlock(&value, sizeof(value), size, data);
    }
    return kAudioHardwareUnknownPropertyError;
}

static Boolean sameUUID(REFIID uuid, CFUUIDRef other) {
    CFUUIDBytes bytes = CFUUIDGetUUIDBytes(other);
    return memcmp(&uuid, &bytes, sizeof(bytes)) == 0;
}

static HRESULT NexusQueryInterface(void* driver, REFIID uuid, LPVOID* interface) {
    if (sameUUID(uuid, IUnknownUUID) || sameUUID(uuid, kAudioServerPlugInDriverInterfaceUUID)) {
        *interface = gDriver;
        return S_OK;
    }
    return E_NOINTERFACE;
}

static ULONG NexusAddRef(void* driver) {
    (void)driver;
    return 1;
}

static ULONG NexusRelease(void* driver) {
    (void)driver;
    return 1;
}

static OSStatus NexusInitialize(AudioServerPlugInDriverRef driver, AudioServerPlugInHostRef host) {
    (void)driver;
    gHost = host;
    mach_timebase_info_data_t info;
    mach_timebase_info(&info);
    gTicksPerFrame = (1000000000.0 / kRate) * ((Float64)info.denom / (Float64)info.numer);
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, startWatch);
    return kAudioHardwareNoError;
}

static OSStatus NexusCreateDevice(AudioServerPlugInDriverRef driver, CFDictionaryRef description, const AudioServerPlugInClientInfo* client, AudioObjectID* device) {
    (void)driver; (void)description; (void)client; (void)device;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus NexusDestroyDevice(AudioServerPlugInDriverRef driver, AudioObjectID device) {
    (void)driver; (void)device;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus NexusAddDeviceClient(AudioServerPlugInDriverRef driver, AudioObjectID device, const AudioServerPlugInClientInfo* client) {
    (void)driver; (void)device; (void)client;
    return kAudioHardwareNoError;
}

static OSStatus NexusRemoveDeviceClient(AudioServerPlugInDriverRef driver, AudioObjectID device, const AudioServerPlugInClientInfo* client) {
    (void)driver; (void)device; (void)client;
    return kAudioHardwareNoError;
}

static OSStatus NexusPerformConfiguration(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt64 action, void* info) {
    (void)driver; (void)device; (void)action; (void)info;
    return kAudioHardwareNoError;
}

static OSStatus NexusAbortConfiguration(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt64 action, void* info) {
    (void)driver; (void)device; (void)action; (void)info;
    return kAudioHardwareNoError;
}

static Boolean NexusHasProperty(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client, const AudioObjectPropertyAddress* address) {
    (void)driver; (void)client;
    return hasProperty(object, address);
}

static OSStatus NexusIsPropertySettable(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client, const AudioObjectPropertyAddress* address, Boolean* settable) {
    (void)driver; (void)client;
    if (!hasProperty(object, address)) return kAudioHardwareUnknownPropertyError;
    *settable = (object == kBox && (address->mSelector == kAudioObjectPropertyName || address->mSelector == kAudioObjectPropertyIdentify || address->mSelector == kAudioBoxPropertyAcquired))
        || (object == kStream && address->mSelector == kAudioStreamPropertyIsActive);
    return kAudioHardwareNoError;
}

static OSStatus NexusGetPropertyDataSize(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client, const AudioObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32* size) {
    (void)driver; (void)client;
    if (!hasProperty(object, address)) return kAudioHardwareUnknownPropertyError;
    UInt32 scratch = 256;
    UInt8 data[256];
    OSStatus status = readProperty(object, address, qualifierSize, qualifier, &scratch, data);
    if (status != kAudioHardwareNoError) return status;
    *size = scratch;
    switch (address->mSelector) {
        case kAudioObjectPropertyName:
        case kAudioObjectPropertyManufacturer:
        case kAudioObjectPropertyModelName:
        case kAudioObjectPropertySerialNumber:
        case kAudioObjectPropertyFirmwareVersion:
        case kAudioBoxPropertyBoxUID:
        case kAudioPlugInPropertyResourceBundle:
        case kAudioDevicePropertyDeviceUID:
        case kAudioDevicePropertyModelUID:
            CFRelease(*(CFStringRef*)data);
            break;
        default:
            break;
    }
    return kAudioHardwareNoError;
}

static OSStatus NexusGetPropertyData(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client, const AudioObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32 inSize, UInt32* outSize, void* data) {
    (void)driver; (void)client;
    if (!hasProperty(object, address)) return kAudioHardwareUnknownPropertyError;
    UInt32 size = inSize;
    OSStatus status = readProperty(object, address, qualifierSize, qualifier, &size, data);
    if (outSize) *outSize = size;
    return status;
}

static OSStatus NexusSetPropertyData(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client, const AudioObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32 size, const void* data) {
    (void)driver; (void)client; (void)qualifierSize; (void)qualifier;
    if (object == kDevice && address->mSelector == kAudioDevicePropertyNominalSampleRate && size == sizeof(Float64) && data && *(const Float64*)data == kRate) {
        return kAudioHardwareNoError;
    }
    if (object == kBox && (address->mSelector == kAudioObjectPropertyName || address->mSelector == kAudioObjectPropertyIdentify || address->mSelector == kAudioBoxPropertyAcquired)) {
        return kAudioHardwareNoError;
    }
    if (object == kStream && address->mSelector == kAudioStreamPropertyIsActive) {
        if (size < sizeof(UInt32) || !data) return kAudioHardwareBadPropertySizeError;
        UInt32 value = *(const UInt32*)data ? 1 : 0;
        if (atomic_exchange(&gStreamActive, value) != value && gHost && gHost->PropertiesChanged) {
            AudioObjectPropertyAddress changed = { kAudioStreamPropertyIsActive, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
            gHost->PropertiesChanged(gHost, kStream, 1, &changed);
        }
        return kAudioHardwareNoError;
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus NexusStartIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client) {
    (void)driver; (void)device; (void)client;
    pthread_mutex_lock(&gLock);
    if (gIOClients == 0) gAnchorHost = mach_absolute_time();
    gIOClients += 1;
    openShare();
    pthread_mutex_unlock(&gLock);
    return kAudioHardwareNoError;
}

static OSStatus NexusStopIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client) {
    (void)driver; (void)device; (void)client;
    pthread_mutex_lock(&gLock);
    if (gIOClients > 0) gIOClients -= 1;
    if (gIOClients == 0) gCycleReady = false;
    pthread_mutex_unlock(&gLock);
    return kAudioHardwareNoError;
}

static OSStatus NexusGetZeroTimeStamp(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client, Float64* sampleTime, UInt64* hostTime, UInt64* seed) {
    (void)driver; (void)device; (void)client;
    UInt64 now = mach_absolute_time();
    if (gAnchorHost == 0 || gTicksPerFrame <= 0) {
        *sampleTime = 0;
        *hostTime = now;
        *seed = 1;
        return kAudioHardwareNoError;
    }
    Float64 frames = (Float64)(now - gAnchorHost) / gTicksPerFrame;
    UInt64 periods = (UInt64)(frames / kPeriod);
    *sampleTime = (Float64)(periods * kPeriod);
    *hostTime = gAnchorHost + (UInt64)((Float64)(periods * kPeriod) * gTicksPerFrame);
    *seed = 1;
    return kAudioHardwareNoError;
}

static OSStatus NexusWillDoIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client, UInt32 operation, Boolean* willDo, Boolean* inPlace) {
    (void)driver; (void)device; (void)client;
    *willDo = operation == kAudioServerPlugInIOOperationReadInput;
    *inPlace = true;
    return kAudioHardwareNoError;
}

static OSStatus NexusBeginIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo* info) {
    (void)driver; (void)device; (void)client; (void)operation; (void)frames; (void)info;
    return kAudioHardwareNoError;
}

static OSStatus NexusDoIO(AudioServerPlugInDriverRef driver, AudioObjectID device, AudioObjectID stream, UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo* info, void* mainBuffer, void* secondaryBuffer) {
    (void)driver; (void)device; (void)stream; (void)operation; (void)client; (void)secondaryBuffer;
    Float32* out = mainBuffer;
    if (!out || frames == 0) return kAudioHardwareNoError;
    memset(out, 0, (size_t)frames * 8);
    if (!gShare) openShare();
    struct MicShare* share = gShare;
    if (!share || share->magic != kMagic) return kAudioHardwareNoError;
    UInt32 cursor = atomic_load_explicit((_Atomic UInt32*)&share->write, memory_order_acquire);
    Float64 sampleTime = 0;
    if (info && (info->mInputTime.mFlags & kAudioTimeStampSampleTimeValid)) {
        sampleTime = info->mInputTime.mSampleTime;
    } else if (gAnchorHost != 0 && gTicksPerFrame > 0) {
        Float64 framesNow = (Float64)(mach_absolute_time() - gAnchorHost) / gTicksPerFrame;
        sampleTime = (Float64)((UInt64)(framesNow / kPeriod) * kPeriod);
    }
    if (sampleTime != gCycleTime) {
        Float64 next = gCyclePos + (gCycleReady ? sampleTime - gCycleTime : 0);
        Float64 lag = (Float64)cursor - next;
        if (!gCycleReady || lag > (Float64)kMaxLag || lag < -(Float64)kCapacity) {
            if (cursor < kLatency) return kAudioHardwareNoError;
            next = (Float64)cursor - (Float64)kLatency;
            gCycleReady = true;
        } else if (next > (Float64)cursor) {
            next = (Float64)cursor;
        }
        gCyclePos = next;
        gCycleTime = sampleTime;
    }
    Float64 ringPos = gCyclePos;
    for (UInt32 frame = 0; frame < frames; frame++) {
        if (ringPos >= (Float64)cursor) break;
        Float32 sample = (Float32)share->samples[(UInt32)ringPos % kCapacity] / 32768.0f;
        out[frame * 2] = sample;
        out[frame * 2 + 1] = sample;
        ringPos += 1.0;
    }
    return kAudioHardwareNoError;
}

static OSStatus NexusEndIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo* info) {
    (void)driver; (void)device; (void)client; (void)operation; (void)frames; (void)info;
    return kAudioHardwareNoError;
}

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    NexusQueryInterface,
    NexusAddRef,
    NexusRelease,
    NexusInitialize,
    NexusCreateDevice,
    NexusDestroyDevice,
    NexusAddDeviceClient,
    NexusRemoveDeviceClient,
    NexusPerformConfiguration,
    NexusAbortConfiguration,
    NexusHasProperty,
    NexusIsPropertySettable,
    NexusGetPropertyDataSize,
    NexusGetPropertyData,
    NexusSetPropertyData,
    NexusStartIO,
    NexusStopIO,
    NexusGetZeroTimeStamp,
    NexusWillDoIO,
    NexusBeginIO,
    NexusDoIO,
    NexusEndIO
};

static AudioServerPlugInDriverInterface* gInterfacePointer = &gInterface;

__attribute__((constructor)) static void linkDriver(void) {
    gDriver = &gInterfacePointer;
}

void* NexusMicrophoneFactory(CFAllocatorRef allocator, CFUUIDRef typeUUID) {
    (void)allocator;
    if (CFEqual(typeUUID, kAudioServerPlugInTypeUUID)) return gDriver;
    return NULL;
}
