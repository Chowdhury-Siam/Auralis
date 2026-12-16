#include "music_visualizer.h"

#include <windows.h>
#include <audioclient.h>
#if __has_include(<audioclientactivationparams.h>)
#include <audioclientactivationparams.h>
#define AURALIS_PROCESS_LOOPBACK 1
#endif
#include <mmdeviceapi.h>
#include <ks.h>
#include <ksmedia.h>
#include <mmreg.h>
#include <wrl/client.h>
#include <wrl/implements.h>
#ifndef AURALIS_CAPTURE_STANDALONE
#include <flutter/standard_method_codec.h>
#endif
#include <algorithm>
#include <cmath>
#include <cstring>
#include <utility>

using Microsoft::WRL::ComPtr;
#ifndef AURALIS_CAPTURE_STANDALONE
using flutter::EncodableMap;
using flutter::EncodableValue;
#endif

#if defined(AURALIS_PROCESS_LOOPBACK)
namespace {
using Microsoft::WRL::ClassicCom;
using Microsoft::WRL::FtmBase;
using Microsoft::WRL::Make;
using Microsoft::WRL::RuntimeClass;
using Microsoft::WRL::RuntimeClassFlags;

// The completion object owns its signal and parameters even if the visualizer
// closes before Windows finishes activating the process loopback.
class ProcessCaptureActivation final
    : public RuntimeClass<RuntimeClassFlags<ClassicCom>, FtmBase,
                          IActivateAudioInterfaceCompletionHandler> {
 public:
  ProcessCaptureActivation() {
    parameters_.ActivationType = AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK;
    parameters_.ProcessLoopbackParams.TargetProcessId = GetCurrentProcessId();
    parameters_.ProcessLoopbackParams.ProcessLoopbackMode =
        PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE;
  }
  ~ProcessCaptureActivation() {
    if (event_) CloseHandle(event_);
  }

  HRESULT Start(ComPtr<IActivateAudioInterfaceAsyncOperation>& operation) {
    if (!event_) return HRESULT_FROM_WIN32(GetLastError());
    PROPVARIANT input{};
    input.vt = VT_BLOB;
    input.blob.cbSize = static_cast<ULONG>(sizeof(parameters_));
    input.blob.pBlobData = reinterpret_cast<BYTE*>(&parameters_);
    return ActivateAudioInterfaceAsync(
        VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK, __uuidof(IAudioClient),
        &input, this, operation.GetAddressOf());
  }

  HRESULT STDMETHODCALLTYPE ActivateCompleted(
      IActivateAudioInterfaceAsyncOperation* operation) override {
    ComPtr<IUnknown> activated;
    HRESULT result = E_FAIL;
    status_ = operation->GetActivateResult(&result, activated.GetAddressOf());
    if (SUCCEEDED(status_)) {
      status_ = FAILED(result) ? result : activated.As(&client_);
    }
    SetEvent(event_);
    return S_OK;
  }

  HRESULT Wait(const std::atomic<bool>& running, ComPtr<IAudioClient>& client) {
    const auto started = GetTickCount64();
    while (running && GetTickCount64() - started < 1500) {
      const DWORD result = WaitForSingleObject(event_, 15);
      if (result == WAIT_TIMEOUT) continue;
      if (result != WAIT_OBJECT_0) return E_FAIL;
      if (SUCCEEDED(status_)) client = client_;
      return status_;
    }
    return HRESULT_FROM_WIN32(ERROR_CANCELLED);
  }

 private:
  HANDLE event_ = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  AUDIOCLIENT_ACTIVATION_PARAMS parameters_{};
  ComPtr<IAudioClient> client_;
  HRESULT status_ = E_PENDING;
};
}  // namespace
#endif

#ifndef AURALIS_CAPTURE_STANDALONE
MusicVisualizer::MusicVisualizer(flutter::BinaryMessenger* messenger) {
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "app.auralis/visualizer",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "start") {
      Start();
      result->Success();
    } else if (call.method_name() == "stop") {
      Stop();
      result->Success();
    } else if (call.method_name() == "read") {
      if (status_ < 0) {
        result->Error("capture", "Windows output audio is unavailable. Check the output device and try again.");
      } else {
        std::vector<uint8_t> samples;
        int rate;
        {
          std::lock_guard<std::mutex> lock(mutex_);
          samples = samples_;
          samples_.clear();
          rate = rate_;
        }
        if (samples.empty()) result->Success();
        else result->Success(EncodableValue(EncodableMap{
          {EncodableValue("samples"), EncodableValue(std::move(samples))},
          {EncodableValue("rate"), EncodableValue(rate)},
          {EncodableValue("format"), EncodableValue("float32le")}
        }));
      }
    } else {
      result->NotImplemented();
    }
  });
}

#endif

MusicVisualizer::~MusicVisualizer() {
#ifndef AURALIS_CAPTURE_STANDALONE
  channel_->SetMethodCallHandler(nullptr);
#endif
  Stop();
}

void MusicVisualizer::Start() {
  Stop();
  running_ = true;
  status_ = 1;
  thread_ = std::thread(&MusicVisualizer::Capture, this);
}

int MusicVisualizer::Read(uint8_t* output, int capacity, int* rate) {
  if (status_ < 0 || !output || !rate || capacity < 0) return -1;
  std::lock_guard<std::mutex> lock(mutex_);
  if (samples_.size() > static_cast<size_t>(capacity)) return -1;
  const auto size = static_cast<int>(samples_.size());
  if (size != 0) std::memcpy(output, samples_.data(), size);
  *rate = rate_;
  samples_.clear();
  return size;
}

void MusicVisualizer::Stop() {
  running_ = false;
  if (thread_.joinable()) thread_.join();
  status_ = 0;
  std::lock_guard<std::mutex> lock(mutex_);
  samples_.clear();
}

void MusicVisualizer::Capture() {
  const HRESULT initialized = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(initialized)) { status_ = -1; return; }
  auto capture = [this]() -> HRESULT {
    ComPtr<IMMDeviceEnumerator> enumerator;
    ComPtr<IMMDevice> device;
    ComPtr<IAudioClient> client;
    ComPtr<IAudioCaptureClient> reader;
    WAVEFORMATEX* allocated = nullptr;
    WAVEFORMATEX process_format{};
    process_format.wFormatTag = WAVE_FORMAT_IEEE_FLOAT;
    process_format.nChannels = 2;
    process_format.nSamplesPerSec = 44100;
    process_format.wBitsPerSample = 32;
    process_format.nBlockAlign = 8;
    process_format.nAvgBytesPerSec = 352800;
    HRESULT hr = E_NOTIMPL;
#if defined(AURALIS_PROCESS_LOOPBACK)
    if (auto activation = Make<ProcessCaptureActivation>()) {
      ComPtr<IActivateAudioInterfaceAsyncOperation> operation;
      hr = activation->Start(operation);
      if (SUCCEEDED(hr)) hr = activation->Wait(running_, client);
      if (SUCCEEDED(hr)) {
        const DWORD flags =
            AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM;
        hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags,
                                0, 0, &process_format, nullptr);
        if (hr == AUDCLNT_E_UNSUPPORTED_FORMAT || hr == E_INVALIDARG) {
          process_format.wFormatTag = WAVE_FORMAT_PCM;
          process_format.wBitsPerSample = 16;
          process_format.nBlockAlign = 4;
          process_format.nAvgBytesPerSec = 176400;
          hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags,
                                  0, 0, &process_format, nullptr);
        }
      }
    }
#endif
    if (!running_) return S_OK;
    const bool process_capture = SUCCEEDED(hr);
#ifdef AURALIS_CAPTURE_STANDALONE
    if (!process_capture) return hr;
#endif
    if (!process_capture) {
      // Older Windows builds do not offer process loopback. Preserve the
      // endpoint capture path on those systems.
      client.Reset();
      hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
          CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
      if (FAILED(hr)) return hr;
      hr = enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia, &device);
      if (FAILED(hr)) return hr;
      hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
          reinterpret_cast<void**>(client.GetAddressOf()));
      if (FAILED(hr)) return hr;
      hr = client->GetMixFormat(&allocated);
      if (FAILED(hr)) return hr;
    }
    std::unique_ptr<WAVEFORMATEX, decltype(&CoTaskMemFree)> owned_format(
        allocated, CoTaskMemFree);
    const auto* format = owned_format ? owned_format.get() : &process_format;
    bool floating = format->wFormatTag == WAVE_FORMAT_IEEE_FLOAT;
    bool pcm = format->wFormatTag == WAVE_FORMAT_PCM;
    if (format->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
        format->cbSize >= sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX)) {
      const auto* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(format);
      floating = IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT);
      pcm = IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_PCM);
    }
    if ((!floating && !pcm) || (floating && format->wBitsPerSample != 32) ||
        (pcm && format->wBitsPerSample != 16 && format->wBitsPerSample != 24 &&
         format->wBitsPerSample != 32) || !format->nChannels) return E_NOTIMPL;
    if (!process_capture) {
      hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED,
          AUDCLNT_STREAMFLAGS_LOOPBACK, 1000000, 0, format, nullptr);
      if (FAILED(hr)) return hr;
    }
    hr = client->GetService(IID_PPV_ARGS(&reader));
    if (FAILED(hr)) return hr;
    hr = client->Start();
    if (FAILED(hr)) return hr;
    // Preserve quiet samples before compensating the player's software gain.
    // Reducing them to 8-bit here loses the music at low listening volumes.
    std::vector<float> ring(1024, 0.0f);
    size_t cursor = 0;
    status_ = 2;
    while (running_) {
      UINT32 frames = 0;
      hr = reader->GetNextPacketSize(&frames);
      if (FAILED(hr)) break;
      bool changed = false;
      while (frames && running_) {
        BYTE* bytes = nullptr;
        DWORD flags = 0;
        hr = reader->GetBuffer(&bytes, &frames, &flags, nullptr, nullptr);
        if (FAILED(hr)) break;
        if (!frames) break;
        if (flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY) {
          std::fill(ring.begin(), ring.end(), 0.0f);
          cursor = 0;
        }
        const unsigned step = format->wBitsPerSample / 8;
        for (UINT32 i = 0; i < frames; ++i) {
          double mono = 0;
          if (!(flags & AUDCLNT_BUFFERFLAGS_SILENT) && bytes) {
            for (unsigned channel = 0; channel < format->nChannels; ++channel) {
              const BYTE* sample = bytes + i * format->nBlockAlign + channel * step;
              if (floating) {
                float value;
                std::memcpy(&value, sample, sizeof(value));
                if (std::isfinite(value)) mono += value;
              } else {
                int32_t value = 0;
                if (step == 2) {
                  int16_t pcm_sample;
                  std::memcpy(&pcm_sample, sample, sizeof(pcm_sample));
                  value = pcm_sample;
                  mono += value / 32768.0;
                } else if (step == 3) {
                  value = sample[0] | (sample[1] << 8) | (sample[2] << 16);
                  if (value & 0x800000) value |= ~0xffffff;
                  mono += value / 8388608.0;
                } else {
                  std::memcpy(&value, sample, 4);
                  mono += value / 2147483648.0;
                }
              }
            }
            mono /= format->nChannels;
          }
          ring[cursor] = static_cast<float>(std::clamp(mono, -1.0, 1.0));
          cursor = (cursor + 1) % ring.size();
        }
        hr = reader->ReleaseBuffer(frames);
        if (FAILED(hr)) break;
        changed = true;
        hr = reader->GetNextPacketSize(&frames);
        if (FAILED(hr)) break;
      }
      if (FAILED(hr)) break;
      // An empty WASAPI poll has no new samples. Leave the last new frame
      // available to the reader and let the renderer release stale input.
      if (changed) {
        std::lock_guard<std::mutex> lock(mutex_);
        rate_ = static_cast<int>(format->nSamplesPerSec);
        samples_.resize(ring.size() * sizeof(float));
        // Publish the chronological ring in at most two contiguous copies.
        const size_t tail_bytes = (ring.size() - cursor) * sizeof(float);
        std::memcpy(samples_.data(), ring.data() + cursor, tail_bytes);
        if (cursor != 0) {
          std::memcpy(samples_.data() + tail_bytes, ring.data(),
                      cursor * sizeof(float));
        }
      }
      Sleep(15);
    }
    client->Stop();
    return hr;
  };
  const HRESULT hr = capture();
  if (FAILED(hr) && running_) status_ = -1;
  CoUninitialize();
}
