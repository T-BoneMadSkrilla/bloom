// Bloom's Mac front end to Azahar: pk_n3ds_jni.cpp's run loop, input devices and requests, with a CAMetalLayer for a
// window (Vulkan through MoltenVK) instead of Android surfaces. See pk_n3ds_mac.h.
#include "pk_n3ds_mac.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "audio_core/sink_details.h"
#include "common/file_util.h"
#include "common/logging/backend.h"
#include "common/logging/filter.h"
#include "common/logging/log.h"
#include "common/settings.h"
#include "core/core.h"
#include "core/frontend/applets/default_applets.h"
#include "core/frontend/emu_window.h"
#include "core/frontend/input.h"
#include "core/hle/service/service.h"
#include "core/loader/loader.h"
#include "core/perf_stats.h"
#include "video_core/gpu.h"
#include "video_core/renderer_base.h"

namespace Vulkan {
bool DeviceLost() noexcept;
void ClearDeviceLost() noexcept;
} // namespace Vulkan

#define PKLOG(...) (std::fprintf(stderr, "bloom/n3ds: " __VA_ARGS__), std::fputc('\n', stderr))

namespace {

// The layer the player hands over; Vulkan presents from the game thread, so there's no context to make current.
class PkWindow final : public Frontend::EmuWindow {
public:
    PkWindow(void* layer, int w, int h) : EmuWindow(false) {
        window_info.type = Frontend::WindowSystemType::MacOS;
        Resize(layer, w, h);
    }
    // True when it changed (the renderer then rebuilds its swapchain).
    bool Resize(void* layer, int w, int h) {
        w = std::max(w, 1), h = std::max(h, 1);
        if (layer == window_info.render_surface && w == width && h == height) return false;
        window_info.render_surface = layer;
        width = w, height = h;
        UpdateCurrentFramebufferLayout(w, h, false);
        return true;
    }
    void PollEvents() override {}

private:
    int width = 0, height = 0;
};

std::mutex layerMutex;
void* layer = nullptr;
int layerW = 0, layerH = 0;
std::unique_ptr<PkWindow> window; // live while a game runs

std::atomic<uint32_t> buttonBits{0};
std::atomic<float> stickX{0}, stickY{0};

class PkButton final : public Input::ButtonDevice {
public:
    explicit PkButton(int bit) : bit(bit) {}
    bool GetStatus() const override {
        return (buttonBits.load(std::memory_order_relaxed) >> bit) & 1;
    }

private:
    int bit;
};

class PkButtonFactory final : public Input::Factory<Input::ButtonDevice> {
public:
    std::unique_ptr<Input::ButtonDevice> Create(const Common::ParamPackage& params) override {
        return std::make_unique<PkButton>(params.Get("code", 0));
    }
};

class PkStick final : public Input::AnalogDevice {
public:
    std::tuple<float, float> GetStatus() const override {
        return {stickX.load(std::memory_order_relaxed), stickY.load(std::memory_order_relaxed)};
    }
};

class PkStickFactory final : public Input::Factory<Input::AnalogDevice> {
public:
    std::unique_ptr<Input::AnalogDevice> Create(const Common::ParamPackage&) override {
        return std::make_unique<PkStick>();
    }
};

std::mutex runMutex;
std::atomic<bool> stopRun{false};
std::atomic<bool> paused{false};
std::atomic<bool> booting{false};
std::mutex pauseMutex;
std::condition_variable pauseCv;

std::mutex requestMutex;
std::string saveStateRequest, loadStateRequest;
std::condition_variable requestDone;
bool requestOk = false;
bool requestPending = false;
bool initialized = false;

// A state can't hold the game's async work: wait for it, at most ~2 s of run loop passes.
constexpr int ASYNC_WAITS = 120;
int asyncWaits = 0;

void runRequests(Core::System& system) {
    std::unique_lock lock(requestMutex);
    if (!requestPending) return;
    bool ok = false;
    if (system.KernelRunning() && system.Kernel().AreAsyncOperationsPending()) {
        if (!paused && ++asyncWaits < ASYNC_WAITS) return;
        PKLOG("state request skipped: the game's async work is still running");
    } else try {
        if (!saveStateRequest.empty()) {
            const std::vector<u8> buffer = system.SaveStateBuffer();
            if (FILE* f = std::fopen((saveStateRequest + ".tmp").c_str(), "wb")) {
                ok = std::fwrite(buffer.data(), 1, buffer.size(), f) == buffer.size();
                ok = (std::fclose(f) == 0) && ok;
                ok = ok && std::rename((saveStateRequest + ".tmp").c_str(), saveStateRequest.c_str()) == 0;
            }
        } else if (!loadStateRequest.empty()) {
            std::vector<u8> buffer;
            if (FILE* f = std::fopen(loadStateRequest.c_str(), "rb")) {
                std::fseek(f, 0, SEEK_END);
                buffer.resize(std::ftell(f));
                std::fseek(f, 0, SEEK_SET);
                ok = std::fread(buffer.data(), 1, buffer.size(), f) == buffer.size();
                std::fclose(f);
            }
            ok = ok && system.LoadStateBuffer(std::move(buffer));
        }
    } catch (const std::exception& e) {
        PKLOG("state request failed: %s", e.what());
        ok = false;
    }
    asyncWaits = 0;
    saveStateRequest.clear(), loadStateRequest.clear();
    requestOk = ok, requestPending = false;
    requestDone.notify_all();
}

bool request(bool save, const std::string& path) {
    std::unique_lock lock(requestMutex);
    if (!Core::System::GetInstance().IsPoweredOn() || Vulkan::DeviceLost()) return false;
    (save ? saveStateRequest : loadStateRequest) = path;
    requestPending = true;
    pauseCv.notify_all();
    requestDone.wait(lock, [] { return !requestPending || stopRun; });
    return !requestPending && requestOk;
}

} // namespace

extern "C" {

bool pkn3_init(const char* userDir) {
    if (initialized) return true;
    std::string dir = userDir ? userDir : "";
    if (!dir.empty() && dir.back() != '/') dir += '/';
    FileUtil::SetUserPath(dir);
    Common::Log::Initialize();
    Common::Log::Start();
    Common::Log::Filter filter;
    filter.ParseFilterString("*:Warning");
    Common::Log::SetGlobalFilter(filter);

    Settings::values.graphics_api = Settings::GraphicsAPI::Vulkan;
    Settings::values.use_cpu_jit = true;
    Settings::values.is_new_3ds = true;
    Settings::values.use_disk_shader_cache = true;
    Settings::values.async_shader_compilation = true;
    Settings::values.frame_limit = 100;
    Settings::values.resolution_factor = 0; // the window's size
    Settings::values.output_type = AudioCore::SinkType::Auto;
    for (int i = 0; i < Settings::NativeButton::NumButtons; i++)
        Settings::values.current_input_profile.buttons[i] = "engine:pk,code:" + std::to_string(i);
    Settings::values.current_input_profile.analogs[Settings::NativeAnalog::CirclePad] = "engine:pk";
    Settings::values.current_input_profile.touch_device = "engine:emu_window";
    for (const auto& module : Service::service_module_map) Settings::values.lle_modules[module.name] = false;
    Input::RegisterFactory<Input::ButtonDevice>("pk", std::make_shared<PkButtonFactory>());
    Input::RegisterFactory<Input::AnalogDevice>("pk", std::make_shared<PkStickFactory>());
    initialized = true;
    PKLOG("init: user dir %s", dir.c_str());
    return true;
}

bool pkn3_probe(const char* path, char* out, int outSize) {
    std::unique_ptr<Loader::AppLoader> loader = Loader::GetLoader(path);
    if (!loader) return false;
    u64 programId = 0;
    const Loader::ResultStatus status = loader->ReadProgramId(programId);
    std::string title;
    if (status == Loader::ResultStatus::Success) loader->ReadTitle(title);
    char id[17] = "";
    if (status == Loader::ResultStatus::Success) std::snprintf(id, sizeof id, "%016llx", (unsigned long long)programId);
    std::snprintf(out, outSize, "%d\t%s\t%s", static_cast<int>(status), id, title.c_str());
    return true;
}

void pkn3_set_layer(void* metalLayer, int width, int height) {
    std::scoped_lock lock(layerMutex);
    layer = metalLayer, layerW = width, layerH = height;
    if (window && layer && window->Resize(layer, width, height)) {
        auto& system = Core::System::GetInstance();
        if (system.IsPoweredOn()) system.GPU().Renderer().NotifySurfaceChanged(false);
    }
}

int pkn3_run(const char* cpath, int layout) {
    std::scoped_lock runLock(runMutex);
    const std::string path = cpath;
    auto& system = Core::System::GetInstance();
    stopRun = false;
    paused = false;
    Vulkan::ClearDeviceLost();
    booting = true;
    std::unique_lock layerLock(layerMutex);
    if (!layer) {
        booting = false;
        PKLOG("no layer to draw on: not started");
        return static_cast<int>(Core::System::ResultStatus::ErrorNotInitialized);
    }
    static const Settings::LayoutOption layouts[] = {Settings::LayoutOption::Default,
                                                     Settings::LayoutOption::LargeScreen,
                                                     Settings::LayoutOption::SideScreen};
    Settings::values.layout_option = layouts[std::clamp(layout, 0, 2)];
    Settings::values.swap_screen = false;
    window = std::make_unique<PkWindow>(layer, layerW, layerH);
    FileUtil::SetCurrentRomPath(path);
    Frontend::RegisterDefaultApplets(system);
    system.ApplySettings();
    const auto status = system.Load(*window, path, nullptr);
    if (status != Core::System::ResultStatus::Success) {
        PKLOG("load failed: %d %s", static_cast<int>(status), system.GetStatusDetails().c_str());
        window.reset();
        booting = false;
        return static_cast<int>(status);
    }
    booting = false;
    layerLock.unlock();
    u64 programId = 0;
    system.GetAppLoader().ReadProgramId(programId);
    system.GPU().ApplyPerProgramSettings(programId);
    std::atomic_bool stopLoading{false};
    system.GPU().Renderer().Rasterizer()->LoadDefaultDiskResources(stopLoading, nullptr);
    system.RegisterCoreLoopThreadId();
    PKLOG("running %016llx", static_cast<unsigned long long>(programId));

    int result = 0;
    auto lastPerf = std::chrono::steady_clock::now();
    while (!stopRun) {
        if (Vulkan::DeviceLost()) {
            PKLOG("the GPU lost the device: the game stops");
            result = 100;
            break;
        }
        runRequests(system);
        if (paused) {
            std::unique_lock lock(pauseMutex);
            pauseCv.wait_for(lock, std::chrono::milliseconds(50), [] {
                std::scoped_lock r(requestMutex);
                return !paused || stopRun || requestPending;
            });
            continue;
        }
        const auto r = system.RunLoop();
        if (const auto now = std::chrono::steady_clock::now(); now - lastPerf > std::chrono::seconds(5)) {
            lastPerf = now;
            const auto stats = system.GetAndResetPerfStats();
            PKLOG("perf: game %.1f fps, speed %.0f%%, frame: gpu %.1f ms swap %.1f ms", stats.game_fps,
                  stats.emulation_speed * 100, stats.time_gpu * 1000, stats.time_swap * 1000);
        }
        if (r == Core::System::ResultStatus::Success) continue;
        if (r == Core::System::ResultStatus::ShutdownRequested) break;
        PKLOG("run loop: %d %s", static_cast<int>(r), system.GetStatusDetails().c_str());
        result = static_cast<int>(r);
        break;
    }
    {
        std::scoped_lock lock(requestMutex);
        requestPending = false;
        requestDone.notify_all();
    }
    system.Shutdown();
    std::scoped_lock lock(layerMutex);
    window.reset();
    PKLOG("stopped");
    return result;
}

void pkn3_stop(void) {
    stopRun = true;
    pauseCv.notify_all();
    requestDone.notify_all();
}

void pkn3_set_paused(bool p) {
    paused = p;
    pauseCv.notify_all();
}

void pkn3_set_buttons(uint32_t bits) {
    buttonBits = bits;
}

void pkn3_set_stick(float x, float y) {
    stickX = std::clamp(x, -1.f, 1.f);
    stickY = std::clamp(y, -1.f, 1.f);
}

void pkn3_touch(int x, int y, int action) {
    if (booting) return;
    std::scoped_lock lock(layerMutex);
    if (!window) return;
    const unsigned ux = static_cast<unsigned>(std::max(x, 0)), uy = static_cast<unsigned>(std::max(y, 0));
    if (action == 0) window->TouchPressed(ux, uy);
    else if (action == 1) window->TouchMoved(ux, uy);
    else window->TouchReleased();
}

bool pkn3_save_state(const char* path) {
    return request(true, path);
}

bool pkn3_load_state(const char* path) {
    return request(false, path);
}

void pkn3_set_speed(int percent) {
    Settings::values.frame_limit = static_cast<double>(std::max(percent, 0));
}

double pkn3_game_fps(void) {
    auto& system = Core::System::GetInstance();
    if (!system.IsPoweredOn() || !system.perf_stats) return 0;
    return system.perf_stats->GetLastStats().game_fps;
}

} // extern "C"
