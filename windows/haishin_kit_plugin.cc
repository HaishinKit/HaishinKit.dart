#include <haishin_kit/haishin_kit_plugin.h>

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <d3d11.h>
#include <wrl/client.h>

#include <map>
#include <memory>

#include "../native/texture_frame.h"
#include "hdr_monitor.h"

namespace {
using haishin_kit::Frame;
using haishin_kit::FrameApi;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

// Flutter opens the shared handle on its own D3D device. The native decoder
// supplies CPU RGBA, so only the final upload happens on this device.
class Surface {
 public:
  bool Initialize(flutter::PluginRegistrarWindows* plugin) {
    ComPtr<IDXGIAdapter> adapter;
    if (!plugin->GetGraphicsAdapter(&adapter) || !adapter) return false;
    if (FAILED(D3D11CreateDevice(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                                 D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
                                 D3D11_SDK_VERSION, &device_, nullptr, &context_))) {
      return false;
    }
    return Resize(2, 2);
  }

  const FlutterDesktopGpuSurfaceDescriptor* Upload(Frame& frame) {
    if (!frame.Refresh(Frame::Bgra)) return nullptr;
    const UINT width = static_cast<UINT>(frame.width);
    const UINT height = static_cast<UINT>(frame.height);
    if ((descriptor_.width != width || descriptor_.height != height) &&
        !Resize(width, height)) {
      failed.store(true);
      return nullptr;
    }
    context_->UpdateSubresource(texture_.Get(), 0, nullptr, frame.pixels, width * 4, 0);
    context_->Flush();
    if (FAILED(device_->GetDeviceRemovedReason())) {
      failed.store(true);
      return nullptr;
    }
    return &descriptor_;
  }

  std::atomic<bool> failed{false};

 private:
  bool Resize(UINT width, UINT height) {
    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = width;
    desc.Height = height;
    desc.MipLevels = desc.ArraySize = desc.SampleDesc.Count = 1;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
    desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED;
    ComPtr<ID3D11Texture2D> next;
    ComPtr<IDXGIResource> resource;
    HANDLE handle = nullptr;
    if (FAILED(device_->CreateTexture2D(&desc, nullptr, &next)) ||
        FAILED(next.As(&resource)) || FAILED(resource->GetSharedHandle(&handle)) ||
        !handle) return false;
    texture_ = std::move(next);
    descriptor_.struct_size = sizeof(descriptor_);
    descriptor_.handle = handle;
    descriptor_.visible_width = descriptor_.width = width;
    descriptor_.visible_height = descriptor_.height = height;
    descriptor_.format = kFlutterDesktopPixelFormatBGRA8888;
    return true;
  }

  ComPtr<ID3D11Device> device_;
  ComPtr<ID3D11DeviceContext> context_;
  ComPtr<ID3D11Texture2D> texture_;
  FlutterDesktopGpuSurfaceDescriptor descriptor_{};
};

struct Texture {
  Texture(int session, flutter::PluginRegistrarWindows* plugin)
      : frame(session),
        texture(flutter::PixelBufferTexture(
            [this](size_t, size_t) -> const FlutterDesktopPixelBuffer* {
              if (!frame.Refresh()) return nullptr;
              buffer.buffer = frame.pixels;
              buffer.width = frame.width;
              buffer.height = frame.height;
              return &buffer;
            })) {
    if (surface.Initialize(plugin)) {
      texture.emplace<flutter::GpuSurfaceTexture>(
          kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
          [this](size_t, size_t) { return surface.Upload(frame); });
    }
  }

  Frame frame;
  Surface surface;
  FlutterDesktopPixelBuffer buffer{};
  flutter::TextureVariant texture;
};

class Plugin final : public flutter::Plugin {
 public:
  explicit Plugin(flutter::PluginRegistrarWindows* registrar)
      : plugin_(registrar), registrar_(registrar->texture_registrar()),
        channel_(registrar->messenger(), "com.haishinkit/desktop_texture",
                 &flutter::StandardMethodCodec::GetInstance()) {
    channel_.SetMethodCallHandler([this](const auto& call, auto result) {
      const auto* arg = call.arguments();
      if (!arg || (!std::holds_alternative<int32_t>(*arg) &&
                   !std::holds_alternative<int64_t>(*arg))) {
        result->Error("INVALID_ARGUMENT", "Expected handle");
        return;
      }
      const auto id = arg->LongValue();
      const auto& name = call.method_name();
      int64_t value = 0;
      if (name == "register" || name == "registerHdr") {
        value = Register(static_cast<int>(id));
        if (value >= 0 && name == "registerHdr") {
          ComPtr<IDXGIAdapter> adapter;
          auto* view = plugin_->GetView();
          if (view && plugin_->GetGraphicsAdapter(&adapter) && adapter) {
            monitors_[value] = std::make_unique<haishin_kit::HdrMonitor>(
                GetAncestor(view->GetNativeWindow(), GA_ROOT), adapter.Get(), static_cast<int>(id));
          }
        }
      } else if (name == "update") {
        auto it = textures_.find(id);
        value = -1;
        if (it != textures_.end()) {
          registrar_->MarkTextureFrameAvailable(id);
          auto monitor = monitors_.find(id);
          if (monitor != monitors_.end() && !monitor->second->Present()) {
            monitors_.erase(monitor);
          }
          value = it->second->surface.failed.load() ? -1 : it->second->frame.size.load();
        }
      } else if (name == "isGpu") {
        auto it = textures_.find(id);
        value = it != textures_.end() &&
                std::holds_alternative<flutter::GpuSurfaceTexture>(it->second->texture);
      } else if (name == "unregister") {
        Remove(id);
      } else {
        result->NotImplemented();
        return;
      }
      result->Success(EncodableValue(value));
    });
  }

  ~Plugin() override {
    channel_.SetMethodCallHandler(nullptr);
    while (!textures_.empty()) Remove(textures_.begin()->first);
  }

 private:
  int64_t Register(int session) {
    const auto& api = FrameApi::Get();
    if (!api.read || !api.release) return -1;
    auto texture = std::make_shared<Texture>(session, plugin_);
    auto id = registrar_->RegisterTexture(&texture->texture);
    if (id >= 0) textures_[id] = std::move(texture);
    return id;
  }

  void Remove(int64_t id) {
    auto it = textures_.find(id);
    if (it == textures_.end()) return;
    monitors_.erase(id);
    registrar_->UnregisterTexture(id, [texture = it->second]() {});
    textures_.erase(it);
  }

  flutter::PluginRegistrarWindows* plugin_;
  flutter::TextureRegistrar* registrar_;
  flutter::MethodChannel<EncodableValue> channel_;
  std::map<int64_t, std::shared_ptr<Texture>> textures_;
  std::map<int64_t, std::unique_ptr<haishin_kit::HdrMonitor>> monitors_;
};
}  // namespace

void HaishinKitPluginRegisterWithRegistrar(FlutterDesktopPluginRegistrarRef registrar) {
  auto* plugin_registrar = flutter::PluginRegistrarManager::GetInstance()
      ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar);
  plugin_registrar->AddPlugin(std::make_unique<Plugin>(plugin_registrar));
}
