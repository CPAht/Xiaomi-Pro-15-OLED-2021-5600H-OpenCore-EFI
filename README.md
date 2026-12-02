# EFI — 小米笔记本 Pro 15 OLED 2021 · Ryzen 5 5600H · macOS Sequoia

OpenCore boot EFI for the **Xiaomi Notebook Pro 15 OLED 2021** (TM2107 / Timi A35S), AMD Ryzen 5 5600H, Renoir/Zen3, Radeon Renoir `0x1638`, 3456×2160 OLED.

**Fingerprint works too** — `10a5:9200` driven entirely from userland: `sudo` without a
password, lock-screen unlock, system auth dialogs. No kext, SIP stays on →
[macOS-FPC-Fingerprint](https://github.com/CPAht/macOS-FPC-Fingerprint) · [`06_Fingerprint_FPC/`](06_Fingerprint_FPC/).

> **⚠️ Disclaimer:** Reference EFI only. SMBIOS serial number, MLB, System UUID and ROM/MAC have been **removed (blank / zeroed)**. Generate your own valid SMBIOS for MacBookPro16,2 before booting; do not reuse any serial/UUID/ROM from this repo.

## Hardware

| Component | Detail |
|---|---|
| Laptop | 小米笔记本 Pro 15 OLED 2021, TM2107 / Timi A35S |
| CPU | AMD Ryzen 5 5600H (Renoir, Zen3, 6C/12T) |
| iGPU | AMD Radeon Renoir Graphics, device `0x1638`, DCN 2.1, VRAM 2GB, Metal 3 |
| Panel | eDP OLED 3456×2160@60, 10 bpc |
| RAM | 16GB |
| Storage | NVMe (IM N4PA 1TB) |
| Fingerprint | FPC 1022 `10a5:9200`, USB — driven from userland (no kext) |
| Wi‑Fi / BT | Intel AX210 (Wi‑Fi 6E) + Intel Bluetooth |
| SMBIOS | MacBookPro16,2 (spoofed; serials blank) |
| Tested OS | macOS 15.8.3 (Sequoia, build 24H241) |

## Hardware → Feature → Driver mapping

| Hardware | Working feature | Kext / SSDT / config |
|---|---|---|
| **CPU** R5 5600H (Renoir) | CPU power management, SMC temp/freq, `plugin-type=1` | SMCProcessorAMD 1.0.4 · SSDT-PLUG-ALT · X86PlatformPlugin |
| CPU | AMD CPU name spoof, core/topology patches, MCE reporter off | RestrictEvents 1.1.7 · algrey/XLNC CPUID & commpage patches · AppleMCEReporterDisabler |
| **iGPU** Radeon Renoir `0x1638` | Graphics acceleration, Metal 3, internal framebuffer | NootedRed 1.3.4 (upstream build) · Lilu 1.7.3 · FeatureUnlock 1.1.9 |
| iGPU | Internal panel EDID override | DeviceProperties `AAPL00,override-no-connect` on `PciRoot(0x1)/Pci(0x8,0x1)/Pci(0x0,0x0)` |
| **OLED panel** | Brightness slider, AUX nits backlight path | NootedRed AUX nits · SSDT-PNLF · boot-arg `-NRedOLED` |
| Brightness hotkeys | Fn brightness keys | BrightnessKeys 1.0.4 · SSDT-PNLF |
| **Ambient light sensor** AMD SFH `1022:15e4` | ALS / auto-brightness input | AMDSFHLightSensor 1.0.0 · AMDSFHALSPlugin 1.0.0 · SSDT-ALS0 |
| **Audio** Family 17h HD Audio | Speakers, mic, headphone jack | AppleALC 1.9.9 · `layout-id = 13` (`0x0d000000`) on `PciRoot(0x1)/Pci(0x8,0x1)/Pci(0x0,0x6)` |
| **Wi‑Fi** Intel AX210 | Wireless network (itlwm) | AirportItlwm-Sequoia 2.4.0 (Sequoia branch, macOS 15) |
| **Bluetooth** Intel AX210 | Bluetooth mice/keyboards/audio | IntelBluetoothFirmware 2.5.3 · IntelBTPatcher 2.5.3 · BlueToolFixup 2.7.6 |
| **Keyboard** PS/2 | Built-in keyboard, Fn keys | VoodooPS2Controller 2.3.8 (`VoodooPS2Keyboard`) |
| **Touchpad** I2C | Pointer, gestures, trackpad buttons | VoodooI2C 2.9.1 · VoodooGPIO 1.1 · VoodooI2CHID 1.0 · VoodooInput 1.1.7 · `VoodooPS2Trackpad` / `VoodooPS2Mouse` fallback |
| **Battery** EC | Capacity, charging state, SMC battery keys | VirtualSMC 1.3.9 · SMCBatteryManager 1.3.9 (built-in `SSDT-BATC.dsl`) |
| **USB** controller | Port mapping, USB power properties | USBMap 1.1 (USBToolBox) · SSDT-USBX |
| **Embedded controller / SMBus** | EC and SBUS power resources | SSDT-EC · SSDT-MCHC-SBUS |
| **Sleep / wake** | Wake-source whitelist (lid open / power button only) | SSDT-GPRW (+`.dsl`) · GPRW→XPRW rename · SSDT-XOSI |
| SMC integrity | Forged SMC identifier | ForgedInvariant 1.6.0 |
| **Fingerprint** FPC 1022 `10a5:9200` | sudo without password, lock-screen unlock, system auth dialog autofill | Userland stack (IOKit + TLS1.2-PSK + PAM + Accessibility) — **no kext, no SIP disable** · [macOS-FPC-Fingerprint](https://github.com/CPAht/macOS-FPC-Fingerprint) |
| Boot layer | OpenCore load, HFS+ support, NVRAM reset entry, shell tool | OpenCore.efi · OpenRuntime.efi · HfsPlus.efi · ResetNvramEntry.efi · OpenShell.efi |

## Verified capabilities

What is actually working on this machine (tested on 15.8.3, build 24H241):

| Capability | Status | Notes |
|---|---|---|
| iGPU acceleration, Metal 3 | ✅ | NootedRed 1.3.4 (upstream, no out-of-tree patches) |
| OLED brightness slider + Fn keys | ✅ | AUX nits path, `-NRedOLED`, SSDT-PNLF |
| Ambient light sensor | ✅ | AMDSFHLightSensor + AMDSFHALSPlugin + SSDT-ALS0 |
| Audio: speakers, headphone jack | ✅ | AppleALC, `layout-id = 13` |
| Wi‑Fi (itlwm) | ✅ | AirportItlwm-Sequoia 2.4.0 |
| Bluetooth + post-wake recovery | ✅ | IntelBluetoothFirmware/Patcher 2.5.3 + BlueToolFixup 2.7.6 |
| Keyboard / I2C touchpad | ✅ | VoodooPS2 2.3.8 + VoodooI2C 2.9.1 |
| Battery, SMC keys | ✅ | VirtualSMC + SMCBatteryManager |
| S3 sleep, wake on lid | ✅ | SSDT-GPRW wake whitelist, `darkwake=0` |
| **Fingerprint — sudo without password** | ✅ | userland PAM module; genuine 0.60–0.85 vs impostor 0.25–0.38 |
| **Fingerprint — lock-screen unlock** | ✅ | AX focus check + CGEvent injection, verified end-to-end |
| **Fingerprint — system auth dialogs** | 🟡 | whitelist only (SecurityAgent, Finder, System Settings, Installer, Disk Utility); self-drawn password fields are out of reach |
| VCN hardware video decode | ❌ | not enabled on this build (option: `xwe86/NootedRed-dev`, untested here) |
| Built-in microphone array | 🟡 | local `AMDMicrophoneContinuity.kext`; long-recording stability not re-verified |
| HDMI audio | ❓ | needs an external display to verify |

Legend: ✅ verified · 🟡 works with conditions · ❌ not working · ❓ untested.

## Fingerprint (FPC 1022 · `10a5:9200`) — userland only

This laptop has a Fingerprint Cards module on USB. There is **no Touch ID / Secure
Enclave**, and the sensor is tiny (112×88 @508dpi, 5.6×4.4 mm), so nothing off the
shelf drives it. The working stack lives in a separate repo:
**[CPAht/macOS-FPC-Fingerprint](https://github.com/CPAht/macOS-FPC-Fingerprint)**.

| Layer | What it does |
|---|---|
| `fpccap` | IOKit USB + TLS 1.2-PSK session, captures one 112×88 frame per touch |
| `fpcd` | root daemon: template library, token issuing, adaptive learning, password delivery |
| `pam_fpc.so` | `/etc/pam.d/sudo_local` → `auth sufficient`, fingerprint or password |
| `FpcUnlock.app` | lock screen + whitelisted auth dialogs (Accessibility + CGEvent) |
| vault | AES-256 sparsebundle at `/private/var/db/fpctid`, templates and login password |

Install (3 commands, no kext, SIP stays on):

```bash
git clone https://github.com/CPAht/macOS-FPC-Fingerprint.git
cd macOS-FPC-Fingerprint
sudo ./install.sh
```

Then: `sudo -k; sudo -v` should ask for a finger instead of a password, and
`⌃⌘Q` + touch unlocks the screen.

Notes:

- Matching is normalized cross-correlation (±36 px / ±16° coarse, 0.5° refine),
  threshold 0.52 — minutiae matching cannot work at this sensor size
  (`bozorth3` needs ≥10 minutiae, this sensor yields 4).
- GUI admin dialogs (`SecurityAgent`) still require the password: the password is
  collected **before** PAM is called (`use_first_pass`), so a PAM module cannot
  intercept it. Scripts that used to pop that dialog now go through `sudo` instead.
- Rebuilding `FpcUnlock.app` changes its adhoc cdhash and invalidates the
  Accessibility grant — always reinstall with `./build-unlock.sh`.

## Boot-args

```
-FIPeriodic itlwm_he=1 -btlfxallowanyaddr -btlfxboardid -NRedOLED darkwake=0
```

## Kext list & upstream

| Kext | Version | Upstream | License |
|---|---|---|---|
| Lilu | 1.7.3 | [acidanthera/Lilu](https://github.com/acidanthera/Lilu) | See upstream |
| VirtualSMC | 1.3.9 | [acidanthera/VirtualSMC](https://github.com/acidanthera/VirtualSMC) | See upstream |
| SMCBatteryManager | 1.3.9 | [acidanthera/VirtualSMC](https://github.com/acidanthera/VirtualSMC) | See upstream |
| SMCProcessorAMD | 1.0.4 | [lorys89/SMCProcessorAMD](https://github.com/lorys89/SMCProcessorAMD) | See upstream |
| NootedRed | 1.3.4 | [ChefKissInc/NootedRed](https://github.com/ChefKissInc/NootedRed) | See upstream |
| AppleALC | 1.9.9 | [acidanthera/AppleALC](https://github.com/acidanthera/AppleALC) | See upstream |
| FeatureUnlock | 1.1.9 | [acidanthera/FeatureUnlock](https://github.com/acidanthera/FeatureUnlock) | See upstream |
| RestrictEvents | 1.1.7 | [acidanthera/RestrictEvents](https://github.com/acidanthera/RestrictEvents) | See upstream |
| BrightnessKeys | — | [acidanthera/BrightnessKeys](https://github.com/acidanthera/BrightnessKeys) | See upstream |
| BlueToolFixup | 2.7.6 | [acidanthera](https://github.com/acidanthera) (binary release) | See upstream |
| IntelBTPatcher | 2.5.3 | [zxystd/IntelBTPatcher](https://github.com/zxystd/IntelBTPatcher) | See upstream |
| IntelBluetoothFirmware | 2.5.3 | [zxystd/IntelBluetoothFirmware](https://github.com/zxystd/IntelBluetoothFirmware) | See upstream |
| ForgedInvariant | 1.6.0 | [ChefKissInc/ForgedInvariant](https://github.com/ChefKissInc/ForgedInvariant) | See upstream |
| AirportItlwm (Sequoia) | 2.4.0 | [zxystd/itlwm](https://github.com/zxystd/itlwm) | See upstream |
| VoodooGPIO / VoodooI2C / VoodooI2CHID / VoodooInput | 2.9.1 / 1.0 | [alexandred/VoodooI2C](https://github.com/alexandred/VoodooI2C) | See upstream |
| VoodooPS2Controller | 2.3.8 | [acidanthera](https://github.com/acidanthera) | See upstream |
| AMDSFHALSPlugin / AMDSFHLightSensor | 1.0.0 | Local build (no public upstream) | — |
| USBMap | 1.1 | [USBToolBox/kext](https://github.com/USBToolBox/kext) | See upstream |
| AppleMCEReporterDisabler | — | Community (XLNC) | See upstream |

> No WhateverGreen, no NVMeFix, no HibernationFixup in this setup.

## License & attribution

- This repository packages only the OpenCore configuration, ACPI SSDTs and prebuilt kext binaries for reference. All kext copyrights and trademarks belong to their respective authors.
- Each kext's license (LGPL / BSD / MIT / GPL as applicable) is defined in its upstream repository linked above; this repo does not bundle the upstream LICENSE files.
- The bundled NootedRed 1.3.4 is a clean build from the upstream ChefKissInc master (no out-of-tree patches); see the upstream repository for the canonical source.

## ACPI SSDTs

`SSDT-ALS0` (ALS), `SSDT-EC` (embedded controller), `SSDT-GPRW` (+`.dsl`, wake-source GPRW/XPRW stub), `SSDT-MCHC-SBUS`, `SSDT-PLUG-ALT` (CPU plugin), `SSDT-PNLF` (+`.dsl`, backlight), `SSDT-USBX` (USB power), `SSDT-XOSI` (`_OSI` override).

## Drivers / Tools

- Drivers: `HfsPlus.efi`, `OpenRuntime.efi`, `ResetNvramEntry.efi`
- Tools: `OpenShell.efi`

## Status & known notes

- OLED brightness works through the AUX nits path; `-NRedOLED` forces `supportsAUX` on.
- S3/AC sleep wake-on-lid verified once after a long AC sleep on 15.8.3; long-inactive GPU black-screen recovery on Renoir remains the main risk and is not fully resolved upstream.
- NootedRed here tracks the clean upstream master; the earlier out-of-tree wake-probe hook and its `-NRedDarkWakeFix` / `-NRedDPDelay` boot-args have been removed.
- Audio, Wi‑Fi (itlwm), Bluetooth, keyboard, I2C touchpad, light sensor and battery are wired up.
- **Fingerprint works**: sudo passwordless, lock-screen unlock and whitelisted auth dialogs,
  via [macOS-FPC-Fingerprint](https://github.com/CPAht/macOS-FPC-Fingerprint) — userland,
  no kext, SIP untouched. See `06_Fingerprint_FPC/`.
- Fingerprint is **not** available before login (FileVault pre-boot) and cannot fill the
  GUI admin password dialog — see the fingerprint repo's README for why.

## Before you use this

1. Generate your own SMBIOS (SystemSerialNumber, MLB, SystemUUID, ROM) for MacBookPro16,2 with a valid checker and fill `PlatformInfo → Generic`.
2. Review `config.plist` — PCI layout, USB map, audio layout-id and kext order are machine-specific.
3. Do not reuse any serial/UUID/ROM from this repository.
