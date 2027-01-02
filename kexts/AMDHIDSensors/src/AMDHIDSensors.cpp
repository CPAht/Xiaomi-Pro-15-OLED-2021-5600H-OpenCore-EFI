/*
 * AMDHIDSensors — 把本机可读到的硬件读数发布成 macOS 原生的 HID 传感器服务，
 * 并给内屏补上 CoreBrightness 的背光标定参数。
 *
 * 移植自 yzddmr6/onepluspad-2pro-macos 的 drivers/common/hid/Sm8750HidSensor.h：
 *   - 温度：用法页 0xFF00 / 用法 5，kIOHIDEventTypeTemperature（与 AppleARMPMUTempSensor 一致）
 *   - 电流：用法页 0xFF08 / 用法 2，kIOHIDEventTypePower + powerType 1（与 AppleARMPMUPowerSensor 一致）
 *   - 电压：用法页 0xFF08 / 用法 3，kIOHIDEventTypePower + powerType 2
 *   - 读数取自「注册表属性」，读数没了就不再重复发事件（避免发陈旧值）
 *
 * 本机数据源：
 *   - CPU 温度：AMD SMN 0x00059800（THM_TCON_CUR_TMP），经 00:00.0 主桥的 0xB8/0xBC 间接读写
 *   - 电池电压/电流/温度：AppleSmartBattery 的 Voltage(mV)/Amperage(mA)/Temperature(0.1K)
 *
 * 背光：给 AppleBacklightDisplay 补 backlight-calibration-parameters / backlight-marketing-table /
 *   Lmin|Lmid|LmaxProduct（对应 Sm8750BacklightProperties.h 的 publishCalibration），只加元数据，
 *   不动 IODisplayParameters（本机亮度滑块已经在 AppleBacklight 上工作，不接管）。
 */

#include <IOKit/IOService.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOKitKeys.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/pci/IOPCIDevice.h>
#include <IOKit/hid/IOHIDEventService.h>
#include <IOKit/hid/IOHIDEvent.h>
#include <IOKit/hid/IOHIDEventTypes.h>
#include <libkern/c++/OSDictionary.h>
#include <libkern/c++/OSData.h>

#define kTickMs            1000
#define kSMNIndexReg       0xB8
#define kSMNDataReg        0xBC
#define kTHMTCONCURTMP     0x00059800u   /* THM_TCON_CUR_TMP，CurTmp = (raw >> 21) & 0x7FF，单位 0.125 ℃ */
#define kHostBridgeName    "pci1022,1630"

#define kPageTemp          0xFF00
#define kUsageTemp         5
#define kPagePower         0xFF08
#define kUsageCurrent      2
#define kUsageVoltage      3

static inline IOFixed fixedOf(int32_t raw, int32_t perUnit)
{
    const int64_t half = raw < 0 ? -perUnit / 2 : perUnit / 2;
    return IOFixed((int64_t(raw) * 65536 + half) / perUnit);
}

/* ------------------------------------------------------------------ 传感器服务：一条读数一个 IOHIDEventService */

class AMDHIDSensorService : public IOHIDEventService
{
    OSDeclareDefaultStructors(AMDHIDSensorService)

    uint32_t fPage, fUsage, fEvent, fPowerType;
    const char *fKey;
    int32_t fPerUnit;

protected:
    UInt32 getPrimaryUsagePage() APPLE_KEXT_OVERRIDE { return fPage; }
    UInt32 getPrimaryUsage() APPLE_KEXT_OVERRIDE { return fUsage; }
    OSString *getProduct() APPLE_KEXT_OVERRIDE
    {
        return OSDynamicCast(OSString, getProperty("Product"));
    }

    IOHIDEvent *copyReading()
    {
        IOService *source = getProvider();
        if (!source) return 0;
        OSObject *property = source->copyProperty(fKey);
        OSNumber *number = OSDynamicCast(OSNumber, property);
        IOHIDEvent *event = 0;
        if (number) {
            const IOFixed value = fixedOf(int32_t(number->unsigned32BitValue()), fPerUnit);
            const uint64_t now = mach_absolute_time();
            event = fEvent == kIOHIDEventTypeTemperature
                        ? IOHIDEvent::temperatureEvent(now, value)
                        : IOHIDEvent::powerEvent(now, value, IOHIDPowerType(fPowerType), 0);
        }
        if (property) property->release();
        return event;
    }

    IOHIDEvent *copyMatchingEvent(OSDictionary *) APPLE_KEXT_OVERRIDE { return copyReading(); }

public:
    bool configure(uint32_t page, uint32_t usage, uint32_t event, uint32_t powerType,
                   const char *key, int32_t perUnit, const char *product)
    {
        fPage = page; fUsage = usage; fEvent = event; fPowerType = powerType;
        fKey = key; fPerUnit = perUnit;
        return init() && setProperty("Product", product) &&
               setProperty("Built-In", kOSBooleanTrue) &&
               setProperty("HIDServiceSupport", kOSBooleanTrue);
    }

    IOHIDEvent *copyEvent(IOHIDEventType type, IOHIDEvent *, IOOptionBits) APPLE_KEXT_OVERRIDE
    {
        return type == fEvent ? copyReading() : 0;
    }
};

OSDefineMetaClassAndStructors(AMDHIDSensorService, IOHIDEventService)

/* ------------------------------------------------------------------ 控制器：读硬件 → 写属性 → 传感器服务取用 */

class AMDHIDSensors : public IOService
{
    OSDeclareDefaultStructors(AMDHIDSensors)

    IOWorkLoop *fWorkLoop;
    IOTimerEventSource *fTimer;
    IOPCIDevice *fHostBridge;
    IOService *fBattery;
    uint32_t fTicks;
    bool fCalibrated;

    static void timerFired(OSObject *owner, IOTimerEventSource *sender);

    void lookupSources();
    int readCpuTempEighths();          /* 0.125 ℃ 单位；不可读返回 -1 */
    void publishReadings();
    void publishDisplayCalibration();

public:
    bool init(OSDictionary *dictionary = 0) APPLE_KEXT_OVERRIDE;
    bool start(IOService *provider) APPLE_KEXT_OVERRIDE;
    void stop(IOService *provider) APPLE_KEXT_OVERRIDE;
    void free() APPLE_KEXT_OVERRIDE;
};

OSDefineMetaClassAndStructors(AMDHIDSensors, IOService)

bool AMDHIDSensors::init(OSDictionary *dictionary)
{
    if (!IOService::init(dictionary)) return false;
    fWorkLoop = 0; fTimer = 0; fHostBridge = 0; fBattery = 0;
    fTicks = 0; fCalibrated = false;
    return true;
}

void AMDHIDSensors::free()
{
    OSSafeReleaseNULL(fHostBridge);
    OSSafeReleaseNULL(fBattery);
    OSSafeReleaseNULL(fTimer);
    OSSafeReleaseNULL(fWorkLoop);
    IOService::free();
}

void AMDHIDSensors::lookupSources()
{
    if (!fHostBridge) {
        OSDictionary *m = IOService::serviceMatching("IOPCIDevice");
        if (m) {
            OSString *name = OSString::withCString(kHostBridgeName);
            if (name) { m->setObject("IOName", name); name->release(); }
            fHostBridge = OSDynamicCast(IOPCIDevice, IOService::copyMatchingService(m));
            m->release();
        }
    }
    if (!fBattery) {
        OSDictionary *m = IOService::serviceMatching("AppleSmartBattery");
        if (m) {
            fBattery = IOService::copyMatchingService(m);
            m->release();
        }
    }
}

int AMDHIDSensors::readCpuTempEighths()
{
    if (!fHostBridge) return -1;
    fHostBridge->configWrite32(kSMNIndexReg, kTHMTCONCURTMP);
    const uint32_t raw = fHostBridge->configRead32(kSMNDataReg);
    const uint32_t cur = (raw >> 21) & 0x7FF;
    /* 全 1 / 全 0 视为读失败：SMN 没上电或主桥不转发时会出现 */
    if (raw == 0xFFFFFFFFu || cur == 0 || cur == 0x7FF) return -1;
    return int(cur);
}

void AMDHIDSensors::publishReadings()
{
    /* CPU 温度：0.125 ℃ 单位 */
    const int eighths = readCpuTempEighths();
    if (eighths >= 0) {
        setProperty("CPUTemp", uint64_t(int64_t(eighths) & 0xFFFFFFFFu), 32);
        setProperty("CPUTempC", uint64_t((eighths * 125 + 500) / 1000), 32);  /* 仅便于人看 */
    } else {
        removeProperty("CPUTemp");
    }

    if (!fBattery) return;

    OSObject *voltage = fBattery->copyProperty("Voltage");
    if (OSNumber *n = OSDynamicCast(OSNumber, voltage)) {
        setProperty("BatteryVoltage", uint64_t(n->unsigned32BitValue()), 32);
        setProperty("BatteryVoltageV", uint64_t((n->unsigned32BitValue() + 500) / 1000), 32);
    }
    if (voltage) voltage->release();

    OSObject *current = fBattery->copyProperty("Amperage");
    if (OSNumber *n = OSDynamicCast(OSNumber, current)) {
        setProperty("BatteryCurrent", uint64_t(n->unsigned32BitValue()), 32);
    } else {
        OSObject *legacy = fBattery->copyProperty("LegacyBatteryInfo");
        if (OSDictionary *d = OSDynamicCast(OSDictionary, legacy)) {
            if (OSNumber *c = OSDynamicCast(OSNumber, d->getObject("Current"))) {
                setProperty("BatteryCurrent", uint64_t(c->unsigned32BitValue()), 32);
            }
        }
        if (legacy) legacy->release();
    }
    if (current) current->release();

    OSObject *temp = fBattery->copyProperty("Temperature");
    if (OSNumber *n = OSDynamicCast(OSNumber, temp)) {
        /* AppleSmartBattery 的 0.1 K → 0.1 ℃，保持 0.1 ℃ 精度 */
        const uint32_t deci = n->unsigned32BitValue();
        if (deci > 2731) setProperty("BatteryTemp", uint64_t(deci - 2731), 32);
    }
    if (temp) temp->release();
}

void AMDHIDSensors::publishDisplayCalibration()
{
    if (fCalibrated) return;

    OSDictionary *m = IOService::serviceMatching("AppleBacklightDisplay");
    if (!m) return;
    IOService *display = IOService::copyMatchingService(m);
    m->release();
    if (!display) return;

    /* 本机内屏：Samsung 15.6" 3.5K OLED，SDR 典型亮度 400 nits；min/mid/max 三级标定，
     * 16.16 定点（与 sm8750backlight::Range::nits 一致）。要改数就改这三行。 */
    const uint32_t nits[3] = { 2, 200, 400 };
    const uint32_t fixedNits[3] = { nits[0] << 16, nits[1] << 16, nits[2] << 16 };

    if (OSDictionary *params = OSDictionary::withCapacity(6)) {
        const char *keys[6] = { "lMinProduct", "lMidProduct", "lMaxProduct",
                                "lMinPanel",   "lMidPanel",   "lMaxPanel" };
        bool ok = true;
        for (int i = 0; i < 6 && ok; ++i) {
            OSNumber *n = OSNumber::withNumber(uint64_t(fixedNits[i / 3]), 32);
            if (n) { ok = params->setObject(keys[i], n); n->release(); }
            else ok = false;
        }
        if (ok) display->setProperty("backlight-calibration-parameters", params);
        params->release();
    }

    if (OSData *table = OSData::withBytes(nits, sizeof nits))
        display->setProperty("backlight-marketing-table", table), table->release();

    display->setProperty("LminProduct", uint64_t(nits[0]), 32);
    display->setProperty("LmidProduct", uint64_t(nits[1]), 32);
    display->setProperty("LmaxProduct", uint64_t(nits[2]), 32);

    IOLog("AMDHIDSensors: display calibration published (%u/%u/%u nits)\n",
          nits[0], nits[1], nits[2]);
    fCalibrated = true;
    display->release();
}

void AMDHIDSensors::timerFired(OSObject *owner, IOTimerEventSource *)
{
    AMDHIDSensors *self = OSDynamicCast(AMDHIDSensors, owner);
    if (!self || self->isInactive()) return;

    self->lookupSources();
    self->publishReadings();
    if (!self->fCalibrated) self->publishDisplayCalibration();   /* 显示服务晚到就每 tick 试一次 */
    self->fTicks++;
    self->fTimer->setTimeoutMS(kTickMs);
}

bool AMDHIDSensors::start(IOService *provider)
{
    if (!IOService::start(provider)) return false;

    setProperty("AMDHIDSensors", kOSBooleanTrue);

    fWorkLoop = IOWorkLoop::workLoop();
    if (!fWorkLoop) { IOLog("AMDHIDSensors: no workloop\n"); return false; }
    fTimer = IOTimerEventSource::timerEventSource(this, &AMDHIDSensors::timerFired);
    if (!fTimer || fWorkLoop->addEventSource(fTimer) != kIOReturnSuccess) {
        IOLog("AMDHIDSensors: no timer\n");
        return false;
    }

    lookupSources();

    struct { uint32_t page, usage, event, powerType; const char *key; int32_t perUnit; const char *product; } specs[] = {
        { kPageTemp,  kUsageTemp,    kIOHIDEventTypeTemperature, 0, "CPUTemp",        8,    "CPU Temperature" },
        { kPageTemp,  kUsageTemp,    kIOHIDEventTypeTemperature, 0, "BatteryTemp",    10,   "Battery Temperature" },
        { kPagePower, kUsageVoltage, kIOHIDEventTypePower,       2, "BatteryVoltage", 1000, "Battery Voltage" },
        { kPagePower, kUsageCurrent, kIOHIDEventTypePower,       1, "BatteryCurrent", 1000, "Battery Current" },
    };
    for (unsigned i = 0; i < sizeof specs / sizeof specs[0]; ++i) {
        AMDHIDSensorService *service = OSTypeAlloc(AMDHIDSensorService);
        bool ok = service && service->configure(specs[i].page, specs[i].usage, specs[i].event,
                                               specs[i].powerType, specs[i].key,
                                               specs[i].perUnit, specs[i].product) &&
                  service->attach(this);
        if (ok && !service->start(this)) {
            service->stop(this);
            service->detach(this);
            ok = false;
        }
        if (!ok) IOLog("AMDHIDSensors: no HID sensor %s\n", specs[i].product);
        OSSafeReleaseNULL(service);   /* 已 attach 的由注册表持有 */
    }

    fTimer->setTimeoutMS(100);
    IOLog("AMDHIDSensors: started (battery=%s hostbridge=%s)\n",
          fBattery ? "yes" : "no", fHostBridge ? "yes" : "no");
    return true;
}

void AMDHIDSensors::stop(IOService *provider)
{
    if (fTimer) {
        fTimer->cancelTimeout();
        if (fWorkLoop) fWorkLoop->removeEventSource(fTimer);
        fTimer->release();
        fTimer = 0;
    }
    OSSafeReleaseNULL(fWorkLoop);
    IOService::stop(provider);
}
