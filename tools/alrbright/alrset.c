// alrset —— 读写内屏亮度（DisplayServices 私有 API，走系统亮度通道，不碰 IODisplayParameters）
// 用法: alrset            读当前亮度
//       alrset 0.42       设到 0.42（系统自带 ~1s 渐变）
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <unistd.h>
#include <ApplicationServices/ApplicationServices.h>

int main(int argc, char **argv) {
    void *h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen DisplayServices 失败: %s\n", dlerror()); return 1; }
    int (*getB)(uint32_t, float *) = dlsym(h, "DisplayServicesGetBrightness");
    int (*setB)(uint32_t, float) = dlsym(h, "DisplayServicesSetBrightness");
    if (!getB || !setB) { fprintf(stderr, "找不到亮度符号\n"); return 1; }

    CGDirectDisplayID did = CGMainDisplayID();
    float b = -1;
    if (getB(did, &b) != 0) { fprintf(stderr, "读取亮度失败\n"); return 1; }
    if (argc < 2) { printf("%.4f\n", b); return 0; }

    float t = (float)atof(argv[1]);
    if (t < 0) t = 0; if (t > 1) t = 1;
    if (setB(did, t) != 0) { fprintf(stderr, "设置亮度失败\n"); return 1; }
    printf("%.4f\n", t);
    return 0;
}
