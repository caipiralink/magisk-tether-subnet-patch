# Tether Subnet Patch (Universal)

Magisk module that patches `PrivateAddressCoordinator` in the Android tethering APEX to fix the USB tethering subnet to `10.0.11.1/24` instead of a random `10.x.x.x` address.

## How it works

At install time, `customize.sh` disassembles the tethering JAR (`/apex/com.android.tethering/javalib/service-connectivity.jar`) using baksmali, patches the relevant smali, and reassembles it into the module overlay. On OTA update, `service.sh` detects a JAR change and automatically repatches.

## Requirements

- Magisk 24+
- arm64 device
- Android 13+ (API 33+)

## Tested on

- Google Pixel 8 (`shiba`)
- Android 16 (API 36), build `CP1A.260305.018`
- Security patch level `2026-03-05`
- Magisk `30.7:MAGISK:R`

Other arm64 Android 13+ devices may work, but have not been verified.

## Fixed address

| Interface | Address |
|-----------|---------|
| `ncm0` (phone) | `10.0.11.1/24` |
| PC (USB NCM) | `10.0.11.x/24` |

## Tools bundled

| Tool | Purpose |
|------|---------|
| `tools/baksmali.jar` | Disassemble dex |
| `tools/smali.jar` | Reassemble smali |
| `tools/zipbuilder.jar` | ZIP manipulation via DEX (replaces `zip` binary absent in Magisk busybox) |

## License

This project is licensed under the MIT License. See `LICENSE`.

Bundled third-party tool notices are listed in `THIRD_PARTY_NOTICES`.
