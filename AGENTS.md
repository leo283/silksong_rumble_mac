# AGENTS.md

Notes for AI coding agents (and humans) working on SilkRumble.

## What this is

A BepInEx 5 plugin + a small Swift dylib that make controller rumble work in
Hollow Knight: Silksong on macOS. It is built and tested for an **Xbox Wireless
Controller over Bluetooth on Apple Silicon Macs**. Other controllers (PlayStation
included) use a CoreHaptics fallback that is not tested on hardware.

## Layout

| File | Role |
| --- | --- |
| `plugin/Plugin.cs` | Harmony postfix on `PlatformVibrationHelper.UpdateVibration`; reads `GamepadVibrationMixer.CurrentValues`, applies `Strength`/`Curve`, calls the dylib. |
| `plugin/SilkRumble.csproj` | Builds against the game's DLLs and copies the output into `BepInEx/plugins/SilkRumble/`. |
| `native/SilkRumble.swift` | `silkrumble_init/set/stop`. Xbox (vendor 0x045E, Bluetooth): HID output report 0x03. Everything else: `GCController.haptics` + CoreHaptics. |
| `native/build.sh` | Builds and ad-hoc signs the arm64 dylib. |

## Build

```sh
sh native/build.sh
cd plugin && dotnet build -c Release
```

Testing needs the game, BepInEx and a real controller; there are no automated tests.

## Rules

- Keep it minimal. The owner deliberately removed debug tools, test programs and
  diagnostics; don't add them back unless asked.
- Don't commit build output (`native/build/`, `plugin/bin/`, `plugin/obj/`) or game files.
- Gotchas:
  - The `IOHIDManager` must stay alive, or `IOHIDDeviceSetReport` fails.
  - Bluetooth Xbox pads accept about one report per 50 ms; each report lasts 0.5 s and
    held rumble is re-sent every 0.3 s.
  - Controllers reject CoreHaptics' advanced player (`NSCocoaErrorDomain 4097`); use a
    plain player and change intensity live.
  - `silkrumble_stop` is synchronous on purpose (called on quit and from `atexit`).
  - Launching from Terminal without `steam_appid.txt` (1030300) makes Steam restart the
    game without mods.

## Releases

The release zip is meant to be unzipped into the game folder (next to the `.app`):
`run_bepinex.sh`, `libdoorstop.dylib`, `changelog.txt`, `BepInEx/core/` (BepInEx
5.4.23.6, MIT license in `BepInEx/LICENSE-BepInEx.txt`) and
`BepInEx/plugins/SilkRumble/{SilkRumble.dll,libSilkRumble.dylib}`. Don't include
`BepInEx/config`, `cache`, logs, `steam_appid.txt` or anything with a user's path in it.
