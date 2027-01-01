// alscct — 本机「色温通道」原型工具
//   read   : 读 AMD SFH 照度(lux) + 用摄像头估算环境光 CCT（色温）
//   apply  : 按给定 CCT 调整内屏白点（逐通道 gamma 增益，linear light）
//   reset  : 还原 gamma 表
//   auto   : 采一次 CCT 并直接应用（可配 --interval 循环）
//
// 编译： clang -O2 -fobjc-arc -o alscct alscct.m -framework Foundation -framework AVFoundation -framework CoreMedia -framework CoreGraphics -framework IOKit -framework CoreVideo
//
// 说明：摄像头路径需要「相机」权限（TCC）；lux 路径不需要任何权限。

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <IOKit/IOKitLib.h>
#include <math.h>
#include <stdio.h>

#pragma mark - IOKit: 读 SFH ALS 的 lux 属性

static int readALSLux(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault,
                                                  IOServiceMatching("com_amdsfh_als"));
    if (!svc) return -1;
    CFTypeRef v = IORegistryEntryCreateCFProperty(svc, CFSTR("Ampersand,Lux"),
                                                  kCFAllocatorDefault, 0);
    int lux = -1;
    if (v && CFGetTypeID(v) == CFNumberGetTypeID()) {
        long long n = 0;
        CFNumberGetValue((CFNumberRef)v, kCFNumberLongLongType, &n);
        lux = (int)n;
    }
    if (v) CFRelease(v);
    IOObjectRelease(svc);
    return lux;
}

#pragma mark - CCT <-> xy <-> 线性 sRGB

static void cctToXY(double T, double *x, double *y) {
    double xx;
    if (T <= 4000.0)
        xx = -0.2661239e9/(T*T*T) - 0.2343589e6/(T*T) + 0.8776956e3/T + 0.179910;
    else
        xx = -3.0258469e9/(T*T*T) + 2.1070379e6/(T*T) + 0.2226347e3/T + 0.240390;
    double yy;
    if (T <= 2222.0)
        yy = -1.1063814*xx*xx*xx - 1.34811020*xx*xx + 2.18555832*xx - 0.20219683;
    else if (T <= 4000.0)
        yy = -0.9549476*xx*xx*xx - 1.37418593*xx*xx + 2.09137015*xx - 0.16748867;
    else
        yy =  3.0817580*xx*xx*xx - 5.87338670*xx*xx + 3.75112997*xx - 0.37001483;
    *x = xx; *y = yy;
}

// 由 CCT 求白点在 sRGB 基色下的线性 RGB 增益（已归一化到 max=1，避免削顶）
static void cctToGains(double T, double *gr, double *gg, double *gb) {
    double x, y;
    cctToXY(T, &x, &y);
    double X = x / y, Y = 1.0, Z = (1.0 - x - y) / y;
    double r =  3.2404542*X - 1.5371385*Y - 0.4985314*Z;
    double g = -0.9692660*X + 1.8760108*Y + 0.0415560*Z;
    double b =  0.0556434*X - 0.2040259*Y + 1.0572252*Z;
    if (r < 0) r = 0; if (g < 0) g = 0; if (b < 0) b = 0;
    double m = fmax(r, fmax(g, b));
    if (m <= 0) { *gr = *gg = *gb = 1.0; return; }
    *gr = r/m; *gg = g/m; *gb = b/m;
}

// sRGB 平均色 -> xy -> CCT（McCamy）；同时给出 (x,y) 供诊断
static double rgbToCCT(double r, double g, double b, double *ox, double *oy) {
    double X = 0.4124564*r + 0.3575761*g + 0.1804375*b;
    double Y = 0.2126729*r + 0.7151522*g + 0.0721750*b;
    double Z = 0.0193339*r + 0.1191920*g + 0.9503041*b;
    double s = X + Y + Z;
    if (s <= 0) { if (ox) *ox = 0; if (oy) *oy = 0; return -1; }
    double x = X/s, y = Y/s;
    if (ox) *ox = x; if (oy) *oy = y;
    double n = (x - 0.3320) / (0.1858 - y);
    return 449.0*n*n*n + 3525.0*n*n + 6823.3*n + 5520.33;
}

#pragma mark - 显示：逐通道 gamma 白点

static CGDirectDisplayID builtinDisplay(void) {
    CGDirectDisplayID ds[8]; uint32_t n = 0;
    if (CGGetOnlineDisplayList(8, ds, &n) != kCGErrorSuccess) return 0;
    for (uint32_t i = 0; i < n; i++)
        if (CGDisplayIsBuiltin(ds[i])) return ds[i];
    return n ? ds[0] : 0;
}

static int applyGains(CGDirectDisplayID did, double gr, double gg, double gb) {
    const int N = 256;
    CGGammaValue rt[256], gt[256], bt[256];
    const double inv = 1.0/2.2;   // display gamma 2.2
    for (int i = 0; i < N; i++) {
        double v = (double)i / (N - 1);
        rt[i] = v * pow(gr, inv);
        gt[i] = v * pow(gg, inv);
        bt[i] = v * pow(gb, inv);
    }
    CGError e = CGSetDisplayTransferByTable(did, N, rt, gt, bt);
    if (e != kCGErrorSuccess) {
        fprintf(stderr, "CGSetDisplayTransferByTable failed: %d\n", e);
        return 0;
    }
    return 1;
}

static int resetGamma(CGDirectDisplayID did) {
    const int N = 256;
    CGGammaValue t[256];
    for (int i = 0; i < N; i++) t[i] = (double)i / (N - 1);
    CGError e = CGSetDisplayTransferByTable(did, N, t, t, t);
    if (e != kCGErrorSuccess) {
        fprintf(stderr, "reset failed: %d\n", e);
        return 0;
    }
    return 1;
}

#pragma mark - 摄像头取一帧

@interface FrameGrabber : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property (nonatomic, strong) AVCaptureSession *session;
@property (atomic) BOOL got;
@property (atomic) double meanR, meanG, meanB;
@property (atomic) int samples;
@end

@implementation FrameGrabber
- (void)captureOutput:(AVCaptureOutput *)out
didOutputSampleBuffer:(CMSampleBufferRef)sbuf
       fromConnection:(AVCaptureConnection *)conn {
    if (self.got) return;
    CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sbuf);
    if (!pb) return;
    CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    size_t w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb);
    size_t stride = CVPixelBufferGetBytesPerRow(pb);
    uint8_t *base = (uint8_t *)CVPixelBufferGetBaseAddress(pb);
    OSType fmt = CVPixelBufferGetPixelFormatType(pb);
    double sr = 0, sg = 0, sb = 0; long cnt = 0;
    size_t stepX = w > 320 ? w/320 : 1, stepY = h > 240 ? h/240 : 1;
    for (size_t y = 0; y < h; y += stepY) {
        uint8_t *row = base + y*stride;
        for (size_t x = 0; x < w; x += stepX) {
            int R, G, B;
            if (fmt == kCVPixelFormatType_32BGRA) {
                uint8_t *p = row + x*4; B = p[0]; G = p[1]; R = p[2];
            } else if (fmt == kCVPixelFormatType_32ARGB || fmt == kCVPixelFormatType_32ABGR) {
                uint8_t *p = row + x*4; R = p[1]; G = p[2]; B = p[3];
            } else { // 422 / yuv 等：不处理
                CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
                self.got = YES; return;
            }
            double luma = 0.2126*R + 0.7152*G + 0.0722*B;
            // 丢过暗/过曝像素，减少噪声与截顶
            if (luma < 8 || R > 250 || G > 250 || B > 250) continue;
            sr += R; sg += G; sb += B; cnt++;
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    if (cnt > 0) {
        self.meanR = sr/cnt; self.meanG = sg/cnt; self.meanB = sb/cnt;
        self.samples = (int)cnt;
    }
    self.got = YES;
}
@end

static int grabFrame(NSString *deviceName, double *r, double *g, double *b,
                     double *px, double *py, int *nsamples) {
    AVCaptureDevice *dev = nil;
    NSArray<AVCaptureDevice *> *devs =
        [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:@[
            AVCaptureDeviceTypeBuiltInWideAngleCamera,
            AVCaptureDeviceTypeExternal
        ] mediaType:AVMediaTypeVideo position:AVCaptureDevicePositionUnspecified].devices;

    for (AVCaptureDevice *d in devs) {
        if (!deviceName || [d.localizedName containsString:deviceName]) { dev = d; break; }
    }
    if (!dev) { fprintf(stderr, "未找到摄像头\n"); return 0; }

    AVCaptureDeviceInput *in = [AVCaptureDeviceInput deviceInputWithDevice:dev error:nil];
    if (!in) { fprintf(stderr, "打开摄像头失败（权限？）\n"); return 0; }

    FrameGrabber *fg = [FrameGrabber new];
    fg.session = [AVCaptureSession new];
    fg.session.sessionPreset = AVCaptureSessionPresetLow;
    if ([fg.session canAddInput:in]) [fg.session addInput:in];

    AVCaptureVideoDataOutput *out = [AVCaptureVideoDataOutput new];
    out.videoSettings = @{ (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA) };
    out.alwaysDiscardsLateVideoFrames = YES;
    [out setSampleBufferDelegate:fg queue:dispatch_queue_create("alscct.frame", NULL)];
    if ([fg.session canAddOutput:out]) [fg.session addOutput:out];

    [fg.session startRunning];

    // 需要预热：UVC 首帧常是全黑/过暗，AWB 也要几帧才收敛
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6.0];
    while (!fg.got && [deadline timeIntervalSinceNow] > 0)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    if (fg.got) { // 再等一会，让自动曝光/白平衡收敛后重采
        usleep(700000);
        fg.got = NO;
        deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
        while (!fg.got && [deadline timeIntervalSinceNow] > 0)
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    [fg.session stopRunning];

    if (fg.samples == 0) { fprintf(stderr, "取帧失败\n"); return 0; }
    double R = fg.meanR/255.0, G = fg.meanG/255.0, B = fg.meanB/255.0;
    // 去相机 sRGB 编码，换到线性（粗略 2.2）
    double rl = pow(R, 2.2), gl = pow(G, 2.2), bl = pow(B, 2.2);
    *r = R; *g = G; *b = B;
    *nsamples = fg.samples;
    double cct = rgbToCCT(rl, gl, bl, px, py);
    return (int)llround(cct);
}

#pragma mark - main

static void usage(void) {
    fprintf(stderr,
      "用法: alscct <read|apply|auto|reset> [选项]\n"
      "  read   打印 ALS lux 与摄像头估算的 CCT\n"
      "  apply  --cct 4500        直接把白点设成 4500K\n"
      "  auto   [--interval 60]   采一次 CCT 并应用，循环（Ctrl-C 结束）\n"
      "         [--camera 名字]    指定摄像头（默认第一个）\n"
      "         [--amp 3.0]        偏离 D65 的放大倍数（相机 AWB 会压缩色偏）\n"
      "         [--trim 0]         固定暖侧偏移（mired，越大越暖）\n"
      "         [--alpha 0.35]     EMA 平滑系数（越小越稳、越慢）\n"
      "  reset  还原 gamma 表\n");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) { usage(); return 2; }
        NSString *cmd = @(argv[1]);

        NSString *camera = nil;
        double fixedCCT = 0, interval = 0, amp = 3.0, trim = 0.0, alpha = 0.35;
        for (int i = 2; i < argc; i++) {
            NSString *a = @(argv[i]);
            if ([a isEqualToString:@"--cct"] && i+1 < argc) fixedCCT = atof(argv[++i]);
            else if ([a isEqualToString:@"--interval"] && i+1 < argc) interval = atof(argv[++i]);
            else if ([a isEqualToString:@"--camera"] && i+1 < argc) camera = @(argv[++i]);
            else if ([a isEqualToString:@"--amp"] && i+1 < argc) amp = atof(argv[++i]);
            else if ([a isEqualToString:@"--trim"] && i+1 < argc) trim = atof(argv[++i]);
            else if ([a isEqualToString:@"--alpha"] && i+1 < argc) alpha = atof(argv[++i]);
        }

        CGDirectDisplayID did = builtinDisplay();
        if (!did) { fprintf(stderr, "找不到内屏\n"); return 1; }

        if ([cmd isEqualToString:@"read"]) {
            int lux = readALSLux();
            printf("ALS lux : %d\n", lux);
            double R,G,B,px,py; int ns = 0;
            int cct = grabFrame(camera, &R, &G, &B, &px, &py, &ns);
            if (cct <= 0) { printf("camera  : 不可用/未授权\n"); return 1; }
            printf("camera  : mean RGB = %.3f %.3f %.3f (%d px)\n", R, G, B, ns);
            printf("          chromaticity x=%.4f y=%.4f\n", px, py);
            printf("          CCT ≈ %d K\n", cct);
            printf("display : id=%u builtin\n", did);
            return 0;
        }

        if ([cmd isEqualToString:@"apply"]) {
            if (fixedCCT < 1500 || fixedCCT > 12000) { usage(); return 2; }
            double gr, gg, gb;
            cctToGains(fixedCCT, &gr, &gg, &gb);
            printf("target CCT %.0fK -> gains R=%.4f G=%.4f B=%.4f\n", fixedCCT, gr, gg, gb);
            if (!applyGains(did, gr, gg, gb)) return 1;
            CGGammaValue rr[256], rg[256], rb[256]; uint32_t n = 256;
            if (CGGetDisplayTransferByTable(did, n, rr, rg, rb, &n) == kCGErrorSuccess)
                printf("readback: R[128]=%.4f G[128]=%.4f B[128]=%.4f\n", rr[128], rg[128], rb[128]);
            return 0;
        }

        if ([cmd isEqualToString:@"reset"]) {
            if (!resetGamma(did)) return 1;
            printf("gamma reset\n");
            return 0;
        }

        if ([cmd isEqualToString:@"auto"]) {
            // 相机自动白平衡会把画面拉回中性，因此「绝对 CCT」不可信、但「偏离方向和幅度」可用：
            // 在 mired(倒数色温) 空间里，以 D65 为原点放大 amp 倍，再叠加 trim 偏移，最后做 EMA 平滑，
            // 把结果限制在 2700K~6500K（只往暖侧走，模拟 True Tone 的行为）。
            const double miredD65 = 1e6 / 6504.0;
            double state = miredD65;   // 平滑后的目标（mired）
            double lastApplied = -1;
            do {
                int lux = readALSLux();
                double R,G,B,px,py; int ns = 0;
                int cct = grabFrame(camera, &R, &G, &B, &px, &py, &ns);
                if (cct <= 0) { fprintf(stderr, "取帧失败\n"); return 1; }
                double miredMeasured = 1e6 / (double)cct;
                double miredTarget = miredD65 + amp*(miredMeasured - miredD65) + trim;
                if (miredTarget < 153.8) miredTarget = 153.8;   // 6500K
                if (miredTarget > 370.4) miredTarget = 370.4;    // 2700K
                state = alpha*miredTarget + (1.0-alpha)*state;
                double target = 1e6 / state;
                if (lastApplied < 0 || fabs(state - lastApplied) > 2.0) {
                    double gr, gg, gb;
                    cctToGains(target, &gr, &gg, &gb);
                    applyGains(did, gr, gg, gb);
                    lastApplied = state;
                    printf("[%s] lux=%d CCT实测=%dK (%.1f mired) -> 目标 %.0fK (%.1f mired) gains %.4f/%.4f/%.4f\n",
                           NSDate.date.description.UTF8String, lux, cct, miredMeasured,
                           target, state, gr, gg, gb);
                    fflush(stdout);
                } else {
                    printf("[%s] lux=%d CCT实测=%dK -> 变化不足 2 mired，保持\n",
                           NSDate.date.description.UTF8String, lux, cct);
                    fflush(stdout);
                }
                if (interval <= 0) break;
                sleep((unsigned)interval);
            } while (1);
            return 0;
        }

        usage();
        return 2;
    }
}
