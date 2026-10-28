#include <obs-module.h>
#include <util/platform.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <sys/mman.h>
#include <string.h>
#include <unistd.h>

enum { kWidth = 1920, kHeight = 1080, kMagic = 0x4E58434D, kHeader = 32, kFrameNs = 16666667 };

struct nexus_camera {
	obs_source_t *source;
	uint8_t *pixels;
	pthread_t thread;
	atomic_int running;
};

static const char *nexus_name(void *unused)
{
	(void)unused;
	return "Nexus Camera";
}

static void nexus_frame(struct nexus_camera *camera)
{
	struct obs_source_frame frame = {0};
	int fd = open("/tmp/nexus-camera", O_RDONLY);
	if (fd >= 0) {
		size_t bytes = kHeader + (size_t)kWidth * kHeight * 4;
		void *mapped = mmap(NULL, bytes, PROT_READ, MAP_SHARED, fd, 0);
		close(fd);
		if (mapped != MAP_FAILED) {
			uint32_t magic = *(uint32_t *)mapped;
			uint32_t width = *(uint32_t *)((char *)mapped + 4);
			uint32_t height = *(uint32_t *)((char *)mapped + 8);
			uint32_t live = *(uint32_t *)((char *)mapped + 16);
			if (magic == kMagic && live && width == kWidth && height == kHeight)
				memcpy(camera->pixels, (char *)mapped + kHeader, (size_t)kWidth * kHeight * 4);
			else
				memset(camera->pixels, 0, (size_t)kWidth * kHeight * 4);
			munmap(mapped, bytes);
		}
	}

	frame.data[0] = camera->pixels;
	frame.linesize[0] = kWidth * 4;
	frame.width = kWidth;
	frame.height = kHeight;
	frame.format = VIDEO_FORMAT_BGRA;
	frame.full_range = true;
	frame.timestamp = os_gettime_ns();
	obs_source_output_video(camera->source, &frame);
}

static void *nexus_pump(void *data)
{
	struct nexus_camera *camera = data;
	while (atomic_load(&camera->running)) {
		uint64_t start = os_gettime_ns();
		nexus_frame(camera);
		uint64_t spent = os_gettime_ns() - start;
		if (spent < kFrameNs)
			os_sleepto_ns(os_gettime_ns() + (kFrameNs - spent));
	}
	return NULL;
}

static void *nexus_create(obs_data_t *settings, obs_source_t *source)
{
	struct nexus_camera *camera;
	(void)settings;
	camera = bzalloc(sizeof(*camera));
	camera->source = source;
	camera->pixels = bzalloc((size_t)kWidth * kHeight * 4);
	atomic_store(&camera->running, 1);
	pthread_create(&camera->thread, NULL, nexus_pump, camera);
	return camera;
}

static void nexus_destroy(void *data)
{
	struct nexus_camera *camera = data;
	atomic_store(&camera->running, 0);
	pthread_join(camera->thread, NULL);
	bfree(camera->pixels);
	bfree(camera);
}

static uint32_t nexus_width(void *data)
{
	(void)data;
	return kWidth;
}

static uint32_t nexus_height(void *data)
{
	(void)data;
	return kHeight;
}

OBS_DECLARE_MODULE()

bool obs_module_load(void)
{
	struct obs_source_info info = {0};
	info.id = "nexus_camera";
	info.type = OBS_SOURCE_TYPE_INPUT;
	info.output_flags = OBS_SOURCE_ASYNC_VIDEO;
	info.get_name = nexus_name;
	info.create = nexus_create;
	info.destroy = nexus_destroy;
	info.get_width = nexus_width;
	info.get_height = nexus_height;
	obs_register_source(&info);
	return true;
}
