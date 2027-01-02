/*
 * AMDSFHALSHID — 把本机环境光（AMD SFH，仅照度）与摄像头估出的色温，合成一个
 * 原生 IOHIDEventService 形态的环境光服务交给 CoreBrightness。
 *
 * 原理来自 yzddmr6/onepluspad-2pro-macos 的 Sm8750AlsService（drivers/soc/sensors/
 * Sm8750Sensors/Sm8750Sensors.cpp）：
 *   1. 用法页 0xFF00 / 用法 4，并带 crgb=1 属性 —— CoreBrightness 据此认为“事件里有颜色，
 *      于是原彩可用”，系统设置→显示器里出现「原彩显示」；
 *   2. ALS 事件用 kIOHIDEventColorSpaceXYZ 带 XYZ 三通道（由色温在普朗克轨迹上换算），
 *      CoreBrightness 从 XYZ 取颜色、从 illuminance 字段取照度；
 *   3. 额外写 kIOHIDEventFieldAmbientLightSensorColorTemperature(base|10) 与 illuminance(base|11)。
 *
 * 本机数据源：
 *   - 照度：com_amdsfh_als 服务的 "Ampersand,Lux"（SFH 只有融合 lux，见 docs/CCT色温通道…）
 *   - 色温：用户态 gCctKelvin，由 `sysctl -w hw.alscct=<K>` 写入（设备侧 alscct 摄像头估色温）
 */

#include <IOKit/IOService.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOKitKeys.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/hid/IOHIDEventService.h>
#include <IOKit/hid/IOHIDEvent.h>
#include <IOKit/hid/IOHIDEventTypes.h>
#include <sys/vnode.h>
#include <sys/uio.h>

#ifndef kIOHIDEventFieldAmbientLightColorTemperature
// 与 oneplus 项目补的常量一致：kIOHIDEventTypeAmbientLightSensor << 16 | 10
static const IOHIDEventField kIOHIDEventFieldAmbientLightColorTemperature =
    IOHIDEventFieldBase(kIOHIDEventTypeAmbientLightSensor) | 10;
#endif

#define kAlsTickMs        500      /* 与 SFH 的 500ms 融合 tick 对齐 */
#define kAlsDefaultKelvin 6500     /* 还没拿到色温时用中性白点，屏幕不变色 */

/* 色温来源：用户态（tools/alscct）把估到的开尔文整数写进这个文件。
 * 不用 sysctl 是因为 hw 节点表 sysctl__hw_children 不向第三方 kext 导出符号
 * （kmutil load 实测：Failed to bind '_sysctl__hw_children'）。 */
#define kAlsCctPath "/var/tmp/als-cct"
static int gAlsCctKelvin = kAlsDefaultKelvin;

/* 从 /var/tmp/als-cct 读一个十进制整数（开尔文）。文件不存在或读失败时返回 0。 */
static int readCctFile()
{
    vnode_t vp = NULLVP;
    vfs_context_t ctx = vfs_context_current();
    char buf[16];
    int kelvin = 0;

    if (vnode_lookup(kAlsCctPath, 0, &vp, ctx) != 0 || vp == NULLVP) return 0;

    memset(buf, 0, sizeof buf);
    uio_t uio = uio_create(1, 0, UIO_SYSSPACE, UIO_READ);
    if (uio) {
        uio_addiov(uio, CAST_USER_ADDR_T(buf), sizeof buf - 1);
        if (VNOP_READ(vp, uio, 0, ctx) == 0) {
            for (int i = 0; i < (int)sizeof buf && buf[i] >= '0' && buf[i] <= '9'; ++i)
                kelvin = kelvin * 10 + (buf[i] - '0');
        }
        uio_free(uio);
    }
    vnode_put(vp);
    return kelvin;
}

/* 色温 → CIE 1931 XYZ（Y 为 lux）：Krystek 1985 对普朗克轨迹 u,v 的拟合，
 * 与 oneplus 项目 SensorsColour.h 同一套公式。 */
static void colourXyz(double kelvin, double lux, double xyz[3])
{
    const double t = kelvin < 1000.0 ? 1000.0 : (kelvin > 15000.0 ? 15000.0 : kelvin);
    const double u = (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * t * t)
                   / (1.0 + 8.42420235e-4 * t + 7.08145163e-7 * t * t);
    const double v = (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * t * t)
                   / (1.0 - 2.89741816e-5 * t + 1.61456053e-7 * t * t);
    xyz[0] = lux * 1.5 * u / v;
    xyz[1] = lux;
    xyz[2] = lux * (4.0 - u - 10.0 * v) / (2.0 * v);
}

class AMDSFHALSHID : public IOHIDEventService
{
    OSDeclareDefaultStructors(AMDSFHALSHID)

private:
    IOWorkLoop        *fWorkLoop;
    IOTimerEventSource *fTimer;
    IOService         *fSfh;
    OSString          *fTransport;
    OSString          *fManufacturer;
    OSString          *fProduct;
    OSArray           *fUsagePairs;
    uint32_t           fLux;

    bool lookupSfh();
    uint32_t readLux();
    IOHIDEvent *makeEvent() const;
    static void timerFired(OSObject *owner, IOTimerEventSource *sender);

protected:
    bool handleStart(IOService *provider) APPLE_KEXT_OVERRIDE;
    void handleStop(IOService *provider) APPLE_KEXT_OVERRIDE;
    void free() APPLE_KEXT_OVERRIDE;

    OSString *getTransport() APPLE_KEXT_OVERRIDE;
    OSString *getManufacturer() APPLE_KEXT_OVERRIDE;
    OSString *getProduct() APPLE_KEXT_OVERRIDE;
    OSArray  *getDeviceUsagePairs() APPLE_KEXT_OVERRIDE;
    UInt32    getPrimaryUsagePage() APPLE_KEXT_OVERRIDE;
    UInt32    getPrimaryUsage() APPLE_KEXT_OVERRIDE;

public:
    bool init(OSDictionary *dictionary = 0) APPLE_KEXT_OVERRIDE;
    IOWorkLoop *getWorkLoop() const APPLE_KEXT_OVERRIDE;
    IOHIDEvent *copyEvent(IOHIDEventType type, IOHIDEvent *matching = 0,
                          IOOptionBits options = 0) APPLE_KEXT_OVERRIDE;
};

OSDefineMetaClassAndStructors(AMDSFHALSHID, IOHIDEventService)

bool AMDSFHALSHID::init(OSDictionary *dictionary)
{
    if (!IOHIDEventService::init(dictionary)) return false;
    fWorkLoop = NULL; fTimer = NULL; fSfh = NULL;
    fTransport = NULL; fManufacturer = NULL; fProduct = NULL; fUsagePairs = NULL;
    fLux = 0;
    return true;
}

void AMDSFHALSHID::free()
{
    OSSafeReleaseNULL(fTransport);
    OSSafeReleaseNULL(fManufacturer);
    OSSafeReleaseNULL(fProduct);
    OSSafeReleaseNULL(fUsagePairs);
    OSSafeReleaseNULL(fSfh);
    OSSafeReleaseNULL(fTimer);
    OSSafeReleaseNULL(fWorkLoop);
    IOHIDEventService::free();
}

IOWorkLoop *AMDSFHALSHID::getWorkLoop() const { return fWorkLoop; }
OSString *AMDSFHALSHID::getTransport() { return fTransport; }
OSString *AMDSFHALSHID::getManufacturer() { return fManufacturer; }
OSString *AMDSFHALSHID::getProduct() { return fProduct; }
OSArray *AMDSFHALSHID::getDeviceUsagePairs() { return fUsagePairs; }

/* Apple 的环境光传感器：厂商页 0xFF00、用法 4 —— CoreBrightness 只认这一对。 */
UInt32 AMDSFHALSHID::getPrimaryUsagePage() { return 0xFF00u; }
UInt32 AMDSFHALSHID::getPrimaryUsage() { return 4u; }

bool AMDSFHALSHID::lookupSfh()
{
    OSDictionary *matching = IOService::serviceMatching("com_amdsfh_als");
    if (!matching) return false;
    IOService *svc = IOService::copyMatchingService(matching);
    matching->release();
    if (!svc) return false;
    fSfh = svc;
    IOLog("AMDSFHALSHID: bound to %s\n", svc->getName());
    return true;
}

uint32_t AMDSFHALSHID::readLux()
{
    if (!fSfh) return fLux;
    uint32_t lux = fLux;
    OSObject *o = fSfh->copyProperty("Ampersand,Lux");
    if (OSNumber *n = OSDynamicCast(OSNumber, o)) lux = n->unsigned32BitValue();
    if (o) o->release();
    return lux;
}

IOHIDEvent *AMDSFHALSHID::makeEvent() const
{
    const AbsoluteTime now = mach_absolute_time();
    int kelvin = gAlsCctKelvin;
    if (kelvin < 1000) kelvin = 1000;
    if (kelvin > 15000) kelvin = 15000;

    const double lux = double(fLux);
    double xyz[3];
    colourXyz(double(kelvin), lux, xyz);

    IOHIDEvent *ev = IOHIDEvent::ambientLightSensorEvent(
        now, fLux, kIOHIDEventColorSpaceXYZ, xyz[0], xyz[1], xyz[2], 0);
    if (ev) {
        ev->setDoubleValue(kIOHIDEventFieldAmbientLightColorTemperature, double(kelvin), 0);
        ev->setDoubleValue(kIOHIDEventFieldAmbientLightSensorIlluminance, lux, 0);
    }
    return ev;
}

void AMDSFHALSHID::timerFired(OSObject *owner, IOTimerEventSource *)
{
    AMDSFHALSHID *self = OSDynamicCast(AMDSFHALSHID, owner);
    if (!self || self->isInactive()) return;

    if (!self->fSfh) self->lookupSfh();          /* SFH 晚到就每 tick 试一次 */
    self->fLux = self->readLux();
    const int kelvin = readCctFile();
    if (kelvin >= 1000 && kelvin <= 15000) gAlsCctKelvin = kelvin;
    self->setProperty("AMDSFHALSHIDLux", uint64_t(self->fLux), 32);
    self->setProperty("AMDSFHALSHIDKelvin", uint64_t(gAlsCctKelvin), 32);

    if (IOHIDEvent *ev = self->makeEvent()) {
        self->dispatchEvent(ev, 0);
        ev->release();
    }
    self->fTimer->setTimeoutMS(kAlsTickMs);
}

bool AMDSFHALSHID::handleStart(IOService *provider)
{
    if (!IOHIDEventService::handleStart(provider)) return false;

    setProperty("HIDServiceSupport", kOSBooleanTrue);
    setProperty("Built-In", kOSBooleanTrue);
    /* 关键一行：让 CoreBrightness 知道这个 ALS 的事件里带颜色，原彩才可用。 */
    setProperty("crgb", 1, 32);
    setProperty("PrimaryUsagePage", uint64_t(0xFF00), 32);
    setProperty("PrimaryUsage", uint64_t(4), 32);
    setProperty("Product", "Ambient Light Sensor (SFH lux + camera CCT)");
    setProperty("Manufacturer", "AMD");
    setProperty("Transport", "Virtual");

    fTransport = OSString::withCString("Virtual");
    fManufacturer = OSString::withCString("AMD");
    fProduct = OSString::withCString("Ambient Light Sensor (SFH lux + camera CCT)");

    /* 与 oneplus 相同：把 (0xFF00, 4) 作为设备用法对公布，CoreBrightness 靠它认出 ALS。 */
    if (OSDictionary *pair = OSDictionary::withCapacity(2)) {
        if (OSNumber *page = OSNumber::withNumber(uint64_t(0xFF00), 32)) {
            pair->setObject("DeviceUsagePage", page);
            page->release();
        }
        if (OSNumber *usage = OSNumber::withNumber(uint64_t(4), 32)) {
            pair->setObject("DeviceUsage", usage);
            usage->release();
        }
        const OSObject *entry = pair;
        fUsagePairs = OSArray::withObjects(&entry, 1, 1);
        pair->release();
    }

    fWorkLoop = IOWorkLoop::workLoop();
    if (!fWorkLoop) { IOLog("AMDSFHALSHID: no workloop\n"); return false; }

    fTimer = IOTimerEventSource::timerEventSource(this, &AMDSFHALSHID::timerFired);
    if (!fTimer || fWorkLoop->addEventSource(fTimer) != kIOReturnSuccess) {
        IOLog("AMDSFHALSHID: no timer\n");
        return false;
    }


    lookupSfh();
    fLux = readLux();
    fTimer->setTimeoutMS(10);
    IOLog("AMDSFHALSHID: started, lux=%u kelvin=%d\n", fLux, gAlsCctKelvin);
    return true;
}

void AMDSFHALSHID::handleStop(IOService *provider)
{
    if (fTimer) {
        fTimer->cancelTimeout();
        if (fWorkLoop) fWorkLoop->removeEventSource(fTimer);
        fTimer->release();
        fTimer = NULL;
    }
    OSSafeReleaseNULL(fWorkLoop);
    IOHIDEventService::handleStop(provider);
}

IOHIDEvent *AMDSFHALSHID::copyEvent(IOHIDEventType type, IOHIDEvent *, IOOptionBits)
{
    if (type != kIOHIDEventTypeAmbientLightSensor) return 0;
    return makeEvent();
}
