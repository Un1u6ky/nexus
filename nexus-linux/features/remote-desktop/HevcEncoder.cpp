#include "HevcEncoder.hpp"

#include "BandPool.hpp"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libswscale/swscale.h>
}

#include <algorithm>
#include <condition_variable>
#include <cstdio>
#include <functional>
#include <mutex>
#include <thread>

namespace nexus {
namespace {

// Splits Annex-B into NAL units with their start codes kept.
std::vector<Bytes> nalUnits(const std::uint8_t* data, std::size_t size) {
    std::vector<std::size_t> starts;
    for (std::size_t index = 0; index + 2 < size; ++index) {
        if (data[index] == 0 && data[index + 1] == 0 && data[index + 2] == 1) {
            starts.push_back(index > 0 && data[index - 1] == 0 ? index - 1 : index);
            index += 2;
        }
    }
    std::vector<Bytes> units;
    for (std::size_t at = 0; at < starts.size(); ++at) {
        const std::size_t end = at + 1 < starts.size() ? starts[at + 1] : size;
        units.emplace_back(data + starts[at], data + end);
    }
    return units;
}

int nalType(const Bytes& unit, bool h264) {
    std::size_t index = 0;
    while (index < unit.size() && unit[index] == 0) ++index;
    if (index >= unit.size()) return -1;
    return h264 ? (unit[index] & 0x1f) : (index + 1 < unit.size() ? (unit[index + 1] >> 1) & 0x3f : -1);
}

bool h264HasKeyframe(const Bytes& access) {
    for (const auto& unit : nalUnits(access.data(), access.size())) {
        if (nalType(unit, true) == 5) return true;
    }
    return false;
}

}

void encodedSize(int width, int height, int& outWidth, int& outHeight) {
    double scale = std::min({1.0, 3840.0 / std::max(1, width), 2160.0 / std::max(1, height)});
    outWidth = std::max(2, static_cast<int>(width * scale) & ~1);
    outHeight = std::max(2, static_cast<int>(height * scale) & ~1);
}

HevcEncoder::~HevcEncoder() {
    close();
}

void HevcEncoder::close() {
    if (codec_ != nullptr) avcodec_free_context(&codec_);
    if (frame_ != nullptr) av_frame_free(&frame_);
    if (hardware_ != nullptr) av_frame_free(&hardware_);
    if (packet_ != nullptr) av_packet_free(&packet_);
    if (device_ != nullptr) av_buffer_unref(&device_);
    sws_freeContext(scale_);
    scale_ = nullptr;
    for (auto* band : bands_) sws_freeContext(band);
    bands_.clear();
    name_.clear();
    cudaPool_ = nullptr;
    parameterSets_.clear();
    pts_ = 0;
}

bool HevcEncoder::open(int width, int height, int fps, bool h264) {
    close();
    h264_ = h264;
    const char* choices[3] = {h264 ? "h264_nvenc" : "hevc_nvenc", h264 ? "h264_vaapi" : "hevc_vaapi", h264 ? "libx264" : "libx265"};
    for (const char* encoder : choices) {
        if (tryOpen(encoder, width, height, fps)) {
            name_ = encoder;
            std::fprintf(stderr, "%s encoder: %s %dx%d %d fps\n", h264 ? "Web screen" : "Remote desktop", encoder, width, height, fps);
            return true;
        }
        close();
        h264_ = h264;
    }
    return false;
}

bool HevcEncoder::openCuda(int width, int height, int fps, AVBufferRef* frames, bool h264) {
    close();
    h264_ = h264;
    const char* encoder = h264 ? "h264_nvenc" : "hevc_nvenc";
    if (frames != nullptr && tryOpen(encoder, width, height, fps, frames)) {
        name_ = encoder;
        cudaPool_ = frames->data;
        std::fprintf(stderr, "%s encoder: %s from the graphics card %dx%d %d fps\n", h264 ? "Web screen" : "Remote desktop", encoder, width, height, fps);
        return true;
    }
    close();
    return false;
}

bool HevcEncoder::usesFrames(const AVBufferRef* frames) const {
    return codec_ != nullptr && frames != nullptr && cudaPool_ == frames->data;
}

bool HevcEncoder::tryOpen(const char* encoder, int width, int height, int fps, AVBufferRef* cudaFrames) {
    const AVCodec* codec = avcodec_find_encoder_by_name(encoder);
    if (codec == nullptr) {
        return false;
    }
    const std::string encoderName(encoder);
    const bool vaapi = encoderName.size() >= 6 && encoderName.substr(encoderName.size() - 6) == "_vaapi";
    const bool x265 = encoderName == "libx265" || encoderName == "libx264";
    const long bitrate = h264_ ? std::max(2'000'000L, static_cast<long>(static_cast<long long>(width) * height * fps * 0.064)) : kBitRate;
    codec_ = avcodec_alloc_context3(codec);
    codec_->width = width;
    codec_->height = height;
    codec_->time_base = AVRational{1, fps};
    codec_->framerate = AVRational{fps, 1};
    codec_->bit_rate = bitrate;
    codec_->rc_max_rate = bitrate;
    codec_->rc_min_rate = bitrate;
    codec_->rc_buffer_size = static_cast<int>(bitrate / fps);
    codec_->gop_size = h264_ ? fps * 2 : fps * 3600;
    codec_->keyint_min = h264_ ? fps * 2 : fps * 3600;
    codec_->max_b_frames = 0;
    codec_->flags |= AV_CODEC_FLAG_LOW_DELAY;
    codec_->colorspace = AVCOL_SPC_BT709;
    codec_->color_primaries = AVCOL_PRI_BT709;
    codec_->color_trc = AVCOL_TRC_BT709;
    codec_->color_range = AVCOL_RANGE_MPEG;
    codec_->sample_aspect_ratio = AVRational{1, 1};
    AVDictionary* options = nullptr;
    softwareFormat_ = x265 ? AV_PIX_FMT_YUV420P : AV_PIX_FMT_NV12;
    if (vaapi) {
        if (av_hwdevice_ctx_create(&device_, AV_HWDEVICE_TYPE_VAAPI, nullptr, nullptr, 0) < 0) {
            return false;
        }
        AVBufferRef* frames = av_hwframe_ctx_alloc(device_);
        auto* context = reinterpret_cast<AVHWFramesContext*>(frames->data);
        context->format = AV_PIX_FMT_VAAPI;
        context->sw_format = AV_PIX_FMT_NV12;
        context->width = width;
        context->height = height;
        context->initial_pool_size = 4;
        if (av_hwframe_ctx_init(frames) < 0) {
            av_buffer_unref(&frames);
            return false;
        }
        codec_->hw_frames_ctx = av_buffer_ref(frames);
        av_buffer_unref(&frames);
        codec_->pix_fmt = AV_PIX_FMT_VAAPI;
        av_dict_set(&options, "rc_mode", "CBR", 0);
        av_dict_set(&options, "async_depth", "1", 0);
    } else if (x265) {
        codec_->pix_fmt = AV_PIX_FMT_YUV420P;
        codec_->thread_count = 0;
        av_dict_set(&options, "preset", "ultrafast", 0);
        av_dict_set(&options, "tune", "zerolatency", 0);
        av_dict_set(&options, "forced-idr", "1", 0);
        char params[256];
        const int gop = h264_ ? fps * 2 : fps * 3600;
        std::snprintf(params, sizeof params, "repeat-headers=1:bframes=0:scenecut=0:keyint=%d:min-keyint=%d:vbv-maxrate=%ld:vbv-bufsize=%ld:strict-cbr=1:log-level=error",
            gop, gop, bitrate / 1000, bitrate / 1000 / fps);
        av_dict_set(&options, h264_ ? "x264-params" : "x265-params", params, 0);
    } else {
        codec_->pix_fmt = AV_PIX_FMT_NV12;
        if (cudaFrames != nullptr) {
            // The pictures are made on the card: the encoder takes their pool and copies nothing.
            codec_->pix_fmt = AV_PIX_FMT_CUDA;
            codec_->sw_pix_fmt = AV_PIX_FMT_NV12;
            codec_->hw_frames_ctx = av_buffer_ref(cudaFrames);
        }
        av_dict_set(&options, "preset", "p1", 0);
        av_dict_set(&options, "tune", "ull", 0);
        av_dict_set(&options, "rc", "cbr", 0);
        av_dict_set(&options, "zerolatency", "1", 0);
        av_dict_set(&options, "delay", "0", 0);
        av_dict_set(&options, "forced-idr", "1", 0);
    }
    const int result = avcodec_open2(codec_, codec, &options);
    av_dict_free(&options);
    if (result < 0) {
        return false;
    }
    packet_ = av_packet_alloc();
    width_ = width;
    height_ = height;
    if (cudaFrames != nullptr) {
        return true;
    }
    frame_ = av_frame_alloc();
    frame_->format = softwareFormat_;
    frame_->width = width;
    frame_->height = height;
    if (av_frame_get_buffer(frame_, 32) < 0) {
        return false;
    }
    if (vaapi) {
        hardware_ = av_frame_alloc();
    }
    return true;
}

std::vector<Bytes> HevcEncoder::encode(AVFrame* frame, bool keyframe) {
    if (codec_ == nullptr || cudaPool_ == nullptr || frame == nullptr) {
        return {};
    }
    frame->pts = pts_++;
    frame->pict_type = keyframe ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;
    return send(frame);
}

std::vector<Bytes> HevcEncoder::encode(const std::uint8_t* pixels, int width, int height, int stride, int pixelFormat, bool keyframe) {
    std::vector<Bytes> out;
    if (codec_ == nullptr || frame_ == nullptr) {
        return out;
    }
    av_frame_make_writable(frame_);
    const auto bt709 = [](SwsContext* context) {
        int* inverse = nullptr;
        int* table = nullptr;
        int srcRange = 0, dstRange = 0, brightness = 0, contrast = 0, saturation = 0;
        if (sws_getColorspaceDetails(context, &inverse, &srcRange, &table, &dstRange, &brightness, &contrast, &saturation) >= 0) {
            const int* coefficients = sws_getCoefficients(SWS_CS_ITU709);
            sws_setColorspaceDetails(context, coefficients, 1, coefficients, 0, brightness, contrast, saturation);
        }
    };
    if (width == width_ && height == height_) {
        // Same size: convert eight bands of rows at once, one thread each. A single
        // converter was most of the time a frame took at 1440p.
        constexpr int kBands = 8;
        static BandPool pool(kBands);
        const int band = ((height / kBands) + 1) & ~1;
        if (bands_.size() != kBands) {
            for (auto* old : bands_) sws_freeContext(old);
            bands_.assign(kBands, nullptr);
        }
        int used = 0;
        for (int index = 0; index < kBands; ++index) {
            const int top = index * band;
            const int rows = std::min(band, height - top);
            if (rows <= 0) break;
            ++used;
            bands_[index] = sws_getCachedContext(bands_[index], width, rows, static_cast<AVPixelFormat>(pixelFormat), width, rows, static_cast<AVPixelFormat>(softwareFormat_), SWS_POINT, nullptr, nullptr, nullptr);
            if (bands_[index] == nullptr) return out;
            bt709(bands_[index]);
        }
        pool.run(used, [this, band, height, pixels, stride](int index) {
            {
                const int top = index * band;
                const int rows = std::min(band, height - top);
                const std::uint8_t* source[1] = {pixels + static_cast<std::size_t>(top) * stride};
                const int sourceStride[1] = {stride};
                std::uint8_t* target[4] = {frame_->data[0] + top * frame_->linesize[0], nullptr, nullptr, nullptr};
                if (softwareFormat_ == AV_PIX_FMT_NV12) {
                    target[1] = frame_->data[1] + (top / 2) * frame_->linesize[1];
                } else {
                    target[1] = frame_->data[1] + (top / 2) * frame_->linesize[1];
                    target[2] = frame_->data[2] + (top / 2) * frame_->linesize[2];
                }
                sws_scale(bands_[index], source, sourceStride, 0, rows, target, frame_->linesize);
            }
        });
    } else {
        scale_ = sws_getCachedContext(scale_, width, height, static_cast<AVPixelFormat>(pixelFormat), width_, height_, static_cast<AVPixelFormat>(softwareFormat_), SWS_BILINEAR, nullptr, nullptr, nullptr);
        if (scale_ == nullptr) {
            return out;
        }
        bt709(scale_);
        const std::uint8_t* source[1] = {pixels};
        const int sourceStride[1] = {stride};
        sws_scale(scale_, source, sourceStride, 0, height, frame_->data, frame_->linesize);
    }
    frame_->pts = pts_++;
    frame_->pict_type = keyframe ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;
    AVFrame* input = frame_;
    if (hardware_ != nullptr) {
        av_frame_unref(hardware_);
        if (av_hwframe_get_buffer(codec_->hw_frames_ctx, hardware_, 0) < 0 || av_hwframe_transfer_data(hardware_, frame_, 0) < 0) {
            return out;
        }
        hardware_->pts = frame_->pts;
        hardware_->pict_type = frame_->pict_type;
        input = hardware_;
    }
    return send(input);
}

std::vector<Bytes> HevcEncoder::encodeFrame(const AVFrame* source, bool keyframe) {
    std::vector<Bytes> out;
    if (codec_ == nullptr || frame_ == nullptr || source == nullptr || source->width <= 0 || source->height <= 0) {
        return out;
    }
    av_frame_make_writable(frame_);
    scale_ = sws_getCachedContext(scale_, source->width, source->height, static_cast<AVPixelFormat>(source->format), width_, height_, static_cast<AVPixelFormat>(softwareFormat_), SWS_BILINEAR, nullptr, nullptr, nullptr);
    if (scale_ == nullptr) {
        return out;
    }
    const int* coefficients = sws_getCoefficients(SWS_CS_ITU709);
    int* inverse = nullptr;
    int* table = nullptr;
    int srcRange = 0, dstRange = 0, brightness = 0, contrast = 0, saturation = 0;
    if (sws_getColorspaceDetails(scale_, &inverse, &srcRange, &table, &dstRange, &brightness, &contrast, &saturation) >= 0) {
        sws_setColorspaceDetails(scale_, coefficients, 1, coefficients, 0, brightness, contrast, saturation);
    }
    sws_scale(scale_, source->data, source->linesize, 0, source->height, frame_->data, frame_->linesize);
    frame_->pts = pts_++;
    frame_->pict_type = keyframe ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;
    AVFrame* input = frame_;
    if (hardware_ != nullptr) {
        av_frame_unref(hardware_);
        if (av_hwframe_get_buffer(codec_->hw_frames_ctx, hardware_, 0) < 0 || av_hwframe_transfer_data(hardware_, frame_, 0) < 0) {
            return out;
        }
        hardware_->pts = frame_->pts;
        hardware_->pict_type = frame_->pict_type;
        input = hardware_;
    }
    return send(input);
}

std::vector<Bytes> HevcEncoder::send(AVFrame* input) {
    std::vector<Bytes> out;
    if (avcodec_send_frame(codec_, input) < 0) {
        return out;
    }
    while (avcodec_receive_packet(codec_, packet_) >= 0) {
        Bytes access(packet_->data, packet_->data + packet_->size);
        // Keep the parameter sets and put them in front of any keyframe that lacks them.
        bool hasSets = false;
        Bytes sets;
        for (const auto& unit : nalUnits(access.data(), access.size())) {
            const int type = nalType(unit, h264_);
            const bool isSet = h264_ ? (type == 7 || type == 8) : (type >= 32 && type <= 34);
            if (isSet) {
                hasSets = true;
                sets.insert(sets.end(), unit.begin(), unit.end());
            }
        }
        if (hasSets) {
            parameterSets_ = sets;
        } else if ((h264_ ? h264HasKeyframe(access) : hevcHasKeyframe(access)) && !parameterSets_.empty()) {
            access.insert(access.begin(), parameterSets_.begin(), parameterSets_.end());
        }
        out.push_back(std::move(access));
        av_packet_unref(packet_);
    }
    return out;
}

}
