#ifndef RUNNER_MUSIC_VISUALIZER_H_
#define RUNNER_MUSIC_VISUALIZER_H_

#ifndef AURALIS_CAPTURE_STANDALONE
#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <flutter/encodable_value.h>
#endif
#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

// WASAPI process loopback with an endpoint fallback on older systems.
class MusicVisualizer {
 public:
#ifdef AURALIS_CAPTURE_STANDALONE
  MusicVisualizer() = default;
#else
  explicit MusicVisualizer(flutter::BinaryMessenger* messenger);
#endif
  void Start();
  int Read(uint8_t* output, int capacity, int* rate);
  ~MusicVisualizer();
  void Stop();
 private:
  void Capture();
#ifndef AURALIS_CAPTURE_STANDALONE
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
#endif
  std::atomic<bool> running_{false};
  std::atomic<int> status_{0};
  std::thread thread_;
  std::mutex mutex_;
  std::vector<uint8_t> samples_;
  int rate_ = 48000;
};
#endif
