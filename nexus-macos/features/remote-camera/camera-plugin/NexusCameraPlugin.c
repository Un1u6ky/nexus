#include <CoreMedia/CoreMedia.h>
#include <CoreMediaIO/CMIOHardwarePlugIn.h>
#include <CoreVideo/CoreVideo.h>
#include <pthread.h>
#include <string.h>
#include <sys/mman.h>
#include <fcntl.h>
#include <unistd.h>

enum {
    kWidth = 1920,
    kHeight = 1080,
    kMagic = 0x4E58434D,
    kHeader = 32
};

static CMIOHardwarePlugInRef gPlugin = NULL;
static CMIOHardwarePlugInInterface* gInterfacePointer = NULL;
static CMIOObjectID gPluginID = 0;
static CMIOObjectID gDevice = 0;
static CMIOObjectID gStream = 0;
static CMFormatDescriptionRef gFormat = NULL;
static CMSimpleQueueRef gQueue = NULL;
static CMIODeviceStreamQueueAlteredProc gAltered = NULL;
static void* gAlteredRef = NULL;
static pthread_t gThread;
static volatile int gRunning = 0;
static int gThreadStarted = 0;

static OSStatus writeBytes(const void* value, UInt32 valueSize, UInt32 capacity, UInt32* used, void* data) {
    if (used) *used = valueSize;
    if (capacity < valueSize) return kCMIOHardwareBadPropertySizeError;
    if (data && valueSize > 0) memcpy(data, value, valueSize);
    return kCMIOHardwareNoError;
}

static OSStatus writeString(CFStringRef string, UInt32 capacity, UInt32* used, void* data) {
    OSStatus status = writeBytes(&string, sizeof(string), capacity, used, data);
    if (status != kCMIOHardwareNoError) CFRelease(string);
    return status;
}

static UInt32 classOf(CMIOObjectID object) {
    if (object == gPluginID) return kCMIOPlugInClassID;
    if (object == gDevice) return kCMIODeviceClassID;
    if (object == gStream) return kCMIOStreamClassID;
    return 0;
}

static Boolean known(CMIOObjectID object) {
    return object == gPluginID || object == gDevice || object == gStream;
}

static Boolean hasProperty(CMIOObjectID object, const CMIOObjectPropertyAddress* address) {
    if (!known(object)) return false;
    switch (address->mSelector) {
        case kCMIOObjectPropertyClass:
        case kCMIOObjectPropertyOwner:
        case kCMIOObjectPropertyCreator:
        case kCMIOObjectPropertyName:
        case kCMIOObjectPropertyManufacturer:
        case kCMIOObjectPropertyOwnedObjects:
            return true;
        default:
            break;
    }
    if (object == gDevice) {
        switch (address->mSelector) {
            case kCMIODevicePropertyDeviceUID:
            case kCMIODevicePropertyModelUID:
            case kCMIODevicePropertyTransportType:
            case kCMIODevicePropertyDeviceIsAlive:
            case kCMIODevicePropertyDeviceIsRunning:
            case kCMIODevicePropertyDeviceIsRunningSomewhere:
            case kCMIODevicePropertyStreams:
                return true;
            default:
                return false;
        }
    }
    if (object == gStream) {
        switch (address->mSelector) {
            case kCMIOStreamPropertyDirection:
            case kCMIOStreamPropertyFormatDescription:
            case kCMIOStreamPropertyFrameRate:
            case kCMIOStreamPropertyClock:
                return true;
            default:
                return false;
        }
    }
    return false;
}

static OSStatus readProperty(CMIOObjectID object, const CMIOObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32 capacity, UInt32* used, void* data) {
    (void)qualifier;
    if (address->mSelector == kCMIOObjectPropertyClass) {
        UInt32 value = classOf(object);
        return writeBytes(&value, sizeof(value), capacity, used, data);
    }
    if (address->mSelector == kCMIOObjectPropertyOwner) {
        CMIOObjectID value = object == gStream ? gDevice : object == gDevice ? gPluginID : kCMIOObjectSystemObject;
        return writeBytes(&value, sizeof(value), capacity, used, data);
    }
    if (address->mSelector == kCMIOObjectPropertyCreator) {
        return writeBytes(&gPluginID, sizeof(gPluginID), capacity, used, data);
    }
    if (address->mSelector == kCMIOObjectPropertyName || address->mSelector == kCMIOObjectPropertyManufacturer || address->mSelector == kCMIODevicePropertyDeviceUID || address->mSelector == kCMIODevicePropertyModelUID) {
        const char* text = address->mSelector == kCMIOObjectPropertyManufacturer ? "Nexus" : "Nexus Camera";
        return writeString(CFStringCreateWithCString(NULL, text, kCFStringEncodingUTF8), capacity, used, data);
    }
    if (address->mSelector == kCMIOObjectPropertyOwnedObjects) {
        CMIOObjectID value = object == gPluginID ? gDevice : object == gDevice ? gStream : 0;
        UInt32 count = value == 0 ? 0 : 1;
        if (qualifierSize >= sizeof(CMIOClassID)) {
            CMIOClassID wanted = *(const CMIOClassID*)qualifier;
            if (wanted != kCMIOObjectClassIDWildcard && wanted != classOf(value)) count = 0;
        }
        if (count == 0) {
            if (used) *used = 0;
            return kCMIOHardwareNoError;
        }
        return writeBytes(&value, sizeof(value), capacity, used, data);
    }
    if (object == gDevice && address->mSelector == kCMIODevicePropertyTransportType) {
        UInt32 value = 'virt';
        return writeBytes(&value, sizeof(value), capacity, used, data);
    }
    if (object == gDevice && (address->mSelector == kCMIODevicePropertyDeviceIsAlive || address->mSelector == kCMIODevicePropertyDeviceIsRunning || address->mSelector == kCMIODevicePropertyDeviceIsRunningSomewhere)) {
        UInt32 value = address->mSelector == kCMIODevicePropertyDeviceIsAlive ? 1 : (UInt32)gRunning;
        return writeBytes(&value, sizeof(value), capacity, used, data);
    }
    if (object == gDevice && address->mSelector == kCMIODevicePropertyStreams) {
        return writeBytes(&gStream, sizeof(gStream), capacity, used, data);
    }
    if (object == gStream && address->mSelector == kCMIOStreamPropertyDirection) {
        UInt32 value = 1;
        return writeBytes(&value, sizeof(value), capacity, used, data);
    }
    if (object == gStream && address->mSelector == kCMIOStreamPropertyFormatDescription) {
        CFRetain(gFormat);
        return writeBytes(&gFormat, sizeof(gFormat), capacity, used, data);
    }
    if (object == gStream && address->mSelector == kCMIOStreamPropertyFrameRate) {
        Float64 value = 60;
        return writeBytes(&value, sizeof(value), capacity, used, data);
    }
    if (object == gStream && address->mSelector == kCMIOStreamPropertyClock) {
        CFTypeRef clock = CMClockGetHostTimeClock();
        CFRetain(clock);
        return writeBytes(&clock, sizeof(clock), capacity, used, data);
    }
    (void)qualifierSize;
    return kCMIOHardwareUnknownPropertyError;
}

static CMSampleBufferRef makeFrame(void) {
    CVPixelBufferRef pixels = NULL;
    CVPixelBufferCreate(NULL, kWidth, kHeight, kCVPixelFormatType_32BGRA, NULL, &pixels);
    if (!pixels) return NULL;
    CVPixelBufferLockBaseAddress(pixels, 0);
    void* base = CVPixelBufferGetBaseAddress(pixels);
    size_t row = CVPixelBufferGetBytesPerRow(pixels);
    memset(base, 0, row * kHeight);
    int fd = open("/tmp/nexus-camera", O_RDONLY);
    if (fd >= 0) {
        size_t bytes = kHeader + kWidth * kHeight * 4;
        void* mapped = mmap(NULL, bytes, PROT_READ, MAP_SHARED, fd, 0);
        close(fd);
        if (mapped != MAP_FAILED) {
            UInt32 magic = *(UInt32*)mapped;
            UInt32 live = *(UInt32*)((char*)mapped + 16);
            if (magic == kMagic && live) {
                const char* source = (const char*)mapped + kHeader;
                for (int line = 0; line < kHeight; line++) {
                    memcpy((char*)base + line * row, source + line * kWidth * 4, kWidth * 4);
                }
            }
            munmap(mapped, bytes);
        }
    }
    CVPixelBufferUnlockBaseAddress(pixels, 0);
    CMSampleTimingInfo timing = { CMTimeMake(1, 60), CMClockGetTime(CMClockGetHostTimeClock()), kCMTimeInvalid };
    CMSampleBufferRef sample = NULL;
    CMSampleBufferCreateForImageBuffer(NULL, pixels, true, NULL, NULL, gFormat, &timing, &sample);
    CFRelease(pixels);
    return sample;
}

static void* pump(void* unused) {
    (void)unused;
    while (gRunning) {
        CMSampleBufferRef sample = makeFrame();
        if (sample && gQueue) {
            OSStatus queued = CMSimpleQueueEnqueue(gQueue, sample);
            if (queued != 0) {
                CMSampleBufferRef old = (CMSampleBufferRef)CMSimpleQueueDequeue(gQueue);
                if (old) CFRelease(old);
                queued = CMSimpleQueueEnqueue(gQueue, sample);
            }
            if (queued == 0) {
                if (gAltered) gAltered(gStream, sample, gAlteredRef);
            } else {
                CFRelease(sample);
            }
        }
        usleep(16667);
    }
    return NULL;
}

static Boolean sameUUID(REFIID uuid, CFUUIDRef other) {
    CFUUIDBytes bytes = CFUUIDGetUUIDBytes(other);
    return memcmp(&uuid, &bytes, sizeof(bytes)) == 0;
}

static HRESULT QueryInterface(void* self, REFIID uuid, LPVOID* interface) {
    (void)self;
    if (sameUUID(uuid, IUnknownUUID) || sameUUID(uuid, kCMIOHardwarePlugInInterfaceID)) {
        *interface = gPlugin;
        return S_OK;
    }
    return E_NOINTERFACE;
}

static ULONG AddRef(void* self) { (void)self; return 1; }
static ULONG Release(void* self) { (void)self; return 1; }

static OSStatus publish(CMIOHardwarePlugInRef self) {
    if (gDevice != 0) return kCMIOHardwareNoError;
    OSStatus status = CMIOObjectCreate(self, gPluginID, kCMIODeviceClassID, &gDevice);
    if (status != kCMIOHardwareNoError) return status;
    status = CMIOObjectCreate(self, gDevice, kCMIOStreamClassID, &gStream);
    if (status != kCMIOHardwareNoError) return status;
    status = CMIOObjectsPublishedAndDied(self, gPluginID, 1, &gDevice, 0, NULL);
    if (status != kCMIOHardwareNoError) return status;
    return CMIOObjectsPublishedAndDied(self, gDevice, 1, &gStream, 0, NULL);
}

static OSStatus InitializeWithObjectID(CMIOHardwarePlugInRef self, CMIOObjectID objectID) {
    gPluginID = objectID;
    CMVideoFormatDescriptionCreate(NULL, kCMPixelFormat_32BGRA, kWidth, kHeight, NULL, &gFormat);
    return publish(self);
}

static OSStatus Initialize(CMIOHardwarePlugInRef self) {
    return InitializeWithObjectID(self, kCMIOObjectSystemObject);
}

static OSStatus Teardown(CMIOHardwarePlugInRef self) {
    gRunning = 0;
    if (gDevice) CMIOObjectsPublishedAndDied(self, gPluginID, 0, NULL, 1, &gDevice);
    gDevice = 0;
    gStream = 0;
    if (gFormat) CFRelease(gFormat);
    gFormat = NULL;
    return kCMIOHardwareNoError;
}

static void ObjectShow(CMIOHardwarePlugInRef self, CMIOObjectID objectID) { (void)self; (void)objectID; }

static Boolean ObjectHasProperty(CMIOHardwarePlugInRef self, CMIOObjectID objectID, const CMIOObjectPropertyAddress* address) {
    (void)self;
    return hasProperty(objectID, address);
}

static OSStatus ObjectIsPropertySettable(CMIOHardwarePlugInRef self, CMIOObjectID objectID, const CMIOObjectPropertyAddress* address, Boolean* settable) {
    (void)self;
    if (!hasProperty(objectID, address)) return kCMIOHardwareUnknownPropertyError;
    *settable = false;
    return kCMIOHardwareNoError;
}

static OSStatus ObjectGetPropertyDataSize(CMIOHardwarePlugInRef self, CMIOObjectID objectID, const CMIOObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32* dataSize) {
    (void)self;
    UInt8 scratch[256];
    UInt32 used = 0;
    OSStatus status = readProperty(objectID, address, qualifierSize, qualifier, sizeof(scratch), &used, scratch);
    if (status != kCMIOHardwareNoError) return status;
    *dataSize = used;
    switch (address->mSelector) {
        case kCMIOObjectPropertyName:
        case kCMIOObjectPropertyManufacturer:
        case kCMIODevicePropertyDeviceUID:
        case kCMIODevicePropertyModelUID:
        case kCMIOStreamPropertyFormatDescription:
        case kCMIOStreamPropertyClock:
            CFRelease(*(CFTypeRef*)scratch);
            break;
        default:
            break;
    }
    return kCMIOHardwareNoError;
}

static OSStatus ObjectGetPropertyData(CMIOHardwarePlugInRef self, CMIOObjectID objectID, const CMIOObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32 dataSize, UInt32* dataUsed, void* data) {
    (void)self;
    if (!hasProperty(objectID, address)) return kCMIOHardwareUnknownPropertyError;
    return readProperty(objectID, address, qualifierSize, qualifier, dataSize, dataUsed, data);
}

static OSStatus ObjectSetPropertyData(CMIOHardwarePlugInRef self, CMIOObjectID objectID, const CMIOObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32 dataSize, const void* data) {
    (void)self; (void)objectID; (void)address; (void)qualifierSize; (void)qualifier; (void)dataSize; (void)data;
    return kCMIOHardwareUnknownPropertyError;
}

static OSStatus DeviceSuspend(CMIOHardwarePlugInRef self, CMIODeviceID device) { (void)self; (void)device; return kCMIOHardwareNoError; }
static OSStatus DeviceResume(CMIOHardwarePlugInRef self, CMIODeviceID device) { (void)self; (void)device; return kCMIOHardwareNoError; }

static OSStatus DeviceStartStream(CMIOHardwarePlugInRef self, CMIODeviceID device, CMIOStreamID stream) {
    (void)self; (void)device; (void)stream;
    if (gThreadStarted) return kCMIOHardwareNoError;
    gRunning = 1;
    pthread_create(&gThread, NULL, pump, NULL);
    gThreadStarted = 1;
    return kCMIOHardwareNoError;
}

static OSStatus DeviceStopStream(CMIOHardwarePlugInRef self, CMIODeviceID device, CMIOStreamID stream) {
    (void)self; (void)device; (void)stream;
    if (!gThreadStarted) return kCMIOHardwareNoError;
    gRunning = 0;
    pthread_join(gThread, NULL);
    gThreadStarted = 0;
    return kCMIOHardwareNoError;
}

static OSStatus DeviceProcessAVCCommand(CMIOHardwarePlugInRef self, CMIODeviceID device, CMIODeviceAVCCommand* command) {
    (void)self; (void)device; (void)command;
    return kCMIOHardwareUnsupportedOperationError;
}

static OSStatus DeviceProcessRS422Command(CMIOHardwarePlugInRef self, CMIODeviceID device, CMIODeviceRS422Command* command) {
    (void)self; (void)device; (void)command;
    return kCMIOHardwareUnsupportedOperationError;
}

static OSStatus StreamCopyBufferQueue(CMIOHardwarePlugInRef self, CMIOStreamID stream, CMIODeviceStreamQueueAlteredProc queueAlteredProc, void* queueAlteredRefCon, CMSimpleQueueRef* queue) {
    (void)self; (void)stream;
    if (!gQueue) CMSimpleQueueCreate(NULL, 16, &gQueue);
    gAltered = queueAlteredProc;
    gAlteredRef = queueAlteredRefCon;
    CFRetain(gQueue);
    *queue = gQueue;
    return kCMIOHardwareNoError;
}

static OSStatus StreamDeckPlay(CMIOHardwarePlugInRef self, CMIOStreamID stream) { (void)self; (void)stream; return kCMIOHardwareUnsupportedOperationError; }
static OSStatus StreamDeckStop(CMIOHardwarePlugInRef self, CMIOStreamID stream) { (void)self; (void)stream; return kCMIOHardwareUnsupportedOperationError; }
static OSStatus StreamDeckJog(CMIOHardwarePlugInRef self, CMIOStreamID stream, SInt32 speed) { (void)self; (void)stream; (void)speed; return kCMIOHardwareUnsupportedOperationError; }
static OSStatus StreamDeckCueTo(CMIOHardwarePlugInRef self, CMIOStreamID stream, Float64 frameNumber, Boolean playOnCue) {
    (void)self; (void)stream; (void)frameNumber; (void)playOnCue;
    return kCMIOHardwareUnsupportedOperationError;
}

static CMIOHardwarePlugInInterface gInterface = {
    NULL,
    QueryInterface,
    AddRef,
    Release,
    Initialize,
    InitializeWithObjectID,
    Teardown,
    ObjectShow,
    ObjectHasProperty,
    ObjectIsPropertySettable,
    ObjectGetPropertyDataSize,
    ObjectGetPropertyData,
    ObjectSetPropertyData,
    DeviceSuspend,
    DeviceResume,
    DeviceStartStream,
    DeviceStopStream,
    DeviceProcessAVCCommand,
    DeviceProcessRS422Command,
    StreamCopyBufferQueue,
    StreamDeckPlay,
    StreamDeckStop,
    StreamDeckJog,
    StreamDeckCueTo
};

void* NexusCameraFactory(CFAllocatorRef allocator, CFUUIDRef typeUUID) {
    (void)allocator;
    if (!CFEqual(typeUUID, kCMIOHardwarePlugInTypeID)) return NULL;
    gInterfacePointer = &gInterface;
    gPlugin = &gInterfacePointer;
    return gPlugin;
}
