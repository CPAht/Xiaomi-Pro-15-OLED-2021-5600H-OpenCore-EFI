// 走 IOKit 正规通路设置内屏亮度：IODisplayConnect -> IODisplaySetFloatParameter(kIODisplayBrightnessKey)
// 相比 DisplayServices 私有 API，这条路径会把值提交给 AppleBacklight 参数处理器（"commit"），
// 不会被驱动自身的 probe/restore 拉回启动时亮度。
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/graphics/IOGraphicsLib.h>

static io_service_t findDisplay(void) {
    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IODisplayConnect"), &it) != KERN_SUCCESS)
        return 0;
    io_service_t s = IOIteratorNext(it);
    IOObjectRelease(it);
    return s;
}

int main(int argc, char **argv) {
    io_service_t disp = findDisplay();
    if (!disp) { fprintf(stderr, "找不到 IODisplayConnect\n"); return 1; }
    float cur = 0;
    CFTypeRef key = CFSTR(kIODisplayBrightnessKey);
    if (IODisplayGetFloatParameter(disp, 0, key, &cur) != kIOReturnSuccess) {
        fprintf(stderr, "读亮度失败\n"); return 1;
    }
    if (argc < 2) { printf("%.4f\n", cur); return 0; }
    float t = (float)atof(argv[1]);
    if (t < 0) t = 0; if (t > 1) t = 1;
    if (IODisplaySetFloatParameter(disp, 0, key, t) != kIOReturnSuccess) {
        fprintf(stderr, "写亮度失败\n"); return 1;
    }
    printf("%.4f\n", t);
    return 0;
}
