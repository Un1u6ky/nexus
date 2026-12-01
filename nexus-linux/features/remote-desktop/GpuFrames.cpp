#include "GpuFrames.hpp"

extern "C" {
#include <libavutil/buffer.h>
#include <libavutil/frame.h>
#include <libavutil/hwcontext.h>
#include <libavutil/pixfmt.h>
}

#include <dlfcn.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <thread>
#include <tuple>

// hwcontext_cuda.h wants cuda.h, which only the CUDA toolkit brings. These are its types as cuda.h
// lays them out; FFmpeg 8 added the array ones to AVCUDAFramesContext.
#ifndef CUDA_VERSION
#define CUDA_VERSION 11000
typedef struct CUctx_st* CUcontext;
typedef struct CUstream_st* CUstream;
typedef struct CUarray_st* CUarray;
typedef int CUarray_format;
typedef struct CUDA_ARRAY3D_DESCRIPTOR_st {
    size_t Width;
    size_t Height;
    size_t Depth;
    CUarray_format Format;
    unsigned int NumChannels;
    unsigned int Flags;
} CUDA_ARRAY3D_DESCRIPTOR;
#endif
extern "C" {
#include <libavutil/hwcontext_cuda.h>
}

namespace nexus {
namespace {

// EGL, as far as this file needs it.
using EGLDisplay = void*;
using EGLContext = void*;
using EGLConfig = void*;
using EGLImage = void*;
using EGLDeviceEXT = void*;
using EGLint = std::int32_t;
using EGLAttrib = std::intptr_t;
using EGLBoolean = unsigned int;
constexpr EGLint kEglNone = 0x3038;
constexpr EGLint kEglExtensions = 0x3055;
constexpr EGLint kEglWidth = 0x3057;
constexpr EGLint kEglHeight = 0x3056;
constexpr EGLint kEglRenderableType = 0x3040;
constexpr EGLint kEglOpenGlBit = 0x0008;
constexpr unsigned kEglOpenGlApi = 0x30A2;
constexpr EGLint kEglContextMajor = 0x3098;
constexpr EGLint kEglContextMinor = 0x30FB;
constexpr EGLint kEglContextProfile = 0x30FD;
constexpr EGLint kEglCoreProfileBit = 0x0001;
constexpr unsigned kEglPlatformDevice = 0x313F;
constexpr EGLint kEglDrmRenderNode = 0x3377;
constexpr EGLint kEglCudaDevice = 0x323A;
constexpr unsigned kEglLinuxDmaBuf = 0x3270;
constexpr EGLint kEglLinuxDrmFourcc = 0x3271;
constexpr EGLint kEglPlaneFd[4] = {0x3272, 0x3275, 0x3278, 0x3440};
constexpr EGLint kEglPlaneOffset[4] = {0x3273, 0x3276, 0x3279, 0x3441};
constexpr EGLint kEglPlanePitch[4] = {0x3274, 0x3277, 0x327A, 0x3442};
constexpr EGLint kEglPlaneModifierLo[4] = {0x3443, 0x3445, 0x3447, 0x3449};
constexpr EGLint kEglPlaneModifierHi[4] = {0x3444, 0x3446, 0x3448, 0x344A};
constexpr EGLint kEglImagePreserved = 0x30D2;
constexpr std::uint64_t kInvalidModifier = 0x00ffffffffffffffULL;

// GL, as far as this file needs it.
using GLuint = unsigned int;
using GLint = int;
using GLenum = unsigned int;
using GLsizei = int;
using GLfloat = float;
constexpr GLenum kGlTexture2D = 0x0DE1;
constexpr GLenum kGlTextureMinFilter = 0x2801;
constexpr GLenum kGlTextureMagFilter = 0x2800;
constexpr GLenum kGlTextureWrapS = 0x2802;
constexpr GLenum kGlTextureWrapT = 0x2803;
constexpr GLint kGlLinear = 0x2601;
constexpr GLint kGlClampToEdge = 0x812F;
constexpr GLint kGlR8 = 0x8229;
constexpr GLint kGlRg8 = 0x822B;
constexpr GLenum kGlRed = 0x1903;
constexpr GLenum kGlRg = 0x8227;
constexpr GLenum kGlBgra = 0x80E1;
constexpr GLenum kGlUnsignedByte = 0x1401;
constexpr GLenum kGlFramebuffer = 0x8D40;
constexpr GLenum kGlColorAttachment0 = 0x8CE0;
constexpr GLenum kGlFramebufferComplete = 0x8CD5;
constexpr GLenum kGlVertexShader = 0x8B31;
constexpr GLenum kGlFragmentShader = 0x8B30;
constexpr GLenum kGlCompileStatus = 0x8B81;
constexpr GLenum kGlLinkStatus = 0x8B82;
constexpr GLenum kGlTriangles = 0x0004;
constexpr GLenum kGlTexture0 = 0x84C0;
constexpr GLenum kGlPackAlignment = 0x0D05;

// CUDA driver API, as far as this file needs it.
using CUresult = int;
using CUdeviceptr = unsigned long long;
using CUgraphicsResource = void*;
struct CudaCopy2D {
    std::size_t srcXInBytes = 0, srcY = 0;
    int srcMemoryType = 0;
    const void* srcHost = nullptr;
    CUdeviceptr srcDevice = 0;
    CUarray srcArray = nullptr;
    std::size_t srcPitch = 0;
    std::size_t dstXInBytes = 0, dstY = 0;
    int dstMemoryType = 0;
    void* dstHost = nullptr;
    CUdeviceptr dstDevice = 0;
    CUarray dstArray = nullptr;
    std::size_t dstPitch = 0;
    std::size_t WidthInBytes = 0, Height = 0;
};
constexpr int kCuMemoryDevice = 2;
constexpr int kCuMemoryArray = 3;
constexpr unsigned kCuRegisterReadOnly = 1;

const char* kVertex = R"(#version 330 core
void main() {
    vec2 corner = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    gl_Position = vec4(corner * 2.0 - 1.0, 0.0, 1.0);
}
)";

// BT.709 limited range, the same numbers as bt709Limited(). Row 0 of the target is row 0 of the
// picture, so nothing is flipped.
const char* kLuma = R"(#version 330 core
uniform sampler2D picture;
uniform vec2 size;
out float luma;
void main() {
    vec3 c = texture(picture, gl_FragCoord.xy / size).rgb;
    luma = (16.0 + dot(c, vec3(0.2126, 0.7152, 0.0722)) * 219.0) / 255.0;
}
)";

// One sample in the middle of each 2×2 block: with linear filtering that is their average.
const char* kChroma = R"(#version 330 core
uniform sampler2D picture;
uniform vec2 size;
out vec2 chroma;
void main() {
    vec3 c = texture(picture, gl_FragCoord.xy / size).rgb;
    chroma = vec2(128.0 + dot(c, vec3(-0.1146, -0.3854, 0.5)) * 224.0,
                  128.0 + dot(c, vec3(0.5, -0.4542, -0.0458)) * 224.0) / 255.0;
}
)";

bool has(const char* list, const char* name) {
    if (list == nullptr) return false;
    const std::size_t length = std::strlen(name);
    for (const char* at = std::strstr(list, name); at != nullptr; at = std::strstr(at + 1, name)) {
        if ((at == list || at[-1] == ' ') && (at[length] == ' ' || at[length] == '\0')) return true;
    }
    return false;
}

}

struct GpuFrames::State {
    void* eglLibrary = nullptr;
    void* glLibrary = nullptr;
    void* cudaLibrary = nullptr;

    void* (*getProc)(const char*) = nullptr;
    EGLBoolean (*initialize)(EGLDisplay, EGLint*, EGLint*) = nullptr;
    EGLBoolean (*terminate)(EGLDisplay) = nullptr;
    const char* (*queryString)(EGLDisplay, EGLint) = nullptr;
    EGLBoolean (*bindApi)(unsigned) = nullptr;
    EGLBoolean (*chooseConfig)(EGLDisplay, const EGLint*, EGLConfig*, EGLint, EGLint*) = nullptr;
    EGLContext (*createContext)(EGLDisplay, EGLConfig, EGLContext, const EGLint*) = nullptr;
    EGLBoolean (*destroyContext)(EGLDisplay, EGLContext) = nullptr;
    EGLBoolean (*bindContext)(EGLDisplay, void*, void*, EGLContext) = nullptr;
    EGLContext (*currentContext)() = nullptr;
    EGLint (*eglError)() = nullptr;
    EGLBoolean (*queryDevices)(EGLint, EGLDeviceEXT*, EGLint*) = nullptr;
    const char* (*queryDeviceString)(EGLDeviceEXT, EGLint) = nullptr;
    EGLBoolean (*queryDeviceAttrib)(EGLDeviceEXT, EGLint, EGLAttrib*) = nullptr;
    EGLDisplay (*platformDisplay)(unsigned, void*, const EGLint*) = nullptr;
    EGLBoolean (*queryModifiers)(EGLDisplay, EGLint, EGLint, std::uint64_t*, EGLBoolean*, EGLint*) = nullptr;
    EGLImage (*createImage)(EGLDisplay, EGLContext, unsigned, void*, const EGLint*) = nullptr;
    EGLBoolean (*destroyImage)(EGLDisplay, EGLImage) = nullptr;

    void (*imageTarget)(GLenum, void*) = nullptr;
    void (*genTextures)(GLsizei, GLuint*) = nullptr;
    void (*deleteTextures)(GLsizei, const GLuint*) = nullptr;
    void (*bindTexture)(GLenum, GLuint) = nullptr;
    void (*texParameteri)(GLenum, GLenum, GLint) = nullptr;
    void (*texImage2D)(GLenum, GLint, GLint, GLsizei, GLsizei, GLint, GLenum, GLenum, const void*) = nullptr;
    void (*activeTexture)(GLenum) = nullptr;
    void (*genFramebuffers)(GLsizei, GLuint*) = nullptr;
    void (*deleteFramebuffers)(GLsizei, const GLuint*) = nullptr;
    void (*bindFramebuffer)(GLenum, GLuint) = nullptr;
    void (*framebufferTexture2D)(GLenum, GLenum, GLenum, GLuint, GLint) = nullptr;
    GLenum (*checkFramebuffer)(GLenum) = nullptr;
    void (*viewport)(GLint, GLint, GLsizei, GLsizei) = nullptr;
    GLuint (*createShader)(GLenum) = nullptr;
    void (*shaderSource)(GLuint, GLsizei, const char* const*, const GLint*) = nullptr;
    void (*compileShader)(GLuint) = nullptr;
    void (*getShaderiv)(GLuint, GLenum, GLint*) = nullptr;
    void (*getShaderInfoLog)(GLuint, GLsizei, GLsizei*, char*) = nullptr;
    void (*deleteShader)(GLuint) = nullptr;
    GLuint (*createProgram)() = nullptr;
    void (*attachShader)(GLuint, GLuint) = nullptr;
    void (*linkProgram)(GLuint) = nullptr;
    void (*getProgramiv)(GLuint, GLenum, GLint*) = nullptr;
    void (*deleteProgram)(GLuint) = nullptr;
    void (*useProgram)(GLuint) = nullptr;
    GLint (*uniformLocation)(GLuint, const char*) = nullptr;
    void (*uniform1i)(GLint, GLint) = nullptr;
    void (*uniform2f)(GLint, GLfloat, GLfloat) = nullptr;
    void (*genVertexArrays)(GLsizei, GLuint*) = nullptr;
    void (*deleteVertexArrays)(GLsizei, const GLuint*) = nullptr;
    void (*bindVertexArray)(GLuint) = nullptr;
    void (*drawArrays)(GLenum, GLint, GLsizei) = nullptr;
    void (*readPixels)(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void*) = nullptr;
    void (*pixelStorei)(GLenum, GLint) = nullptr;
    void (*finish)() = nullptr;

    CUresult (*cuInit)(unsigned) = nullptr;
    CUresult (*cuCtxPush)(CUcontext) = nullptr;
    CUresult (*cuCtxPop)(CUcontext*) = nullptr;
    CUresult (*cuRegisterImage)(CUgraphicsResource*, GLuint, GLenum, unsigned) = nullptr;
    CUresult (*cuUnregister)(CUgraphicsResource) = nullptr;
    CUresult (*cuMap)(unsigned, CUgraphicsResource*, CUstream) = nullptr;
    CUresult (*cuUnmap)(unsigned, CUgraphicsResource*, CUstream) = nullptr;
    CUresult (*cuMappedArray)(CUarray*, CUgraphicsResource, unsigned, unsigned) = nullptr;
    CUresult (*cuCopy2D)(const CudaCopy2D*) = nullptr;

    EGLDisplay display = nullptr;
    EGLContext context = nullptr;
    int cudaDevice = -1;
    bool importOk = false;
    std::thread::id currentOn;

    GLuint vertexArray = 0;
    GLuint luma = 0;
    GLuint chroma = 0;
    GLint lumaPicture = -1, lumaSize = -1, chromaPicture = -1, chromaSize = -1;

    // The NV12 planes at the size the encoder wants, and their CUDA handles.
    int outWidth = 0;
    int outHeight = 0;
    GLuint planeTexture[2] = {0, 0};
    GLuint planeTarget[2] = {0, 0};
    CUgraphicsResource planeResource[2] = {nullptr, nullptr};
    AVBufferRef* cudaDeviceRef = nullptr;
    AVBufferRef* cudaFrames = nullptr;
    bool cudaFailed = false;

    // One texture per PipeWire buffer; buffers come round again, so they are kept until PipeWire
    // takes them back.
    struct Imported {
        EGLImage image = nullptr;
        GLuint texture = 0;
        GLuint target = 0;
    };
    using Key = std::tuple<int, std::uint32_t, std::uint32_t, std::uint64_t, int, int, std::uint32_t>;
    std::map<Key, Imported> imported;
    std::vector<std::uint8_t> readback;

    template <typename T>
    void find(T& slot, const char* name) {
        void* found = nullptr;
        if (glLibrary != nullptr) found = dlsym(glLibrary, name);
        if (found == nullptr && eglLibrary != nullptr) found = dlsym(eglLibrary, name);
        if (found == nullptr && getProc != nullptr) found = getProc(name);
        slot = reinterpret_cast<T>(found);
    }

    template <typename T>
    void cuda(T& slot, const char* name) {
        slot = reinterpret_cast<T>(dlsym(cudaLibrary, name));
    }

    bool open();
    bool loadGl();
    bool makeCurrent();
    GLuint program(const char* fragment, GLint& picture, GLint& size);
    Imported* import(const DmabufPicture& picture);
    bool planes(int width, int height);
    void dropPlanes();
    bool openCuda();
    bool convert(const Imported& source, int width, int height);
    void dropImported();
    ~State();
};

bool GpuFrames::State::open() {
    if (std::getenv("NEXUS_DESKTOP_SHM") != nullptr) {
        return false;
    }
    eglLibrary = dlopen("libEGL.so.1", RTLD_NOW | RTLD_LOCAL);
    if (eglLibrary == nullptr) {
        return false;
    }
    getProc = reinterpret_cast<void* (*)(const char*)>(dlsym(eglLibrary, "eglGetProcAddress"));
    if (getProc == nullptr) {
        return false;
    }
    find(initialize, "eglInitialize");
    find(terminate, "eglTerminate");
    find(queryString, "eglQueryString");
    find(bindApi, "eglBindAPI");
    find(chooseConfig, "eglChooseConfig");
    find(createContext, "eglCreateContext");
    find(destroyContext, "eglDestroyContext");
    find(bindContext, "eglMakeCurrent");
    find(currentContext, "eglGetCurrentContext");
    find(eglError, "eglGetError");
    find(queryDevices, "eglQueryDevicesEXT");
    find(queryDeviceString, "eglQueryDeviceStringEXT");
    find(queryDeviceAttrib, "eglQueryDeviceAttribEXT");
    find(platformDisplay, "eglGetPlatformDisplayEXT");
    find(queryModifiers, "eglQueryDmaBufModifiersEXT");
    find(createImage, "eglCreateImageKHR");
    find(destroyImage, "eglDestroyImageKHR");
    if (initialize == nullptr || queryDevices == nullptr || queryDeviceString == nullptr || platformDisplay == nullptr || queryModifiers == nullptr || createImage == nullptr || destroyImage == nullptr || createContext == nullptr || bindContext == nullptr || bindApi == nullptr) {
        return false;
    }
    // The first device with a render node: the card GNOME draws with on a computer with one card.
    // A buffer from another card does not import, and the stream then goes back to shared memory.
    EGLDeviceEXT devices[16];
    EGLint count = 0;
    if (!queryDevices(16, devices, &count)) {
        return false;
    }
    for (EGLint index = 0; index < count && display == nullptr; ++index) {
        const char* node = queryDeviceString(devices[index], kEglDrmRenderNode);
        const char* extensions = queryDeviceString(devices[index], kEglExtensions);
        if (node == nullptr || has(extensions, "EGL_MESA_device_software")) {
            continue;
        }
        EGLDisplay candidate = platformDisplay(kEglPlatformDevice, devices[index], nullptr);
        EGLint major = 0, minor = 0;
        if (candidate == nullptr || !initialize(candidate, &major, &minor)) {
            continue;
        }
        const char* displayExtensions = queryString(candidate, kEglExtensions);
        if (!has(displayExtensions, "EGL_EXT_image_dma_buf_import_modifiers") || !has(displayExtensions, "EGL_KHR_surfaceless_context")) {
            terminate(candidate);
            continue;
        }
        display = candidate;
        EGLAttrib cuda = -1;
        if (has(extensions, "EGL_NV_device_cuda") && queryDeviceAttrib != nullptr && queryDeviceAttrib(devices[index], kEglCudaDevice, &cuda)) {
            cudaDevice = static_cast<int>(cuda);
        }
        std::fprintf(stderr, "Remote desktop: screen from the graphics card through EGL (%s)\n", node);
    }
    if (display == nullptr) {
        return false;
    }
    bindApi(kEglOpenGlApi);
    EGLConfig config = nullptr;
    if (!has(queryString(display, kEglExtensions), "EGL_KHR_no_config_context")) {
        const EGLint wanted[] = {kEglRenderableType, kEglOpenGlBit, kEglNone};
        EGLint found = 0;
        if (chooseConfig == nullptr || !chooseConfig(display, wanted, &config, 1, &found) || found < 1) {
            return false;
        }
    }
    const EGLint attributes[] = {kEglContextMajor, 3, kEglContextMinor, 3, kEglContextProfile, kEglCoreProfileBit, kEglNone};
    context = createContext(display, config, nullptr, attributes);
    if (context == nullptr) {
        return false;
    }
    glLibrary = dlopen("libOpenGL.so.0", RTLD_NOW | RTLD_LOCAL);
    if (!makeCurrent() || !loadGl()) {
        return false;
    }
    genVertexArrays(1, &vertexArray);
    luma = program(kLuma, lumaPicture, lumaSize);
    chroma = program(kChroma, chromaPicture, chromaSize);
    if (luma == 0 || chroma == 0) {
        return false;
    }
    // The context moves to the PipeWire thread at the first picture.
    bindContext(display, nullptr, nullptr, nullptr);
    currentOn = {};
    importOk = true;
    return true;
}

bool GpuFrames::State::loadGl() {
    find(imageTarget, "glEGLImageTargetTexture2DOES");
    find(genTextures, "glGenTextures");
    find(deleteTextures, "glDeleteTextures");
    find(bindTexture, "glBindTexture");
    find(texParameteri, "glTexParameteri");
    find(texImage2D, "glTexImage2D");
    find(activeTexture, "glActiveTexture");
    find(genFramebuffers, "glGenFramebuffers");
    find(deleteFramebuffers, "glDeleteFramebuffers");
    find(bindFramebuffer, "glBindFramebuffer");
    find(framebufferTexture2D, "glFramebufferTexture2D");
    find(checkFramebuffer, "glCheckFramebufferStatus");
    find(viewport, "glViewport");
    find(createShader, "glCreateShader");
    find(shaderSource, "glShaderSource");
    find(compileShader, "glCompileShader");
    find(getShaderiv, "glGetShaderiv");
    find(getShaderInfoLog, "glGetShaderInfoLog");
    find(deleteShader, "glDeleteShader");
    find(createProgram, "glCreateProgram");
    find(attachShader, "glAttachShader");
    find(linkProgram, "glLinkProgram");
    find(getProgramiv, "glGetProgramiv");
    find(deleteProgram, "glDeleteProgram");
    find(useProgram, "glUseProgram");
    find(uniformLocation, "glGetUniformLocation");
    find(uniform1i, "glUniform1i");
    find(uniform2f, "glUniform2f");
    find(genVertexArrays, "glGenVertexArrays");
    find(deleteVertexArrays, "glDeleteVertexArrays");
    find(bindVertexArray, "glBindVertexArray");
    find(drawArrays, "glDrawArrays");
    find(readPixels, "glReadPixels");
    find(pixelStorei, "glPixelStorei");
    find(finish, "glFinish");
    const void* all[] = {reinterpret_cast<void*>(imageTarget), reinterpret_cast<void*>(genTextures), reinterpret_cast<void*>(deleteTextures),
        reinterpret_cast<void*>(bindTexture), reinterpret_cast<void*>(texParameteri), reinterpret_cast<void*>(texImage2D), reinterpret_cast<void*>(activeTexture),
        reinterpret_cast<void*>(genFramebuffers), reinterpret_cast<void*>(deleteFramebuffers), reinterpret_cast<void*>(bindFramebuffer),
        reinterpret_cast<void*>(framebufferTexture2D), reinterpret_cast<void*>(checkFramebuffer), reinterpret_cast<void*>(viewport),
        reinterpret_cast<void*>(createShader), reinterpret_cast<void*>(shaderSource), reinterpret_cast<void*>(compileShader),
        reinterpret_cast<void*>(getShaderiv), reinterpret_cast<void*>(getShaderInfoLog), reinterpret_cast<void*>(deleteShader),
        reinterpret_cast<void*>(createProgram), reinterpret_cast<void*>(attachShader), reinterpret_cast<void*>(linkProgram),
        reinterpret_cast<void*>(getProgramiv), reinterpret_cast<void*>(deleteProgram), reinterpret_cast<void*>(useProgram),
        reinterpret_cast<void*>(uniformLocation), reinterpret_cast<void*>(uniform1i), reinterpret_cast<void*>(uniform2f),
        reinterpret_cast<void*>(genVertexArrays), reinterpret_cast<void*>(deleteVertexArrays), reinterpret_cast<void*>(bindVertexArray),
        reinterpret_cast<void*>(drawArrays), reinterpret_cast<void*>(readPixels), reinterpret_cast<void*>(pixelStorei), reinterpret_cast<void*>(finish)};
    for (const void* function : all) {
        if (function == nullptr) return false;
    }
    return true;
}

bool GpuFrames::State::makeCurrent() {
    if (currentOn == std::this_thread::get_id() && currentContext != nullptr && currentContext() == context) {
        return true;
    }
    if (!bindContext(display, nullptr, nullptr, context)) {
        return false;
    }
    currentOn = std::this_thread::get_id();
    return true;
}

GLuint GpuFrames::State::program(const char* fragment, GLint& picture, GLint& size) {
    const auto compile = [this](GLenum type, const char* source) -> GLuint {
        const GLuint shader = createShader(type);
        shaderSource(shader, 1, &source, nullptr);
        compileShader(shader);
        GLint ok = 0;
        getShaderiv(shader, kGlCompileStatus, &ok);
        if (!ok) {
            char log[512] = {};
            getShaderInfoLog(shader, sizeof log, nullptr, log);
            std::fprintf(stderr, "Remote desktop: shader did not compile: %s\n", log);
            deleteShader(shader);
            return 0;
        }
        return shader;
    };
    const GLuint vertex = compile(kGlVertexShader, kVertex);
    const GLuint pixel = compile(kGlFragmentShader, fragment);
    if (vertex == 0 || pixel == 0) {
        return 0;
    }
    const GLuint linked = createProgram();
    attachShader(linked, vertex);
    attachShader(linked, pixel);
    linkProgram(linked);
    deleteShader(vertex);
    deleteShader(pixel);
    GLint ok = 0;
    getProgramiv(linked, kGlLinkStatus, &ok);
    if (!ok) {
        deleteProgram(linked);
        return 0;
    }
    picture = uniformLocation(linked, "picture");
    size = uniformLocation(linked, "size");
    return linked;
}

GpuFrames::State::Imported* GpuFrames::State::import(const DmabufPicture& picture) {
    const Key key{picture.planes[0].fd, picture.planes[0].offset, picture.planes[0].stride, picture.modifier, picture.width, picture.height, picture.fourcc};
    const auto found = imported.find(key);
    if (found != imported.end()) {
        return &found->second;
    }
    std::vector<EGLint> attributes = {kEglWidth, picture.width, kEglHeight, picture.height, kEglLinuxDrmFourcc, static_cast<EGLint>(picture.fourcc)};
    for (int plane = 0; plane < picture.planeCount && plane < 4; ++plane) {
        attributes.insert(attributes.end(), {kEglPlaneFd[plane], picture.planes[plane].fd, kEglPlaneOffset[plane], static_cast<EGLint>(picture.planes[plane].offset),
            kEglPlanePitch[plane], static_cast<EGLint>(picture.planes[plane].stride)});
        if (picture.modifier != kInvalidModifier) {
            attributes.insert(attributes.end(), {kEglPlaneModifierLo[plane], static_cast<EGLint>(picture.modifier & 0xffffffffu),
                kEglPlaneModifierHi[plane], static_cast<EGLint>(picture.modifier >> 32)});
        }
    }
    attributes.insert(attributes.end(), {kEglImagePreserved, 1, kEglNone});
    Imported entry;
    entry.image = createImage(display, nullptr, kEglLinuxDmaBuf, nullptr, attributes.data());
    if (entry.image == nullptr) {
        std::fprintf(stderr, "Remote desktop: the screen buffer did not import (EGL error 0x%x)\n", eglError != nullptr ? eglError() : 0);
        return nullptr;
    }
    genTextures(1, &entry.texture);
    bindTexture(kGlTexture2D, entry.texture);
    texParameteri(kGlTexture2D, kGlTextureMinFilter, kGlLinear);
    texParameteri(kGlTexture2D, kGlTextureMagFilter, kGlLinear);
    texParameteri(kGlTexture2D, kGlTextureWrapS, kGlClampToEdge);
    texParameteri(kGlTexture2D, kGlTextureWrapT, kGlClampToEdge);
    imageTarget(kGlTexture2D, entry.image);
    return &imported.emplace(key, entry).first->second;
}

bool GpuFrames::State::planes(int width, int height) {
    if (width == outWidth && height == outHeight && planeTexture[0] != 0) {
        return true;
    }
    dropPlanes();
    const GLint formats[2] = {kGlR8, kGlRg8};
    const GLenum layouts[2] = {kGlRed, kGlRg};
    const int widths[2] = {width, width / 2};
    const int heights[2] = {height, height / 2};
    for (int plane = 0; plane < 2; ++plane) {
        genTextures(1, &planeTexture[plane]);
        bindTexture(kGlTexture2D, planeTexture[plane]);
        texParameteri(kGlTexture2D, kGlTextureMinFilter, kGlLinear);
        texParameteri(kGlTexture2D, kGlTextureMagFilter, kGlLinear);
        texImage2D(kGlTexture2D, 0, formats[plane], widths[plane], heights[plane], 0, layouts[plane], kGlUnsignedByte, nullptr);
        genFramebuffers(1, &planeTarget[plane]);
        bindFramebuffer(kGlFramebuffer, planeTarget[plane]);
        framebufferTexture2D(kGlFramebuffer, kGlColorAttachment0, kGlTexture2D, planeTexture[plane], 0);
        if (checkFramebuffer(kGlFramebuffer) != kGlFramebufferComplete) {
            bindFramebuffer(kGlFramebuffer, 0);
            dropPlanes();
            return false;
        }
    }
    bindFramebuffer(kGlFramebuffer, 0);
    outWidth = width;
    outHeight = height;
    return true;
}

void GpuFrames::State::dropPlanes() {
    for (int plane = 0; plane < 2; ++plane) {
        if (planeResource[plane] != nullptr && cuUnregister != nullptr) {
            cuUnregister(planeResource[plane]);
        }
        planeResource[plane] = nullptr;
        if (planeTarget[plane] != 0) deleteFramebuffers(1, &planeTarget[plane]);
        if (planeTexture[plane] != 0) deleteTextures(1, &planeTexture[plane]);
        planeTarget[plane] = 0;
        planeTexture[plane] = 0;
    }
    av_buffer_unref(&cudaFrames);
    outWidth = 0;
    outHeight = 0;
}

bool GpuFrames::State::openCuda() {
    if (cudaDeviceRef != nullptr) {
        return true;
    }
    if (cudaFailed || cudaDevice < 0 || std::getenv("NEXUS_DESKTOP_NO_CUDA") != nullptr) {
        return false;
    }
    cudaFailed = true;
    cudaLibrary = dlopen("libcuda.so.1", RTLD_NOW | RTLD_LOCAL);
    if (cudaLibrary == nullptr) {
        return false;
    }
    cuda(cuInit, "cuInit");
    cuda(cuCtxPush, "cuCtxPushCurrent_v2");
    cuda(cuCtxPop, "cuCtxPopCurrent_v2");
    cuda(cuRegisterImage, "cuGraphicsGLRegisterImage");
    cuda(cuUnregister, "cuGraphicsUnregisterResource");
    cuda(cuMap, "cuGraphicsMapResources");
    cuda(cuUnmap, "cuGraphicsUnmapResources");
    cuda(cuMappedArray, "cuGraphicsSubResourceGetMappedArray_v2");
    if (cuMappedArray == nullptr) cuda(cuMappedArray, "cuGraphicsSubResourceGetMappedArray");
    cuda(cuCopy2D, "cuMemcpy2D_v2");
    if (cuInit == nullptr || cuCtxPush == nullptr || cuCtxPop == nullptr || cuRegisterImage == nullptr || cuUnregister == nullptr || cuMap == nullptr || cuUnmap == nullptr || cuMappedArray == nullptr || cuCopy2D == nullptr) {
        return false;
    }
    if (cuInit(0) != 0) {
        return false;
    }
    const std::string device = std::to_string(cudaDevice);
    if (av_hwdevice_ctx_create(&cudaDeviceRef, AV_HWDEVICE_TYPE_CUDA, device.c_str(), nullptr, 0) < 0) {
        cudaDeviceRef = nullptr;
        return false;
    }
    cudaFailed = false;
    return true;
}

bool GpuFrames::State::convert(const Imported& source, int width, int height) {
    if (!planes(width, height)) {
        return false;
    }
    bindVertexArray(vertexArray);
    activeTexture(kGlTexture0);
    bindTexture(kGlTexture2D, source.texture);
    const GLuint programs[2] = {luma, chroma};
    const GLint pictures[2] = {lumaPicture, chromaPicture};
    const GLint sizes[2] = {lumaSize, chromaSize};
    for (int plane = 0; plane < 2; ++plane) {
        const int planeWidth = plane == 0 ? width : width / 2;
        const int planeHeight = plane == 0 ? height : height / 2;
        bindFramebuffer(kGlFramebuffer, planeTarget[plane]);
        viewport(0, 0, planeWidth, planeHeight);
        useProgram(programs[plane]);
        uniform1i(pictures[plane], 0);
        uniform2f(sizes[plane], static_cast<GLfloat>(planeWidth), static_cast<GLfloat>(planeHeight));
        drawArrays(kGlTriangles, 0, 3);
    }
    bindFramebuffer(kGlFramebuffer, 0);
    return true;
}

void GpuFrames::State::dropImported() {
    for (auto& [key, entry] : imported) {
        if (entry.target != 0) deleteFramebuffers(1, &entry.target);
        if (entry.texture != 0) deleteTextures(1, &entry.texture);
        if (entry.image != nullptr) destroyImage(display, entry.image);
    }
    imported.clear();
}

GpuFrames::State::~State() {
    if (display != nullptr && context != nullptr && bindContext(display, nullptr, nullptr, context)) {
        if (importOk) {
            dropImported();
            dropPlanes();
            if (luma != 0) deleteProgram(luma);
            if (chroma != 0) deleteProgram(chroma);
            if (vertexArray != 0) deleteVertexArrays(1, &vertexArray);
        }
        bindContext(display, nullptr, nullptr, nullptr);
    }
    av_buffer_unref(&cudaFrames);
    av_buffer_unref(&cudaDeviceRef);
    if (display != nullptr && context != nullptr) destroyContext(display, context);
    if (display != nullptr) terminate(display);
    // The libraries stay loaded: the NVIDIA driver does not like being unloaded and loaded again.
}

GpuFrames::GpuFrames() : state_(std::make_unique<State>()) {
    if (!state_->open()) {
        state_->importOk = false;
    }
}

GpuFrames::~GpuFrames() = default;

bool GpuFrames::ready() const {
    return state_->importOk;
}

bool GpuFrames::cudaReady() const {
    return state_->importOk && !state_->cudaFailed && state_->cudaDevice >= 0 && std::getenv("NEXUS_DESKTOP_NO_CUDA") == nullptr;
}

std::vector<std::uint64_t> GpuFrames::modifiers(std::uint32_t fourcc) const {
    std::vector<std::uint64_t> out;
    if (!state_->importOk) {
        return out;
    }
    EGLint count = 0;
    if (!state_->queryModifiers(state_->display, static_cast<EGLint>(fourcc), 0, nullptr, nullptr, &count) || count <= 0) {
        return out;
    }
    std::vector<std::uint64_t> all(static_cast<std::size_t>(count));
    std::vector<EGLBoolean> externalOnly(static_cast<std::size_t>(count));
    if (!state_->queryModifiers(state_->display, static_cast<EGLint>(fourcc), count, all.data(), externalOnly.data(), &count)) {
        return out;
    }
    // An external-only image needs samplerExternalOES and cannot go to CUDA; NVIDIA lists LINEAR
    // that way. GNOME then picks one of the tiled ones.
    for (EGLint index = 0; index < count; ++index) {
        if (!externalOnly[static_cast<std::size_t>(index)]) out.push_back(all[static_cast<std::size_t>(index)]);
    }
    return out;
}

AVFrame* GpuFrames::toCuda(const DmabufPicture& picture, int outWidth, int outHeight) {
    State& s = *state_;
    if (!s.importOk || !s.makeCurrent() || !s.openCuda()) {
        return nullptr;
    }
    const State::Imported* source = s.import(picture);
    if (source == nullptr || !s.convert(*source, outWidth, outHeight)) {
        return nullptr;
    }
    auto* device = reinterpret_cast<AVHWDeviceContext*>(s.cudaDeviceRef->data);
    auto* cudaContext = static_cast<AVCUDADeviceContext*>(device->hwctx);
    if (s.cuCtxPush(cudaContext->cuda_ctx) != 0) {
        return nullptr;
    }
    AVFrame* frame = nullptr;
    bool ok = true;
    if (s.cudaFrames == nullptr) {
        s.cudaFrames = av_hwframe_ctx_alloc(s.cudaDeviceRef);
        auto* frames = reinterpret_cast<AVHWFramesContext*>(s.cudaFrames->data);
        frames->format = AV_PIX_FMT_CUDA;
        frames->sw_format = AV_PIX_FMT_NV12;
        frames->width = outWidth;
        frames->height = outHeight;
        if (av_hwframe_ctx_init(s.cudaFrames) < 0) {
            av_buffer_unref(&s.cudaFrames);
            ok = false;
        }
    }
    for (int plane = 0; ok && plane < 2; ++plane) {
        if (s.planeResource[plane] == nullptr && s.cuRegisterImage(&s.planeResource[plane], s.planeTexture[plane], kGlTexture2D, kCuRegisterReadOnly) != 0) {
            s.planeResource[plane] = nullptr;
            ok = false;
        }
    }
    if (ok) {
        frame = av_frame_alloc();
        if (av_hwframe_get_buffer(s.cudaFrames, frame, 0) < 0) {
            av_frame_free(&frame);
            ok = false;
        }
    }
    // Mapping waits for the shader; the copy is done when cuMemcpy2D comes back, so the
    // PipeWire buffer can go back to GNOME right after.
    if (ok && s.cuMap(2, s.planeResource, nullptr) == 0) {
        for (int plane = 0; plane < 2 && ok; ++plane) {
            CUarray array = nullptr;
            if (s.cuMappedArray(&array, s.planeResource[plane], 0, 0) != 0) {
                ok = false;
                break;
            }
            CudaCopy2D copy;
            copy.srcMemoryType = kCuMemoryArray;
            copy.srcArray = array;
            copy.dstMemoryType = kCuMemoryDevice;
            copy.dstDevice = reinterpret_cast<CUdeviceptr>(frame->data[plane]);
            copy.dstPitch = static_cast<std::size_t>(frame->linesize[plane]);
            copy.WidthInBytes = static_cast<std::size_t>(outWidth);
            copy.Height = static_cast<std::size_t>(plane == 0 ? outHeight : outHeight / 2);
            ok = s.cuCopy2D(&copy) == 0;
        }
        s.cuUnmap(2, s.planeResource, nullptr);
    } else {
        ok = false;
    }
    CUcontext popped = nullptr;
    s.cuCtxPop(&popped);
    if (!ok) {
        av_frame_free(&frame);
        return nullptr;
    }
    return frame;
}

bool GpuFrames::toMemory(const DmabufPicture& picture, std::vector<std::uint8_t>& bgra) {
    State& s = *state_;
    if (!s.importOk || !s.makeCurrent()) {
        return false;
    }
    State::Imported* source = s.import(picture);
    if (source == nullptr) {
        return false;
    }
    if (source->target == 0) {
        s.genFramebuffers(1, &source->target);
        s.bindFramebuffer(kGlFramebuffer, source->target);
        s.framebufferTexture2D(kGlFramebuffer, kGlColorAttachment0, kGlTexture2D, source->texture, 0);
        if (s.checkFramebuffer(kGlFramebuffer) != kGlFramebufferComplete) {
            s.bindFramebuffer(kGlFramebuffer, 0);
            return false;
        }
    }
    s.bindFramebuffer(kGlFramebuffer, source->target);
    bgra.resize(static_cast<std::size_t>(picture.width) * picture.height * 4);
    s.pixelStorei(kGlPackAlignment, 4);
    s.readPixels(0, 0, picture.width, picture.height, kGlBgra, kGlUnsignedByte, bgra.data());
    s.bindFramebuffer(kGlFramebuffer, 0);
    return true;
}

void GpuFrames::forget() {
    State& s = *state_;
    if (s.importOk && !s.imported.empty() && s.makeCurrent()) {
        s.dropImported();
    }
}

}
