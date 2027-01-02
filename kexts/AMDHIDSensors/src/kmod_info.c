/*
 * kmod_info：不经过 Xcode 的 kext target，手工提供 kmod_info 结构。
 * 布局与系统里现有 kext（AMDMicrophoneContinuity）的 _kmod_info 完全一致：
 *   name@+0x10, version@+0x50, start@+0xB4, stop@+0xBC（pack(4) 布局，见 mach/kmod.h）
 * start/stop 只在 kext 自带 kmod 主函数时才需要做事；本 kext 是纯 IOKit 个性匹配型，
 * 因此两者直接返回 KERN_SUCCESS。
 */
#include <mach/kmod.h>

static kern_return_t alsKmodStart(kmod_info_t *ki, void *data)
{
    (void)ki; (void)data;
    return KERN_SUCCESS;
}

static kern_return_t alsKmodStop(kmod_info_t *ki, void *data)
{
    (void)ki; (void)data;
    return KERN_SUCCESS;
}

kmod_info_t kmod_info = {
    0,                          /* next */
    KMOD_INFO_VERSION,          /* info_version */
    (uint32_t)-1,               /* id */
    { "com.cpaht.AMDHIDSensors" },
    { "1.0.0" },
    -1,                         /* reference_count */
    0,                          /* reference_list */
    0,                          /* address */
    0,                          /* size */
    0,                          /* hdr_size */
    alsKmodStart,
    alsKmodStop,
};
