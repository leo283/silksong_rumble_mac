# SilkRumble: controller rumble for Silksong on macOS

On macOS, Silksong computes rumble every frame, but InControl's native backend never
moves the controller's motors. This BepInEx plugin reads the game's final rumble values
and plays them on the controller: Xbox controllers get the motor speeds directly, as on
Windows; other controllers go through Apple's GameController + CoreHaptics.

```
PlatformVibrationHelper.UpdateVibration   (game, every frame)
  ↳ Harmony postfix reads GamepadVibrationMixer.CurrentValues (plugin/Plugin.cs)
→ libSilkRumble.dylib (native/SilkRumble.swift)
→ Xbox over Bluetooth: HID output report 0x03, motor speeds 0–100% (left / right)
→ otherwise: GCController.haptics → CHHapticEngine per handle (left / right)
```

**Made for Xbox Wireless Controllers on macOS.** Tested with an Xbox Wireless Controller
over Bluetooth, Steam Input off, native Apple Silicon build, BepInEx 5.4.23.6.

## Why this was needed

Silksong supports rumble on Windows, but on macOS the controller never vibrates. The game
still computes rumble every frame. The values just never reach the motors, because the
native backend of InControl (the game's input library) doesn't implement vibration on
macOS. Steam Input doesn't help either. There was no setting or existing mod that fixed
this, so SilkRumble takes the game's own rumble values and sends them to the controller.

## PlayStation controllers

DualShock 4 and DualSense pads should work through the CoreHaptics fallback, but this
hasn't been tested on hardware. The Xbox-only path only opens Microsoft (vendor 0x045E)
devices, so a Sony pad goes to `GCController.haptics`, which drives the left and right
grips separately. Expect a different feel than on Windows/PS5: on a DualSense, the haptic
actuators play a continuous buzz, not the classic motor rumble. Turn Steam Input off for
the controller so the game sees the controller itself.

## Build and install

```sh
sh native/build.sh                                     # arm64 dylib
cd plugin && dotnet build -c Release                   # also copies both files into the game
```

Files end up in `BepInEx/plugins/SilkRumble/` (`SilkRumble.dll`, `libSilkRumble.dylib`).
If the game is elsewhere: `dotnet build -c Release -p:GameDir="/path/to/Hollow Knight Silksong"`.

## Launch

**From Steam (recommended):** Silksong → Properties → General → Launch Options:

```
"/Users/<you>/Library/Application Support/Steam/steamapps/common/Hollow Knight Silksong/run_bepinex.sh" %command%
```

Then press Play as usual. Clear the launch options to play without mods.

**From Terminal:** Steam must be running, and the game folder needs a `steam_appid.txt`
containing `1030300` (otherwise the game quits and Steam restarts it without mods).
Then, from the game folder: `./run_bepinex.sh`.

## Settings

`BepInEx/config/silkrumble.macos.cfg`:

- `Strength` (default 1): overall multiplier, 0 to 1.
- `Curve` (default 1): output = value ^ Curve. 1 uses the game's values unchanged, like
  Windows; below 1 (e.g. 0.5) lifts weak effects such as the dash and wall slide.

## Notes

- CoreHaptics can't drive an Xbox controller's motors at full strength, so Xbox pads get
  the same output report Windows uses (both main motors, no trigger rumble). It lasts at
  most 0.5 s, so a held rumble is re-sent every 0.3 s; on Cmd+Q the plugin stops the
  motors before the game exits. If sending fails, the plugin falls
  back to CoreHaptics.
- Controllers reject CoreHaptics' advanced player (`makeAdvancedPlayer` fails with
  `NSCocoaErrorDomain 4097`), so each motor uses a plain player with one long continuous
  event and changes its intensity live.
- Some effects (footsteps, soft landing, wall jump…) have no PC rumble data in the game
  itself, so they stay silent, as on Windows.
- Motor errors are printed to the Terminal that launched the game. `LogOutput.log`
  loses its last lines on this setup.

## AI disclosure

This project was built with heavy AI help: Anthropic's Claude (through Claude Code) wrote
most of the code and docs. That work included decompiling the game's rumble path, choosing
the Harmony hook, writing the Swift HID/CoreHaptics library, and debugging problems such as
CoreHaptics error 4097 and the Bluetooth report rate. A human set the goal, made the
design decisions, ran every in-game test on real hardware, and reviewed the result. Use it
knowing that, and report anything that doesn't work as described. See `AGENTS.md` for
notes aimed at AI agents.
