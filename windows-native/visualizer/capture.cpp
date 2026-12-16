#include "../../windows/runner/music_visualizer.h"

extern "C" {
__declspec(dllexport) MusicVisualizer* auralis_capture_start() noexcept {
  try {
    auto capture = std::make_unique<MusicVisualizer>();
    capture->Start();
    return capture.release();
  } catch (...) {
    return nullptr;
  }
}

__declspec(dllexport) int auralis_capture_read(MusicVisualizer* capture,
    uint8_t* output, int capacity, int* rate) noexcept {
  return capture ? capture->Read(output, capacity, rate) : -1;
}

__declspec(dllexport) void auralis_capture_stop(MusicVisualizer* capture) noexcept {
  delete capture;
}
}
