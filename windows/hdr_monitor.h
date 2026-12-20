#pragma once

#include <d3d11.h>
#include <d3dcompiler.h>
#include <dxgi1_6.h>
#include <wrl/client.h>
#include <algorithm>

#include "../native/texture_frame.h"

namespace haishin_kit {

// Flutter's texture contract cannot signal a PQ swap chain. Keep the embedded
// preview SDR, and optionally present P010 in a separate native HDR window.
// All calls, including destruction, must run on the platform thread.
class HdrMonitor {
  template <typename T> using Ptr = Microsoft::WRL::ComPtr<T>;

 public:
  HdrMonitor(HWND owner, IDXGIAdapter* adapter, int session)
      : owner_(owner), adapter_(adapter), frame_(session) {}

  ~HdrMonitor() {
    if (window_ && IsWindow(window_)) DestroyWindow(window_);
  }

  bool Present() {
    if (!frame_.Refresh(Frame::Hlg)) {
      if (!window_) return true;
      if (!IsWindowVisible(window_)) return false;
      constexpr float black[] = {0, 0, 0, 1};
      context_->ClearRenderTargetView(target_.Get(), black);
      HRESULT result = swap_->Present(0, DXGI_PRESENT_DO_NOT_WAIT);
      return SUCCEEDED(result) || result == DXGI_ERROR_WAS_STILL_DRAWING;
    }
    if (!window_ && !Initialize()) return false;
    if (!IsWindowVisible(window_)) return false;
    if (IsIconic(window_)) return true;
    if (MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST) != monitor_) return false;
    if (++checks_ % 30 == 0 && !IsHdr()) return false;
    if ((frame_.width != width_ || frame_.height != height_) && !Resize()) return false;

    const UINT stride = static_cast<UINT>(width_) * 2;
    context_->UpdateSubresource(y_.Get(), 0, nullptr, frame_.pixels, stride, 0);
    context_->UpdateSubresource(uv_.Get(), 0, nullptr,
                                frame_.pixels + stride * height_, stride, 0);
    context_->OMSetRenderTargets(1, target_.GetAddressOf(), nullptr);
    context_->Draw(3, 0);
    HRESULT result = swap_->Present(0, DXGI_PRESENT_DO_NOT_WAIT);
    return SUCCEEDED(result) || result == DXGI_ERROR_WAS_STILL_DRAWING;
  }

 private:
  bool IsHdr() {
    DXGI_OUTPUT_DESC1 info{};
    return SUCCEEDED(output_->GetDesc1(&info)) &&
           info.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020 &&
           info.BitsPerColor >= 10;
  }

  static constexpr DWORD kStyle = WS_POPUP | WS_CAPTION | WS_SYSMENU;

  bool WindowBounds(RECT& bounds) {
    MONITORINFO monitor{};
    monitor.cbSize = sizeof(monitor);
    if (!GetMonitorInfoW(monitor_, &monitor)) return false;
    auto area = monitor.rcWork;
    const double scale = (std::min)(1.0, (std::min)(
        0.9 * (area.right - area.left) / width_,
        0.9 * (area.bottom - area.top) / height_));
    RECT rect{0, 0, static_cast<LONG>(width_ * scale), static_cast<LONG>(height_ * scale)};
    if (!AdjustWindowRect(&rect, kStyle, FALSE)) return false;
    const LONG w = rect.right - rect.left, h = rect.bottom - rect.top;
    RECT origin = area;
    if (window_ && !GetWindowRect(window_, &origin)) return false;
    const LONG x = (std::max)(area.left, (std::min)(origin.left, area.right - w));
    const LONG y = (std::max)(area.top, (std::min)(origin.top, area.bottom - h));
    bounds = {x, y, x + w, y + h};
    return true;
  }

  bool Resize() {
    // A reconnect can replace the video format without replacing the session.
    // Keep the same HWND, device and shaders. DXGI requires releasing every
    // reference to the old back buffer before calling ResizeBuffers.
    width_ = frame_.width;
    height_ = frame_.height;
    RECT bounds{};
    if (!WindowBounds(bounds)) return false;
    context_->OMSetRenderTargets(0, nullptr, nullptr);
    target_.Reset();
    if (FAILED(swap_->ResizeBuffers(0, width_, height_, DXGI_FORMAT_UNKNOWN, 0)) ||
        !ConfigureBuffers()) return false;
    return SetWindowPos(window_, nullptr, bounds.left, bounds.top,
                        bounds.right - bounds.left, bounds.bottom - bounds.top,
                        SWP_NOZORDER | SWP_NOACTIVATE) != FALSE;
  }

  bool Initialize() {
    width_ = frame_.width;
    height_ = frame_.height;
    monitor_ = MonitorFromWindow(owner_, MONITOR_DEFAULTTONEAREST);
    for (UINT i = 0;; ++i) {
      Ptr<IDXGIOutput> output;
      if (FAILED(adapter_->EnumOutputs(i, &output))) return false;
      DXGI_OUTPUT_DESC info{};
      if (SUCCEEDED(output->GetDesc(&info)) && info.Monitor == monitor_) {
        if (FAILED(output.As(&output_)) || !IsHdr()) return false;
        break;
      }
    }
    if (FAILED(D3D11CreateDevice(adapter_.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                                 0, nullptr, 0, D3D11_SDK_VERSION, &device_,
                                 nullptr, &context_))) return false;
    RECT bounds{};
    if (!WindowBounds(bounds)) return false;
    window_ = CreateWindowExW(0, L"STATIC", L"HaishinKit HDR", kStyle,
                              bounds.left, bounds.top, bounds.right - bounds.left,
                              bounds.bottom - bounds.top, owner_, nullptr,
                              GetModuleHandleW(nullptr), nullptr);
    if (!window_) return false;
    Ptr<IDXGIFactory2> factory;
    Ptr<IDXGISwapChain1> chain;
    DXGI_SWAP_CHAIN_DESC1 desc{};
    desc.Width = width_;
    desc.Height = height_;
    desc.Format = DXGI_FORMAT_R10G10B10A2_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    if (FAILED(adapter_->GetParent(IID_PPV_ARGS(&factory))) ||
        FAILED(factory->CreateSwapChainForHwnd(device_.Get(), window_, &desc,
                                                nullptr, nullptr, &chain)) ||
        FAILED(chain.As(&swap_)) || !InitializeShaders() ||
        !ConfigureBuffers()) return false;
    ShowWindow(window_, SW_SHOWNOACTIVATE);
    return true;
  }

  bool InitializeShaders() {
    // Limited-range BT.2020 P010. Apply the HLG inverse OETF and reference
    // 1,000 nit OOTF (gamma 1.2), then encode absolute luminance with ST 2084.
    static constexpr char shader[] = R"(
Texture2D<uint> Y : register(t0);
Texture2D<uint2> UV : register(t1);
float4 vertex(uint id : SV_VertexID) : SV_Position {
  return float4(id == 1 ? 3 : -1, id == 2 ? -3 : 1, 0, 1);
}
float4 pixel(float4 p : SV_Position) : SV_Target {
  int2 xy = int2(p.xy);
  float y = (float(Y.Load(int3(xy,0)) >> 6) - 64.0) / 876.0;
  float2 uv = (float2(UV.Load(int3(xy/2,0)) >> 6) - 512.0) / 896.0;
  float3 v = saturate(y + float3(1.4746 * uv.y, -0.164553 * uv.x - 0.571353 * uv.y, 1.8814 * uv.x));
  float3 scene = lerp(v*v/3.0, (exp((v-0.55991073)/0.17883277)+0.28466892)/12.0, step(0.5, v));
  float3 absolute = 0.1 * scene * pow(dot(scene, float3(0.2627,0.6780,0.0593)), 0.2);
  float3 m = pow(absolute, 2610.0/16384.0);
  return float4(pow((3424.0 + 2413.0*32.0*m)/(4096.0 + 2392.0*32.0*m), 2523.0/32.0), 1);
}
)";
    Ptr<ID3DBlob> vs, ps;
    Ptr<ID3D11VertexShader> vertex;
    Ptr<ID3D11PixelShader> pixel;
    if (FAILED(D3DCompile(shader, sizeof(shader)-1, nullptr, nullptr, nullptr,
                          "vertex", "vs_5_0", 0, 0, &vs, nullptr)) ||
        FAILED(D3DCompile(shader, sizeof(shader)-1, nullptr, nullptr, nullptr,
                          "pixel", "ps_5_0", 0, 0, &ps, nullptr)) ||
        FAILED(device_->CreateVertexShader(vs->GetBufferPointer(), vs->GetBufferSize(),
                                            nullptr, &vertex)) ||
        FAILED(device_->CreatePixelShader(ps->GetBufferPointer(), ps->GetBufferSize(),
                                           nullptr, &pixel))) return false;
    context_->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    context_->VSSetShader(vertex.Get(), nullptr, 0);
    context_->PSSetShader(pixel.Get(), nullptr, 0);
    return true;
  }

  bool ConfigureBuffers() {
    constexpr auto color = DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020;
    UINT support = 0;
    Ptr<ID3D11Texture2D> back;
    if (FAILED(swap_->CheckColorSpaceSupport(color, &support)) ||
        !(support & DXGI_SWAP_CHAIN_COLOR_SPACE_SUPPORT_FLAG_PRESENT) ||
        FAILED(swap_->SetColorSpace1(color)) ||
        FAILED(swap_->GetBuffer(0, IID_PPV_ARGS(&back))) ||
        FAILED(device_->CreateRenderTargetView(back.Get(), nullptr, &target_))) return false;

    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = width_;
    desc.Height = height_;
    desc.MipLevels = desc.ArraySize = desc.SampleDesc.Count = 1;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    desc.Format = DXGI_FORMAT_R16_UINT;
    Ptr<ID3D11ShaderResourceView> y, uv;
    if (FAILED(device_->CreateTexture2D(&desc, nullptr, &y_)) ||
        FAILED(device_->CreateShaderResourceView(y_.Get(), nullptr, &y))) return false;
    desc.Width /= 2;
    desc.Height /= 2;
    desc.Format = DXGI_FORMAT_R16G16_UINT;
    if (FAILED(device_->CreateTexture2D(&desc, nullptr, &uv_)) ||
        FAILED(device_->CreateShaderResourceView(uv_.Get(), nullptr, &uv))) return false;
    D3D11_VIEWPORT viewport{0, 0, static_cast<float>(width_), static_cast<float>(height_), 0, 1};
    context_->RSSetViewports(1, &viewport);
    ID3D11ShaderResourceView* planes[] = {y.Get(), uv.Get()};
    context_->PSSetShaderResources(0, 2, planes);
    return true;
  }

  HWND owner_;
  HWND window_ = nullptr;
  HMONITOR monitor_ = nullptr;
  int width_ = 0, height_ = 0;
  unsigned checks_ = 0;
  Ptr<IDXGIAdapter> adapter_;
  Ptr<IDXGIOutput6> output_;
  Ptr<ID3D11Device> device_;
  Ptr<ID3D11DeviceContext> context_;
  Ptr<IDXGISwapChain3> swap_;
  Ptr<ID3D11Texture2D> y_, uv_;
  Ptr<ID3D11RenderTargetView> target_;
  Frame frame_;
};

}  // namespace haishin_kit
