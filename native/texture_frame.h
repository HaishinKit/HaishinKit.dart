#pragma once

#include <atomic>
#include <cstdint>

#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#include <limits.h>
#include <string>
#include <unistd.h>
#endif

namespace haishin_kit {

// The session already loaded Native AOT before registering a texture.
// Reuse that exact module for the lifetime of the process.
struct FrameApi {
  using Read = int (*)(int, int, uint8_t**, int*, int*, int*);
  using Free = void (*)(uint8_t*);
  Read read = nullptr;
  Free release = nullptr;

  FrameApi() {
#ifdef _WIN32
    auto module = GetModuleHandleW(L"HaishinKitFFI.dll");
    if (!module) return;
    read = reinterpret_cast<Read>(reinterpret_cast<void*>(GetProcAddress(module, "hk_render")));
    release = reinterpret_cast<Free>(reinterpret_cast<void*>(GetProcAddress(module, "hk_free")));
#else
    char path[PATH_MAX];
    auto size = readlink("/proc/self/exe", path, sizeof(path));
    if (size <= 0 || size == sizeof(path)) return;
    std::string file(path, size);
    file.resize(file.rfind('/') + 1);
    file += "lib/HaishinKitFFI.so";
    auto* module = dlopen(file.c_str(), RTLD_NOW | RTLD_NOLOAD);
    if (!module) return;
    read = reinterpret_cast<Read>(dlsym(module, "hk_render"));
    release = reinterpret_cast<Free>(dlsym(module, "hk_free"));
#endif
  }

  static const FrameApi& Get() {
    static const FrameApi api;
    return api;
  }
};

// Only the raster thread swaps buffers. Flutter borrows the latest RGBA
// snapshot until the next raster callback, or until unregistration finishes.
struct Frame {
  explicit Frame(int session) : session(session) {}
  ~Frame() {
    if (pixels) FrameApi::Get().release(pixels);
  }

  enum Format { Rgba = 0, Bgra = 1, Hlg = 2 };

  bool Refresh(Format format = Rgba) {
    int w = 0, h = 0;
    const auto& api = FrameApi::Get();
    int state = api.read(session, format, &pixels, &capacity, &w, &h);
    if (state < 0) {
      // A missing texture callback result leaves Flutter's previous GPU image
      // on screen. Replace it with opaque black on the raster thread instead.
      size.store(0);
      if (format == Hlg || !pixels) {
        width = height = 0;
      } else {
        // RGBA/BGRA frames have even dimensions and hold at least 2x2 pixels.
        width = height = 2;
        for (int i = 0; i < 16; i += 4) {
          pixels[i] = pixels[i + 1] = pixels[i + 2] = 0;
          pixels[i + 3] = 255;
        }
      }
    } else if (state > 0) {
      width = w;
      height = h;
      size.store((int64_t{w} << 32) | h);
    }
    return width > 0;
  }

  const int session;
  uint8_t* pixels = nullptr;
  int capacity = 0;
  int width = 0;
  int height = 0;
  std::atomic<int64_t> size{0};
};

}  // namespace haishin_kit
