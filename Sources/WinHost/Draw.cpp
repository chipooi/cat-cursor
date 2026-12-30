// Drawing: Direct3D 11 for the cat, Direct2D for hearts, bubbles and yarn, DirectComposition for the window.
#include "Common.h"
#include <d3d11.h>
#include <dxgi1_3.h>
#include <d3dcompiler.h>
#include <dcomp.h>
#include <d2d1.h>
#include <d2d1helper.h>
#include <dwrite.h>
#include <wincodec.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <initializer_list>
#include <vector>

static Com<ID3D11Device> device;
static Com<ID3D11DeviceContext> context;
static Com<IDCompositionDevice> composer;
static Com<IDCompositionTarget> target;
static Com<IDCompositionVisual> visual;
static Com<IDXGISwapChain1> chain;
static Com<ID2D1Factory> painter;
static Com<IDWriteFactory> writer;
static Com<ID3D11ComputeShader> shaders[3];
static Com<ID3D11Buffer> sceneBuffer, decoBuffer;
static std::vector<uint8_t> lastScene, code[3];
static uint64_t codeOf;
static int side, tile, chainSide;
static std::string card;
static bool software;

struct Picture {
    Com<ID3D11Texture2D> texture;
    Com<ID3D11ShaderResourceView> read;
    Com<ID3D11UnorderedAccessView> write;
    void drop() { read.drop(); write.drop(); texture.drop(); }
    bool make(int size, DXGI_FORMAT format, UINT bind) {
        drop();
        D3D11_TEXTURE2D_DESC d = {};
        d.Width = d.Height = static_cast<UINT>(size);
        d.MipLevels = d.ArraySize = 1;
        d.Format = format;
        d.SampleDesc.Count = 1;
        d.BindFlags = bind;
        HRESULT hr = device->CreateTexture2D(&d, nullptr, texture.fill());
        if (SUCCEEDED(hr) && (bind & D3D11_BIND_SHADER_RESOURCE)) hr = device->CreateShaderResourceView(texture.p, nullptr, read.fill());
        if (SUCCEEDED(hr) && (bind & D3D11_BIND_UNORDERED_ACCESS)) hr = device->CreateUnorderedAccessView(texture.p, nullptr, write.fill());
        return SUCCEEDED(hr) || fail("texture", hr);
    }
};
static Picture colour, depth, inked, blended, slate;
static Com<ID2D1RenderTarget> pen;
static Com<ID2D1SolidColorBrush> brush;

static bool gone(HRESULT hr) { return hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET || hr == D2DERR_RECREATE_TARGET; }

void gpu_stop() {
    if (context) { context->ClearState(); context->Flush(); }
    brush.drop();
    pen.drop();
    for (Picture *p : {&colour, &depth, &inked, &blended, &slate}) p->drop();
    for (auto &s : shaders) s.drop();
    sceneBuffer.drop();
    decoBuffer.drop();
    visual.drop();
    target.drop();
    composer.drop();
    chain.drop();
    painter.drop();
    context.drop();
    device.drop();
    lastScene.clear();
    side = tile = chainSide = 0;
}

bool gpu_start() {
    static const D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0};
    HRESULT hr = E_FAIL;
    // the processor can draw too, if there is no fitting card
    for (D3D_DRIVER_TYPE type : {D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP}) {
        hr = D3D11CreateDevice(nullptr, type, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, levels, 2, D3D11_SDK_VERSION, device.fill(), nullptr, context.fill());
        if (SUCCEEDED(hr)) break;
    }
    if (FAILED(hr)) return fail("Direct3D 11", hr);
    Com<IDXGIDevice1> dxgi;
    if (FAILED(hr = device->QueryInterface(IID_PPV_ARGS(dxgi.fill())))) return fail("DXGI", hr);
    dxgi->SetMaximumFrameLatency(1);
    Com<IDXGIAdapter> adapter;
    if (SUCCEEDED(dxgi->GetAdapter(adapter.fill()))) {
        DXGI_ADAPTER_DESC d = {};
        adapter->GetDesc(&d);
        char name[256] = "";
        WideCharToMultiByte(CP_UTF8, 0, d.Description, -1, name, sizeof name, nullptr, nullptr);
        card = name;
        software = d.VendorId == 0x1414 && d.DeviceId == 0x8c;      // Microsoft Basic Render Driver
    }
    Com<IDXGIFactory2> factory;
    if (FAILED(hr = adapter->GetParent(IID_PPV_ARGS(factory.fill())))) return fail("DXGI factory", hr);
    DXGI_SWAP_CHAIN_DESC1 d = {};
    chainSide = 64;
    d.Width = d.Height = 64;
    d.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    d.SampleDesc.Count = 1;
    d.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    d.BufferCount = 2;
    d.Scaling = DXGI_SCALING_STRETCH;
    d.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
    d.AlphaMode = DXGI_ALPHA_MODE_PREMULTIPLIED;
    if (FAILED(hr = factory->CreateSwapChainForComposition(device.p, &d, nullptr, chain.fill()))) return fail("swap chain", hr);
    if (FAILED(hr = DCompositionCreateDevice(dxgi.p, IID_PPV_ARGS(composer.fill())))) return fail("DirectComposition", hr);
    if (FAILED(hr = composer->CreateTargetForHwnd(pane, TRUE, target.fill())) || FAILED(hr = composer->CreateVisual(visual.fill())) ||
        FAILED(hr = visual->SetContent(chain.p)) || FAILED(hr = target->SetRoot(visual.p)) || FAILED(hr = composer->Commit())) return fail("composition", hr);
    if (FAILED(hr = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, painter.fill()))) return fail("Direct2D", hr);
    if (!writer && FAILED(hr = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory), reinterpret_cast<IUnknown **>(writer.fill())))) return fail("DirectWrite", hr);
    return true;
}
const char *host_card(void) { return card.c_str(); }
int host_drawn_by_processor(void) { return software; }

// ---- shaders ----

static bool makeShaders() {
    for (int i = 0; i < 3; i++) {
        HRESULT hr = device->CreateComputeShader(code[i].data(), code[i].size(), nullptr, shaders[i].fill());
        if (FAILED(hr)) return fail("shader", hr);
    }
    return true;
}
static bool readCode(const wchar_t *file, uint64_t hash) {
    FILE *f = _wfopen(file, L"rb");
    if (!f) return false;
    uint64_t head[2] = {};
    bool ok = fread(head, 8, 2, f) == 2 && head[0] == 0x31454d5254414355ull && head[1] == hash;
    for (int i = 0; ok && i < 3; i++) {
        uint32_t size = 0;
        ok = fread(&size, 4, 1, f) == 1 && size > 0 && size < 4000000;
        if (!ok) break;
        code[i].resize(size);
        ok = fread(code[i].data(), 1, size, f) == size;
    }
    fclose(f);
    return ok;
}
int host_shaders(const char *hlsl, const uint16_t *file) {
    size_t length = strlen(hlsl);
    uint64_t hash = 14695981039346656037ull;
    for (size_t i = 0; i < length; i++) hash = (hash ^ static_cast<uint8_t>(hlsl[i])) * 1099511628211ull;
    codeOf = hash;
    if (file && readCode(wide(file), hash) && makeShaders()) { host_log("ready-made shaders"); return 0; }
    static const char *const names[3] = {"trace", "ink", "blend"};
    for (int i = 0; i < 3; i++) {
        Com<ID3DBlob> out, notes;
        double before = host_now();
        HRESULT hr = D3DCompile(hlsl, length, "cat", nullptr, nullptr, names[i], "cs_5_0", D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, out.fill(), notes.fill());
        if (notes) host_log(static_cast<const char *>(notes->GetBufferPointer()));
        if (FAILED(hr)) {
            fail(names[i], hr);
            if (notes) host_log(static_cast<const char *>(notes->GetBufferPointer()));
            return 1;
        }
        const uint8_t *p = static_cast<const uint8_t *>(out->GetBufferPointer());
        code[i].assign(p, p + out->GetBufferSize());
        char line[100];
        snprintf(line, sizeof line, "compiled %s in %.2f s, %zu bytes", names[i], host_now() - before, code[i].size());
        host_log(line);
    }
    return makeShaders() ? 0 : 1;
}
int host_save_shaders(const uint16_t *file) {
    FILE *f = _wfopen(wide(file), L"wb");
    if (!f) return 1;
    uint64_t head[2] = {0x31454d5254414355ull, codeOf};
    bool ok = fwrite(head, 8, 2, f) == 2;
    for (auto &c : code) {
        uint32_t size = static_cast<uint32_t>(c.size());
        ok = ok && fwrite(&size, 4, 1, f) == 1 && fwrite(c.data(), 1, size, f) == size;
    }
    return fclose(f) == 0 && ok ? 0 : 1;
}
int host_reset(void) {
    gpu_stop();
    return gpu_start() && makeShaders() ? 0 : 1;
}

// ---- the cat ----

int host_resize(int newSide, int newTile) {
    const UINT both = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS;
    if (newTile != tile) {
        tile = 0;
        if (!colour.make(newTile, DXGI_FORMAT_R8G8B8A8_UNORM, both) || !depth.make(newTile, DXGI_FORMAT_R16G16_FLOAT, both) || !inked.make(newTile, DXGI_FORMAT_R8G8B8A8_UNORM, both)) return 1;
        tile = newTile;
    }
    if (newSide != side) {
        side = 0;
        brush.drop();
        pen.drop();
        if (!blended.make(newSide, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_UNORDERED_ACCESS) ||
            !slate.make(newSide, DXGI_FORMAT_B8G8R8A8_UNORM, D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET)) return 1;
        side = newSide;
    }
    lastScene.clear();
    return 0;
}

static bool fillBuffer(Com<ID3D11Buffer> &b, const void *data, int bytes) {
    if (!b) {
        D3D11_BUFFER_DESC d = {};
        d.ByteWidth = static_cast<UINT>(bytes);
        d.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
        HRESULT hr = device->CreateBuffer(&d, nullptr, b.fill());
        if (FAILED(hr)) return fail("buffer", hr);
    }
    context->UpdateSubresource(b.p, 0, nullptr, data, 0, 0);
    return true;
}
/// Runs one step. Pictures are read at t0… and written at u0… in the order of the shader.
static void run(int shader, std::initializer_list<ID3D11ShaderResourceView *> read, UINT firstRead, std::initializer_list<ID3D11UnorderedAccessView *> write, UINT firstWrite, int width, int height) {
    ID3D11UnorderedAccessView *noWrite[4] = {};
    ID3D11ShaderResourceView *noRead[4] = {};
    context->CSSetUnorderedAccessViews(0, 4, noWrite, nullptr);
    context->CSSetShaderResources(0, 4, noRead);
    context->CSSetShader(shaders[shader].p, nullptr, 0);
    if (read.size()) context->CSSetShaderResources(firstRead, static_cast<UINT>(read.size()), read.begin());
    context->CSSetUnorderedAccessViews(firstWrite, static_cast<UINT>(write.size()), write.begin(), nullptr);
    context->Dispatch(static_cast<UINT>(width + 7) / 8, static_cast<UINT>(height + 7) / 8, 1);
}

int host_render(const void *scene, int sceneBytes, const void *deco, int decoBytes, int width, int height, int useSlate) {
    if (!side || !tile) return 1;
    if (!fillBuffer(sceneBuffer, scene, sceneBytes) || !fillBuffer(decoBuffer, deco, decoBytes)) return 1;
    ID3D11Buffer *buffers[2] = {sceneBuffer.p, decoBuffer.p};
    context->CSSetConstantBuffers(0, 2, buffers);
    // when only the decorations change, the cat of the last picture is still right
    const uint8_t *bytes = static_cast<const uint8_t *>(scene);
    size_t size = static_cast<size_t>(sceneBytes);
    if (lastScene.size() != size || memcmp(lastScene.data(), bytes, size) != 0) {
        lastScene.assign(bytes, bytes + size);
        run(0, {}, 0, {colour.write.p, depth.write.p}, 0, width, height);
        run(1, {colour.read.p, depth.read.p}, 0, {inked.write.p}, 2, width, height);
    }
    run(2, {inked.read.p, useSlate ? slate.read.p : nullptr}, 2, {blended.write.p}, 3, side, side);
    ID3D11UnorderedAccessView *noWrite[4] = {};
    ID3D11ShaderResourceView *noRead[4] = {};
    context->CSSetUnorderedAccessViews(0, 4, noWrite, nullptr);
    context->CSSetShaderResources(0, 4, noRead);
    HRESULT hr = device->GetDeviceRemovedReason();
    if (FAILED(hr)) { fail("card gone", hr); return 1; }
    return 0;
}

int host_present(void) {
    HRESULT hr = S_OK;
    if (chainSide != side) {
        SetWindowPos(pane, nullptr, 0, 0, side, side, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOREDRAW);
        if (FAILED(hr = chain->ResizeBuffers(0, static_cast<UINT>(side), static_cast<UINT>(side), DXGI_FORMAT_UNKNOWN, 0))) { fail("resize", hr); return 1; }
        chainSide = side;
    }
    Com<ID3D11Texture2D> back;
    if (FAILED(hr = chain->GetBuffer(0, IID_PPV_ARGS(back.fill())))) { fail("back buffer", hr); return 1; }
    context->CopyResource(back.p, blended.texture.p);
    hr = chain->Present(0, 0);
    if (FAILED(hr)) { fail("present", hr); return 1; }
    return 0;
}

int host_read_back(uint8_t *rgba) {
    D3D11_TEXTURE2D_DESC d = {};
    blended.texture->GetDesc(&d);
    d.Usage = D3D11_USAGE_STAGING;
    d.BindFlags = 0;
    d.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    Com<ID3D11Texture2D> copy;
    HRESULT hr = device->CreateTexture2D(&d, nullptr, copy.fill());
    if (FAILED(hr)) { fail("copy", hr); return 1; }
    context->CopyResource(copy.p, blended.texture.p);
    D3D11_MAPPED_SUBRESOURCE m = {};
    if (FAILED(hr = context->Map(copy.p, 0, D3D11_MAP_READ, 0, &m))) { fail("map", hr); return 1; }
    for (int y = 0; y < side; y++) memcpy(rgba + y * side * 4, static_cast<const uint8_t *>(m.pData) + static_cast<size_t>(y) * m.RowPitch, static_cast<size_t>(side) * 4);
    context->Unmap(copy.p, 0);
    return 0;
}

void host_finish(void) {
    D3D11_QUERY_DESC d = {D3D11_QUERY_EVENT, 0};
    Com<ID3D11Query> q;
    if (FAILED(device->CreateQuery(&d, q.fill()))) return;
    context->End(q.p);
    context->Flush();
    BOOL done = FALSE;
    while (context->GetData(q.p, &done, sizeof done, 0) == S_FALSE) SwitchToThread();
}

// ---- hearts, bubbles, yarn ----

static D2D1_MATRIX_3X2_F matrix(const HostMatrix *m) { return D2D1::Matrix3x2F(m->m[0], m->m[1], m->m[2], m->m[3], m->m[4], m->m[5]); }
static D2D1_COLOR_F tint(const HostColour *c) { return D2D1::ColorF(c->r, c->g, c->b, c->a); }

int host_slate_begin(int) {
    if (!pen) {
        Com<IDXGISurface> surface;
        HRESULT hr = slate.texture->QueryInterface(IID_PPV_ARGS(surface.fill()));
        D2D1_RENDER_TARGET_PROPERTIES p = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_DEFAULT, D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), 96, 96);
        if (SUCCEEDED(hr)) hr = painter->CreateDxgiSurfaceRenderTarget(surface.p, p, pen.fill());
        if (SUCCEEDED(hr)) hr = pen->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0, 1), brush.fill());
        if (FAILED(hr)) { fail("slate", hr); pen.drop(); return 1; }
        pen->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    }
    pen->BeginDraw();
    pen->SetTransform(D2D1::Matrix3x2F::Identity());
    pen->Clear(D2D1::ColorF(0, 0, 0, 0));
    return 0;
}
void host_slate_end(void) {
    if (!pen) return;
    HRESULT hr = pen->EndDraw();
    if (FAILED(hr)) { fail("effects", hr); if (gone(hr)) { brush.drop(); pen.drop(); } }
}

static bool shape(const float *run, int count, Com<ID2D1PathGeometry> &out) {
    Com<ID2D1GeometrySink> sink;
    if (FAILED(painter->CreatePathGeometry(out.fill())) || FAILED(out->Open(sink.fill()))) return false;
    sink->SetFillMode(D2D1_FILL_MODE_WINDING);
    bool open = false;
    for (int i = 0; i < count;) {
        const float *p = run + i + 1;
        switch (static_cast<int>(run[i])) {
        case 0:
            if (open) sink->EndFigure(D2D1_FIGURE_END_OPEN);
            sink->BeginFigure(D2D1::Point2F(p[0], p[1]), D2D1_FIGURE_BEGIN_FILLED);
            open = true;
            i += 3;
            break;
        case 1: sink->AddLine(D2D1::Point2F(p[0], p[1])); i += 3; break;
        case 2: sink->AddQuadraticBezier(D2D1::QuadraticBezierSegment(D2D1::Point2F(p[0], p[1]), D2D1::Point2F(p[2], p[3]))); i += 5; break;
        case 3: sink->AddBezier(D2D1::BezierSegment(D2D1::Point2F(p[0], p[1]), D2D1::Point2F(p[2], p[3]), D2D1::Point2F(p[4], p[5]))); i += 7; break;
        default:
            if (open) sink->EndFigure(D2D1_FIGURE_END_CLOSED);
            open = false;
            i += 1;
        }
    }
    if (open) sink->EndFigure(D2D1_FIGURE_END_OPEN);
    return SUCCEEDED(sink->Close());
}
void host_fill(const float *path, int count, const HostMatrix *m, const HostColour *c) {
    Com<ID2D1PathGeometry> g;
    if (!pen || !shape(path, count, g)) return;
    pen->SetTransform(matrix(m));
    brush->SetColor(tint(c));
    pen->FillGeometry(g.p, brush.p);
}
void host_stroke(const float *path, int count, const HostMatrix *m, const HostColour *c, float width, int round) {
    static Com<ID2D1StrokeStyle> style;
    static ID2D1Factory *styleOf;
    if (!style || styleOf != painter.p) {
        styleOf = painter.p;
        painter->CreateStrokeStyle(D2D1::StrokeStyleProperties(D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_LINE_JOIN_ROUND), nullptr, 0, style.fill());
    }
    Com<ID2D1PathGeometry> g;
    if (!pen || !shape(path, count, g)) return;
    pen->SetTransform(matrix(m));
    brush->SetColor(tint(c));
    pen->DrawGeometry(g.p, brush.p, width, round ? style.p : nullptr);
}
void host_clip(const float *path, int count, const HostMatrix *m) {
    if (!pen) return;
    Com<ID2D1PathGeometry> g;
    shape(path, count, g);
    pen->SetTransform(D2D1::Matrix3x2F::Identity());
    pen->PushLayer(D2D1::LayerParameters(D2D1::InfiniteRect(), g.p, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE, matrix(m)), nullptr);
}
void host_unclip(void) { if (pen) pen->PopLayer(); }

void host_glow(float x, float y, float radius, float blur, const HostMatrix *m, const HostColour *c) {
    if (!pen) return;
    float outer = radius + blur;
    D2D1_GRADIENT_STOP stops[4];
    // the profile of a blurred edge, in three pieces
    const float at[4] = {std::max(0.0f, (radius - blur) / outer), (radius - blur * 0.33f) / outer, (radius + blur * 0.33f) / outer, 1}, share[4] = {1, 0.74f, 0.26f, 0};
    for (int i = 0; i < 4; i++) { stops[i].position = at[i]; stops[i].color = D2D1::ColorF(c->r, c->g, c->b, c->a * share[i]); }
    Com<ID2D1GradientStopCollection> all;
    Com<ID2D1RadialGradientBrush> soft;
    if (FAILED(pen->CreateGradientStopCollection(stops, 4, all.fill()))) return;
    if (FAILED(pen->CreateRadialGradientBrush(D2D1::RadialGradientBrushProperties(D2D1::Point2F(x, y), D2D1::Point2F(0, 0), outer, outer), all.p, soft.fill()))) return;
    pen->SetTransform(matrix(m));
    pen->FillEllipse(D2D1::Ellipse(D2D1::Point2F(x, y), outer, outer), soft.p);
}

void host_text(const uint16_t *text, float size, const HostMatrix *m, const HostColour *c, float outline, const HostColour *paper, float alpha) {
    if (!pen) return;
    Com<IDWriteTextFormat> format;
    Com<IDWriteTextLayout> layout;
    if (FAILED(writer->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_BLACK, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, L"zh-CN", format.fill()))) return;
    format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    if (FAILED(writer->CreateTextLayout(wide(text), static_cast<UINT32>(wcslen(wide(text))), format.p, 1000, 1000, layout.fill()))) return;
    DWRITE_TEXT_METRICS box = {};
    layout->GetMetrics(&box);
    DWRITE_LINE_METRICS line = {};
    UINT32 lines = 0;
    layout->GetLineMetrics(&line, 1, &lines);
    // our y points up, letters are laid out downwards
    pen->SetTransform(D2D1::Matrix3x2F(1, 0, 0, -1, 0, 0) * matrix(m));
    if (alpha < 1) pen->PushLayer(D2D1::LayerParameters(D2D1::InfiniteRect(), nullptr, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE, D2D1::IdentityMatrix(), alpha), nullptr);
    float x = -box.left - box.width / 2, y = size * 0.36f - line.baseline;
    if (outline > 0) {
        brush->SetColor(tint(paper));
        for (int i = 0; i < 16; i++) {
            float a = static_cast<float>(i) * 0.3926991f;
            pen->DrawTextLayout(D2D1::Point2F(x + cosf(a) * outline, y + sinf(a) * outline), layout.p, brush.p);
        }
    }
    brush->SetColor(tint(c));
    pen->DrawTextLayout(D2D1::Point2F(x, y), layout.p, brush.p);
    if (alpha < 1) pen->PopLayer();
}

// ---- pictures on disk, for the tools ----

int host_save_png(const uint16_t *file, const uint8_t *rgba, int width, int height) {
    Com<IWICImagingFactory> factory;
    Com<IWICStream> stream;
    Com<IWICBitmapEncoder> encoder;
    Com<IWICBitmapFrameEncode> frame;
    std::vector<uint8_t> bgra(static_cast<size_t>(width) * static_cast<size_t>(height) * 4);
    for (size_t i = 0; i < bgra.size(); i += 4) { bgra[i] = rgba[i + 2]; bgra[i + 1] = rgba[i + 1]; bgra[i + 2] = rgba[i]; bgra[i + 3] = rgba[i + 3]; }
    WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
    HRESULT hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(factory.fill()));
    if (SUCCEEDED(hr)) hr = factory->CreateStream(stream.fill());
    if (SUCCEEDED(hr)) hr = stream->InitializeFromFilename(wide(file), GENERIC_WRITE);
    if (SUCCEEDED(hr)) hr = factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, encoder.fill());
    if (SUCCEEDED(hr)) hr = encoder->Initialize(stream.p, WICBitmapEncoderNoCache);
    if (SUCCEEDED(hr)) hr = encoder->CreateNewFrame(frame.fill(), nullptr);
    if (SUCCEEDED(hr)) hr = frame->Initialize(nullptr);
    if (SUCCEEDED(hr)) hr = frame->SetSize(static_cast<UINT>(width), static_cast<UINT>(height));
    if (SUCCEEDED(hr)) hr = frame->SetPixelFormat(&format);
    if (SUCCEEDED(hr)) hr = frame->WritePixels(static_cast<UINT>(height), static_cast<UINT>(width * 4), static_cast<UINT>(bgra.size()), bgra.data());
    if (SUCCEEDED(hr)) hr = frame->Commit();
    if (SUCCEEDED(hr)) hr = encoder->Commit();
    if (FAILED(hr)) { fail("PNG", hr); return 1; }
    return 0;
}
