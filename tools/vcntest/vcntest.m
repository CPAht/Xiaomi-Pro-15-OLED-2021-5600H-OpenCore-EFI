// vcntest — 本机 VideoToolbox / VCN 硬件编解码能力实测台（v2）
//
//  1) 列出 VideoToolbox 编码器
//  2) 对 H.264 / HEVC × 1080p / 4K：强制硬件编码 N 帧，统计 fps 与 CPU
//  3) 用产出的码流做「强制硬件」与「强制软件」两种解码对比：fps、CPU%、UsingHW 标志
//  4) 输出结论：硬件是否真的在干活（CPU 极低 + 吞吐高 = 硬件；CPU 打满 = 软件）
//
// 编译：clang -O2 -fobjc-arc -o vcntest vcntest.m \
//         -framework Foundation -framework VideoToolbox -framework CoreMedia \
//         -framework CoreVideo -framework CoreGraphics -framework IOSurface

#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <stdio.h>
#include <mach/mach_time.h>
#include <sys/resource.h>
#include <mach/host_info.h>
#include <mach/mach_host.h>

static int gW = 1920, gH = 1080;
static int kFrames = 120;
static Boolean g10bit = false;

static double nowMs(void) {
    static mach_timebase_info_data_t tb;
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6;
}
// 整机 CPU（含 VTDecoderXPCService 等外部进程）：所有 CPU 的累计 tick
static double sysCPUTicks(void) {
    host_cpu_load_info_data_t li; mach_msg_type_number_t n = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, (host_info_t)&li, &n) != KERN_SUCCESS)
        return -1;
    return (double)(li.cpu_ticks[CPU_STATE_USER] + li.cpu_ticks[CPU_STATE_SYSTEM]
                  + li.cpu_ticks[CPU_STATE_NICE]);
}
static double sysCPUms(void) {   // tick → ms（假定 100 Hz，用于相对比较）
    double t = sysCPUTicks();
    return t < 0 ? -1 : t * 10.0;
}

static double cpuMs(void) {
    struct rusage ru; getrusage(RUSAGE_SELF, &ru);
    return (ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) * 1000.0
         + (ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1000.0;
}

#pragma mark - 能力列表

static void listCapabilities(void) {
    printf("\n== 1. VideoToolbox 编码器清单（.gva = AppleGVA 硬件路径）==\n");
    CFArrayRef encs = NULL;
    if (VTCopyVideoEncoderList(NULL, &encs) == noErr && encs) {
        for (CFIndex i = 0; i < CFArrayGetCount(encs); i++) {
            CFDictionaryRef d = CFArrayGetValueAtIndex(encs, i);
            CFStringRef id = CFDictionaryGetValue(d, CFSTR("EncoderID"));
            char buf[256] = "?";
            if (id) CFStringGetCString(id, buf, sizeof(buf), kCFStringEncodingUTF8);
            if (strstr(buf, "h264") || strstr(buf, "hevc"))
                printf("   %s%s\n", buf, strstr(buf, ".gva") ? "   <-- 硬件" : "");
        }
        CFRelease(encs);
    }
}

#pragma mark - 帧生成

static CVPixelBufferRef makeFrame(int idx) {
    OSType fmt = g10bit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                        : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    NSDictionary *attrs = @{
        (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
        (id)kCVPixelBufferPixelFormatTypeKey : @(fmt)
    };
    CVPixelBufferRef pb = NULL;
    if (CVPixelBufferCreate(kCFAllocatorDefault, gW, gH, fmt,
                            (__bridge CFDictionaryRef)attrs, &pb) != kCVReturnSuccess)
        return NULL;
    if (g10bit) {
        CVPixelBufferLockBaseAddress(pb, 0);
        uint16_t *y10 = CVPixelBufferGetBaseAddressOfPlane(pb, 0);
        size_t ys10 = CVPixelBufferGetBytesPerRowOfPlane(pb, 0) / 2;
        for (int j = 0; j < gH; j++)
            for (int i = 0; i < gW; i++)
                y10[j*ys10 + i] = (uint16_t)((((i + idx*4) ^ j) & 0xFF) << 2);
        uint16_t *c10 = CVPixelBufferGetBaseAddressOfPlane(pb, 1);
        size_t cs10 = CVPixelBufferGetBytesPerRowOfPlane(pb, 1) / 2;
        for (int j = 0; j < gH/2; j++)
            for (size_t i = 0; i < cs10; i++) c10[j*cs10 + i] = 512;
        CVPixelBufferUnlockBaseAddress(pb, 0);
        return pb;
    }
    CVPixelBufferLockBaseAddress(pb, 0);
    uint8_t *y = CVPixelBufferGetBaseAddressOfPlane(pb, 0);
    size_t ys = CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
    for (int j = 0; j < gH; j++)
        for (int i = 0; i < gW; i++)
            y[j*ys + i] = (uint8_t)(((i + idx*4) ^ j) & 0xFF);
    uint8_t *c = CVPixelBufferGetBaseAddressOfPlane(pb, 1);
    size_t cs = CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
    memset(c, 128, cs * (gH/2));
    CVPixelBufferUnlockBaseAddress(pb, 0);
    return pb;
}

#pragma mark - 编码

typedef struct {
    int frames; double ms; double cpu; double sysCpu; Boolean hw; OSStatus hwPropStatus;
    CMVideoFormatDescriptionRef fmt; CFMutableArrayRef samples;
} EncResult;

static void encCallback(void *refcon, void *srcRefCon, OSStatus status,
                        VTEncodeInfoFlags flags, CMSampleBufferRef sbuf) {
    EncResult *r = (EncResult *)refcon;
    if (status != noErr || !sbuf) return;
    if (r->fmt == NULL)
        r->fmt = (CMVideoFormatDescriptionRef)CFRetain(CMSampleBufferGetFormatDescription(sbuf));
    if (r->samples && CFArrayGetCount(r->samples) < kFrames)
        CFArrayAppendValue(r->samples, sbuf);
    r->frames++;
}

static BOOL runEncode(CMVideoCodecType codec, Boolean requireHW, EncResult *out, OSStatus *err) {
    memset(out, 0, sizeof(*out));
    out->samples = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);

    NSDictionary *spec = @{
        (id)kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder : @YES,
        (id)kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder : requireHW ? @YES : @NO
    };
    VTCompressionSessionRef s = NULL;
    OSStatus st = VTCompressionSessionCreate(kCFAllocatorDefault, gW, gH, codec,
                                            (__bridge CFDictionaryRef)spec,
                                            NULL, NULL, encCallback,
                                            (void *)out, &s);
    if (st != noErr || !s) { *err = st; return NO; }

    VTSessionSetProperty(s, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
    if (g10bit) {
        VTSessionSetProperty(s, kVTCompressionPropertyKey_ProfileLevel,
                             kVTProfileLevel_HEVC_Main10_AutoLevel);
    }
    int32_t br = 12000000;
    CFNumberRef brn = CFNumberCreate(NULL, kCFNumberSInt32Type, &br);
    VTSessionSetProperty(s, kVTCompressionPropertyKey_AverageBitRate, brn);
    CFRelease(brn);

    CFTypeRef hwv = NULL;
    out->hwPropStatus = VTSessionCopyProperty(s, kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                                              kCFAllocatorDefault, &hwv);
    out->hw = (hwv && CFGetTypeID(hwv) == CFBooleanGetTypeID()) ? CFBooleanGetValue(hwv) : false;
    if (hwv) CFRelease(hwv);

    VTCompressionSessionPrepareToEncodeFrames(s);
    double t0 = nowMs(), c0 = cpuMs(), s0 = sysCPUms();
    for (int i = 0; i < kFrames; i++) {
        CVPixelBufferRef pb = makeFrame(i);
        if (!pb) break;
        VTCompressionSessionEncodeFrame(s, pb, CMTimeMake(i, 30), kCMTimeInvalid, NULL, NULL, NULL);
        CVPixelBufferRelease(pb);
    }
    VTCompressionSessionCompleteFrames(s, kCMTimeInvalid);
    out->ms = nowMs() - t0; out->cpu = cpuMs() - c0;
    out->sysCpu = (sysCPUms() >= 0 && s0 >= 0) ? sysCPUms() - s0 : -1;
    VTCompressionSessionInvalidate(s); CFRelease(s);
    return YES;
}

#pragma mark - 解码

typedef struct { int frames; double ms; double cpu; double sysCpu; } DecResult;

static void decCallback(void *refcon, void *srcRefCon, OSStatus status,
                        VTDecodeInfoFlags flags, CVImageBufferRef img,
                        CMTime pts, CMTime dur) {
    DecResult *r = (DecResult *)refcon;
    if (status == noErr && img) r->frames++;
}

// mode: 0=强制硬件, 1=关闭硬件加速（软件路径）
static int runDecode(CMVideoFormatDescriptionRef fmt, CFArrayRef samples, int mode,
                     DecResult *out, NSString **detail) {
    memset(out, 0, sizeof(*out));
    NSDictionary *spec = mode == 0
        ? @{ (id)kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder : @YES,
             (id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder : @YES }
        : @{ (id)kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder : @NO };
    NSDictionary *dest = @{
        (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferIOSurfacePropertiesKey : @{}
    };
    VTDecompressionSessionRef ds = NULL;
    VTDecompressionOutputCallbackRecord rec = { decCallback, (void *)out };
    OSStatus st = VTDecompressionSessionCreate(kCFAllocatorDefault, fmt,
                                               (__bridge CFDictionaryRef)spec,
                                               (__bridge CFDictionaryRef)dest,
                                               &rec, &ds);
    if (st != noErr || !ds) {
        if (detail) *detail = [NSString stringWithFormat:@"建会话失败 OSStatus=%d", (int)st];
        return -1;
    }
    CFTypeRef hwv = NULL;
    Boolean hw = false;
    if (VTSessionCopyProperty(ds, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                              kCFAllocatorDefault, &hwv) == noErr && hwv
        && CFGetTypeID(hwv) == CFBooleanGetTypeID())
        hw = CFBooleanGetValue(hwv);
    if (hwv) CFRelease(hwv);
    if (detail) *detail = [NSString stringWithFormat:@"UsingHW=%@", hw ? @"true" : @"false"];

    double t0 = nowMs(), c0 = cpuMs(), s0 = sysCPUms();
    for (CFIndex i = 0; i < CFArrayGetCount(samples); i++)
        VTDecompressionSessionDecodeFrame(ds, (CMSampleBufferRef)CFArrayGetValueAtIndex(samples, i),
                                          0, NULL, NULL);
    VTDecompressionSessionWaitForAsynchronousFrames(ds);
    out->ms = nowMs() - t0; out->cpu = cpuMs() - c0;
    out->sysCpu = (sysCPUms() >= 0 && s0 >= 0) ? sysCPUms() - s0 : -1;
    VTDecompressionSessionInvalidate(ds); CFRelease(ds);
    return hw ? 1 : 0;
}

#pragma mark - main

static const char *codecName(CMVideoCodecType c) {
    return c == kCMVideoCodecType_H264 ? "H.264" : "HEVC";
}
static const char *depthName(void) { return g10bit ? "10-bit" : "8-bit"; }

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        int ncases = 4;
        struct { CMVideoCodecType codec; int w, h; } cases[4] = {
            { kCMVideoCodecType_H264, 1920, 1080 },
            { kCMVideoCodecType_HEVC, 1920, 1080 },
            { kCMVideoCodecType_H264, 3840, 2160 },
            { kCMVideoCodecType_HEVC, 3840, 2160 },
        };
        // 用法: vcntest [h264|hevc] [w] [h] [frames]  —— 只跑单个 case（便于外部测 VCN 计数器差分）
        if (argc >= 2) {
            g10bit = (strcmp(argv[1], "hevc10") == 0);
            cases[0].codec = (strcmp(argv[1], "h264") == 0) ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC;
            if (argc >= 4) { cases[0].w = atoi(argv[2]); cases[0].h = atoi(argv[3]); }
            if (argc >= 5) kFrames = atoi(argv[4]);
            ncases = 1;
        } else {
            listCapabilities();
        }

        for (int ci = 0; ci < ncases; ci++) {
            gW = cases[ci].w; gH = cases[ci].h;
            printf("\n===== %s %s @ %dx%d, %d 帧 =====\n", codecName(cases[ci].codec), depthName(), gW, gH, kFrames);

            EncResult enc; OSStatus err = 0;
            if (!runEncode(cases[ci].codec, true, &enc, &err)) {
                printf("  硬件编码建会话失败 OSStatus=%d → 允许回退再试\n", (int)err);
                if (!runEncode(cases[ci].codec, false, &enc, &err)) {
                    printf("  编码不可用 OSStatus=%d\n", (int)err);
                    continue;
                }
            }
            printf("  编码  : %3d 帧 %8.1f ms → %7.1f fps | 本进程CPU %6.1f%% 整机CPU %6.0f%% | UsingHW=%s\n",
                   enc.frames, enc.ms, enc.frames/(enc.ms/1000.0),
                   enc.cpu/enc.ms*100.0, enc.sysCpu > 0 ? enc.sysCpu/enc.ms*100.0 : -1,
                   enc.hwPropStatus == noErr ? (enc.hw ? "true" : "false") : "n/a");

            DecResult dh, ds; NSString *dhDetail = nil, *dsDetail = nil;
            int hw = runDecode(enc.fmt, enc.samples, 0, &dh, &dhDetail);
            int sw = runDecode(enc.fmt, enc.samples, 1, &ds, &dsDetail);
            if (hw > 0)
                printf("  解码HW: %3d 帧 %8.1f ms → %7.1f fps | 本进程 %5.1f%% 整机 %6.0f%% (%s)\n",
                       dh.frames, dh.ms, dh.frames/(dh.ms/1000.0), dh.cpu/dh.ms*100.0,
                       dh.sysCpu > 0 ? dh.sysCpu/dh.ms*100.0 : -1, dhDetail.UTF8String);
            else
                printf("  解码HW: 不可用 (%s)\n", dhDetail.UTF8String);
            if (sw >= 0)
                printf("  解码SW: %3d 帧 %8.1f ms → %7.1f fps | 本进程 %5.1f%% 整机 %6.0f%% (%s)\n",
                       ds.frames, ds.ms, ds.frames/(ds.ms/1000.0), ds.cpu/ds.ms*100.0,
                       ds.sysCpu > 0 ? ds.sysCpu/ds.ms*100.0 : -1, dsDetail.UTF8String);

            if (hw > 0 && sw >= 0 && ds.ms > 0)
                printf("  → 加速比: 吞吐 x%.2f\n",
                       (dh.frames/(dh.ms/1000.0)) / (ds.frames/(ds.ms/1000.0)));

            if (enc.fmt) CFRelease(enc.fmt);
            if (enc.samples) CFRelease(enc.samples);
        }
        printf("\n==== done ====\n");
    }
    return 0;
}
