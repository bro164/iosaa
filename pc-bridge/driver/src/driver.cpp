// Quest VR bridge — драйвер SteamVR: виртуальный HMD (3DoF с iPhone) + 2 контроллера "Vive" (руки).
// Данные приходят от server.py по UDP на 127.0.0.1:<udpPort> (пакет QVD2, 118 байт).
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>

#include <openvr_driver.h>

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>

using namespace vr;

#pragma pack(push, 1)
struct HandPkt {
    uint8_t flags;      // 1 = tracked, 2 = trigger, 4 = grip
    float pos[3];
    float rot[4];       // x y z w
    float trigger;
    float grip;
};
struct DrvPkt {
    char magic[4];      // "QVD2"
    uint32_t seq;
    float pos[3];
    float rot[4];       // x y z w
    float move[2];      // «ходьба»: x, y (-1..1) → трекпад левого контроллера
    HandPkt hands[2];   // 0 = левая, 1 = правая
};
#pragma pack(pop)
static_assert(sizeof(HandPkt) == 37, "HandPkt size");
static_assert(sizeof(DrvPkt) == 118, "DrvPkt size");

static const char* kSection = "driver_quest_bridge";

static DriverPose_t MakePose(const float* p, const float* q, bool valid) {
    DriverPose_t pose{};
    pose.poseIsValid = valid;
    pose.deviceIsConnected = true;
    pose.result = valid ? TrackingResult_Running_OK : TrackingResult_Running_OutOfRange;
    pose.qWorldFromDriverRotation.w = 1.0;
    pose.qDriverFromHeadRotation.w = 1.0;
    pose.vecPosition[0] = p[0];
    pose.vecPosition[1] = p[1];
    pose.vecPosition[2] = p[2];
    double n = std::sqrt((double)q[0] * q[0] + (double)q[1] * q[1] + (double)q[2] * q[2] + (double)q[3] * q[3]);
    if (n < 1e-6) { pose.qRotation.w = 1.0; }
    else {
        pose.qRotation.x = q[0] / n;
        pose.qRotation.y = q[1] / n;
        pose.qRotation.z = q[2] / n;
        pose.qRotation.w = q[3] / n;
    }
    return pose;
}

// ---------------------------------------------------------------- HMD
class HmdDisplay : public IVRDisplayComponent {
public:
    int32_t wx = 0, wy = 0;
    uint32_t ww = 2160, wh = 1080, rw = 1080, rh = 1080;

    void GetWindowBounds(int32_t* x, int32_t* y, uint32_t* w, uint32_t* h) override { *x = wx; *y = wy; *w = ww; *h = wh; }
    bool IsDisplayOnDesktop() override { return true; }
    bool IsDisplayRealDisplay() override { return false; }
    void GetRecommendedRenderTargetSize(uint32_t* w, uint32_t* h) override { *w = rw; *h = rh; }
    void GetEyeOutputViewport(EVREye eye, uint32_t* x, uint32_t* y, uint32_t* w, uint32_t* h) override {
        *y = 0; *w = ww / 2; *h = wh;
        *x = (eye == Eye_Left) ? 0 : ww / 2;
    }
    void GetProjectionRaw(EVREye, float* l, float* r, float* t, float* b) override {
        *l = -1.0f; *r = 1.0f; *t = -1.0f; *b = 1.0f;
    }
    DistortionCoordinates_t ComputeDistortion(EVREye, float u, float v) override {
        DistortionCoordinates_t c{};
        c.rfRed[0] = c.rfGreen[0] = c.rfBlue[0] = u;
        c.rfRed[1] = c.rfGreen[1] = c.rfBlue[1] = v;
        return c;
    }
    bool ComputeInverseDistortion(HmdVector2_t* r, EVREye, uint32_t, float u, float v) {
        r->v[0] = u; r->v[1] = v;
        return true;
    }
};

class HmdDevice : public ITrackedDeviceServerDriver {
public:
    uint32_t id = k_unTrackedDeviceIndexInvalid;
    HmdDisplay display;
    float displayHz = 60.0f;
    DriverPose_t pose = MakePose(kZeroPos, kIdentity, true);

    static constexpr float kZeroPos[3] = {0.0f, 1.6f, 0.0f};
    static constexpr float kIdentity[4] = {0.0f, 0.0f, 0.0f, 1.0f};

    EVRInitError Activate(uint32_t objectId) override {
        id = objectId;
        PropertyContainerHandle_t c = VRProperties()->TrackedDeviceToPropertyContainer(id);
        VRProperties()->SetStringProperty(c, Prop_ModelNumber_String, "QuestBridge HMD");
        VRProperties()->SetStringProperty(c, Prop_ManufacturerName_String, "QuestBridge");
        VRProperties()->SetStringProperty(c, Prop_TrackingSystemName_String, "quest_bridge");
        VRProperties()->SetFloatProperty(c, Prop_UserIpdMeters_Float, 0.064f);
        VRProperties()->SetFloatProperty(c, Prop_UserHeadToEyeDepthMeters_Float, 0.0f);
        VRProperties()->SetFloatProperty(c, Prop_DisplayFrequency_Float, displayHz);
        VRProperties()->SetFloatProperty(c, Prop_SecondsFromVsyncToPhotons_Float, 0.011f);
        VRProperties()->SetFloatProperty(c, Prop_SecondsFromPhotonsToVblank_Float, 0.0f);
        VRProperties()->SetUint64Property(c, Prop_CurrentUniverseId_Uint64, 2);
        VRProperties()->SetBoolProperty(c, Prop_IsOnDesktop_Bool, true);
        return VRInitError_None;
    }
    void Deactivate() override { id = k_unTrackedDeviceIndexInvalid; }
    void EnterStandby() override {}
    void* GetComponent(const char* name) override {
        if (name && std::strcmp(name, IVRDisplayComponent_Version) == 0) return &display;
        return nullptr;
    }
    void DebugRequest(const char*, char* buf, uint32_t size) override { if (size) buf[0] = 0; }
    DriverPose_t GetPose() override { return pose; }

    void Push(const DrvPkt& p) {
        pose = MakePose(p.pos, p.rot, true);
        if (id != k_unTrackedDeviceIndexInvalid)
            VRServerDriverHost()->TrackedDevicePoseUpdated(id, pose, sizeof(DriverPose_t));
    }
};
constexpr float HmdDevice::kZeroPos[3];
constexpr float HmdDevice::kIdentity[4];

// ---------------------------------------------------------------- Контроллер (профиль HTC Vive)
class Controller : public ITrackedDeviceServerDriver {
public:
    Controller(const char* serial, ETrackedControllerRole role) : serial_(serial), role_(role) {}

    std::atomic<uint32_t> id{k_unTrackedDeviceIndexInvalid};   // выставляется в самом конце Activate
    DriverPose_t pose = MakePose(zero_, ident_, false);

    EVRInitError Activate(uint32_t objectId) override {
        PropertyContainerHandle_t c = VRProperties()->TrackedDeviceToPropertyContainer(objectId);
        VRProperties()->SetStringProperty(c, Prop_ModelNumber_String, "Vive. Controller MV");
        VRProperties()->SetStringProperty(c, Prop_ManufacturerName_String, "HTC");
        VRProperties()->SetStringProperty(c, Prop_TrackingSystemName_String, "quest_bridge");
        VRProperties()->SetStringProperty(c, Prop_RenderModelName_String, "vr_controller_vive_1_5");
        VRProperties()->SetStringProperty(c, Prop_ControllerType_String, "vive_controller");
        VRProperties()->SetStringProperty(c, Prop_InputProfilePath_String, "{htc}/input/vive_controller_profile.json");
        VRProperties()->SetInt32Property(c, Prop_ControllerRoleHint_Int32, (int32_t)role_);

        VRDriverInput()->CreateBooleanComponent(c, "/input/system/click", &hSys_);
        VRDriverInput()->CreateBooleanComponent(c, "/input/application_menu/click", &hMenu_);
        VRDriverInput()->CreateBooleanComponent(c, "/input/grip/click", &hGrip_);
        VRDriverInput()->CreateBooleanComponent(c, "/input/trigger/click", &hTrigClick_);
        VRDriverInput()->CreateScalarComponent(c, "/input/trigger/value", &hTrigVal_, VRScalarType_Absolute, VRScalarUnits_NormalizedOneSided);
        VRDriverInput()->CreateScalarComponent(c, "/input/trackpad/x", &hPadX_, VRScalarType_Absolute, VRScalarUnits_NormalizedTwoSided);
        VRDriverInput()->CreateScalarComponent(c, "/input/trackpad/y", &hPadY_, VRScalarType_Absolute, VRScalarUnits_NormalizedTwoSided);
        VRDriverInput()->CreateBooleanComponent(c, "/input/trackpad/click", &hPadClick_);
        VRDriverInput()->CreateBooleanComponent(c, "/input/trackpad/touch", &hPadTouch_);
        id = objectId;
        return VRInitError_None;
    }
    void Deactivate() override { id = k_unTrackedDeviceIndexInvalid; }
    void EnterStandby() override {}
    void* GetComponent(const char*) override { return nullptr; }
    void DebugRequest(const char*, char* buf, uint32_t size) override { if (size) buf[0] = 0; }
    DriverPose_t GetPose() override { return pose; }

    const std::string& serial() const { return serial_; }

    void Push(const HandPkt& h, bool fresh, float mx, float my) {
        const uint32_t dev = id;
        if (dev == k_unTrackedDeviceIndexInvalid) return;
        const bool tracked = fresh && (h.flags & 1);
        pose = MakePose(h.pos, h.rot, tracked);
        VRServerDriverHost()->TrackedDevicePoseUpdated(dev, pose, sizeof(DriverPose_t));

        const bool trig = tracked && (h.flags & 2);
        const bool grip = tracked && (h.flags & 4);
        const bool touch = std::fabs(mx) > 0.05f || std::fabs(my) > 0.05f;
        VRDriverInput()->UpdateBooleanComponent(hTrigClick_, trig, 0.0);
        VRDriverInput()->UpdateScalarComponent(hTrigVal_, tracked ? h.trigger : 0.0f, 0.0);
        VRDriverInput()->UpdateBooleanComponent(hGrip_, grip, 0.0);
        VRDriverInput()->UpdateScalarComponent(hPadX_, mx, 0.0);
        VRDriverInput()->UpdateScalarComponent(hPadY_, my, 0.0);
        VRDriverInput()->UpdateBooleanComponent(hPadTouch_, touch, 0.0);
        VRDriverInput()->UpdateBooleanComponent(hPadClick_, false, 0.0);
        VRDriverInput()->UpdateBooleanComponent(hSys_, false, 0.0);
        VRDriverInput()->UpdateBooleanComponent(hMenu_, false, 0.0);
    }

private:
    static constexpr float zero_[3] = {0, 0, 0};
    static constexpr float ident_[4] = {0, 0, 0, 1};
    std::string serial_;
    ETrackedControllerRole role_;
    VRInputComponentHandle_t hSys_ = k_ulInvalidInputComponentHandle, hMenu_ = k_ulInvalidInputComponentHandle,
        hGrip_ = k_ulInvalidInputComponentHandle, hTrigClick_ = k_ulInvalidInputComponentHandle,
        hTrigVal_ = k_ulInvalidInputComponentHandle, hPadX_ = k_ulInvalidInputComponentHandle,
        hPadY_ = k_ulInvalidInputComponentHandle, hPadClick_ = k_ulInvalidInputComponentHandle,
        hPadTouch_ = k_ulInvalidInputComponentHandle;
};
constexpr float Controller::zero_[3];
constexpr float Controller::ident_[4];

// ---------------------------------------------------------------- Провайдер
class Provider : public IServerTrackedDeviceProvider {
public:
    EVRInitError Init(IVRDriverContext* ctx) override {
        VR_INIT_SERVER_DRIVER_CONTEXT(ctx);

        auto geti = [](const char* key, int32_t def) {
            EVRSettingsError e;
            int32_t v = VRSettings()->GetInt32(kSection, key, &e);
            return e == VRSettingsError_None ? v : def;
        };
        hmd_.display.wx = geti("windowX", 0);
        hmd_.display.wy = geti("windowY", 0);
        hmd_.display.ww = (uint32_t)geti("windowWidth", 2160);
        hmd_.display.wh = (uint32_t)geti("windowHeight", 1080);
        hmd_.display.rw = (uint32_t)geti("renderWidth", 1080);
        hmd_.display.rh = (uint32_t)geti("renderHeight", 1080);
        hmd_.displayHz = (float)geti("displayFrequency", 60);
        port_ = (uint16_t)geti("udpPort", 9945);

        std::memset(&latest_, 0, sizeof(latest_));
        std::memcpy(latest_.magic, "QVD2", 4);
        latest_.pos[1] = 1.6f;
        latest_.rot[3] = 1.0f;
        latest_.hands[0].rot[3] = 1.0f;
        latest_.hands[1].rot[3] = 1.0f;

        VRServerDriverHost()->TrackedDeviceAdded("QVR-HMD-0001", TrackedDeviceClass_HMD, &hmd_);
        VRServerDriverHost()->TrackedDeviceAdded("QVR-LEFT-0001", TrackedDeviceClass_Controller, &left_);
        VRServerDriverHost()->TrackedDeviceAdded("QVR-RIGHT-0001", TrackedDeviceClass_Controller, &right_);

        running_ = true;
        worker_ = std::thread(&Provider::Loop, this);
        return VRInitError_None;
    }

    void Cleanup() override {
        running_ = false;
        if (worker_.joinable()) worker_.join();
        VR_CLEANUP_SERVER_DRIVER_CONTEXT();
    }

    const char* const* GetInterfaceVersions() override { return k_InterfaceVersions; }
    void RunFrame() override {}
    bool ShouldBlockStandbyMode() { return false; }
    void EnterStandby() override {}
    void LeaveStandby() override {}

private:
    void Loop() {
        WSADATA wsa;
        WSAStartup(MAKEWORD(2, 2), &wsa);
        SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        sockaddr_in a{};
        a.sin_family = AF_INET;
        a.sin_port = htons(port_);
        inet_pton(AF_INET, "127.0.0.1", &a.sin_addr);
        bool bound = s != INVALID_SOCKET && bind(s, (sockaddr*)&a, sizeof(a)) == 0;
        DWORD timeoutMs = 4;
        if (bound) setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char*)&timeoutMs, sizeof(timeoutMs));

        auto lastRx = std::chrono::steady_clock::now() - std::chrono::seconds(10);
        while (running_) {
            if (bound) {
                char buf[512];
                int n = recv(s, buf, sizeof(buf), 0);
                if (n == (int)sizeof(DrvPkt) && std::memcmp(buf, "QVD2", 4) == 0) {
                    std::memcpy(&latest_, buf, sizeof(DrvPkt));
                    lastRx = std::chrono::steady_clock::now();
                }
            } else {
                std::this_thread::sleep_for(std::chrono::milliseconds(4));
            }
            const auto now = std::chrono::steady_clock::now();
            const bool fresh = now - lastRx < std::chrono::milliseconds(500);
            // Пока телефон шлёт данные, говорим SteamVR «шлем на голове», чтобы он не уходил в режим ожидания (чёрный экран).
            if (fresh && now - lastWake_ > std::chrono::seconds(4) && hmd_.id != k_unTrackedDeviceIndexInvalid) {
                VREvent_Data_t none{};
                VRServerDriverHost()->VendorSpecificEvent(hmd_.id, VREvent_TrackedDeviceUserInteractionStarted, none, 0.0);
                lastWake_ = now;
            }
            hmd_.Push(latest_);
            left_.Push(latest_.hands[0], fresh, latest_.move[0], latest_.move[1]);
            right_.Push(latest_.hands[1], fresh, 0.0f, 0.0f);
        }
        if (s != INVALID_SOCKET) closesocket(s);
        WSACleanup();
    }

    HmdDevice hmd_;
    Controller left_{"QVR-LEFT-0001", TrackedControllerRole_LeftHand};
    Controller right_{"QVR-RIGHT-0001", TrackedControllerRole_RightHand};
    DrvPkt latest_{};
    std::chrono::steady_clock::time_point lastWake_{};
    uint16_t port_ = 9945;
    std::atomic<bool> running_{false};
    std::thread worker_;
};

static Provider g_provider;

extern "C" __declspec(dllexport) void* HmdDriverFactory(const char* name, int* ret) {
    if (name && std::strcmp(name, IServerTrackedDeviceProvider_Version) == 0) return &g_provider;
    if (ret) *ret = VRInitError_Init_InterfaceNotFound;
    return nullptr;
}
