using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using BepInEx;
using BepInEx.Configuration;
using HarmonyLib;
using UnityEngine;

namespace SilkRumble
{
    // Silksong on macOS computes rumble every frame (PlatformVibrationHelper.UpdateVibration
    // -> GamepadVibrationMixer.CurrentValues -> InControl InputDevice.Vibrate), but InControl's
    // native backend never moves the motors. This reads the mixer's final values after each
    // update and plays them through libSilkRumble.dylib (GameController + CoreHaptics).
    [BepInPlugin("silkrumble.macos", "SilkRumble", "1.1.1")]
    public class Plugin : BaseUnityPlugin
    {
        static ConfigEntry<float> strength, curve;

        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int InitFn();
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate void SetFn(float low, float high);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate void StopFn();
        static SetFn nativeSet;
        static StopFn nativeStop;

        [DllImport("/usr/lib/libSystem.B.dylib")] static extern IntPtr dlopen(string path, int mode);
        [DllImport("/usr/lib/libSystem.B.dylib")] static extern IntPtr dlsym(IntPtr handle, string symbol);
        [DllImport("/usr/lib/libSystem.B.dylib")] static extern IntPtr dlerror();

        static MethodInfo getCurrentValues;
        static FieldInfo fSmall, fLarge;
        static float sentLow, sentHigh;

        void Awake()
        {
            strength = Config.Bind("Rumble", "Strength", 1.0f, "Multiplier for rumble strength (0 to 1).");
            curve = Config.Bind("Rumble", "Curve", 1.0f,
                "Response curve: output = value ^ Curve. 1 = the game's values unchanged (like Windows); below 1 makes weak effects (dash, wall slide) easier to feel.");

            if (Application.platform != RuntimePlatform.OSXPlayer) return;

            string path = Path.Combine(Path.GetDirectoryName(Info.Location), "libSilkRumble.dylib");
            IntPtr lib = dlopen(path, 2 /* RTLD_NOW */);
            IntPtr init = lib == IntPtr.Zero ? IntPtr.Zero : dlsym(lib, "silkrumble_init");
            IntPtr set = lib == IntPtr.Zero ? IntPtr.Zero : dlsym(lib, "silkrumble_set");
            IntPtr stop = lib == IntPtr.Zero ? IntPtr.Zero : dlsym(lib, "silkrumble_stop");
            if (init == IntPtr.Zero || set == IntPtr.Zero || stop == IntPtr.Zero)
            {
                Logger.LogError($"Could not load {path}: {Marshal.PtrToStringAnsi(dlerror())}");
                return;
            }

            var helper = AccessTools.TypeByName("PlatformVibrationHelper");
            var mixerType = AccessTools.TypeByName("GamepadVibrationMixer");
            var update = helper?.GetMethod("UpdateVibration", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic, null, Type.EmptyTypes, null);
            getCurrentValues = mixerType?.GetProperty("CurrentValues")?.GetGetMethod(true);
            fSmall = getCurrentValues?.ReturnType.GetField("Small");
            fLarge = getCurrentValues?.ReturnType.GetField("Large");
            if (update == null || fSmall == null || fLarge == null)
            {
                Logger.LogError("Game vibration code not found (game updated?); rumble disabled.");
                return;
            }

            ((InitFn)Marshal.GetDelegateForFunctionPointer(init, typeof(InitFn)))();
            nativeSet = (SetFn)Marshal.GetDelegateForFunctionPointer(set, typeof(SetFn));
            nativeStop = (StopFn)Marshal.GetDelegateForFunctionPointer(stop, typeof(StopFn));
            // Cmd+Q: stop the motors before the game exits (the call waits until it's sent).
            Application.quitting += () => nativeStop();
            new Harmony("silkrumble.macos").Patch(update, postfix: new HarmonyMethod(typeof(Plugin), nameof(UpdateVibrationPostfix)));
            Logger.LogInfo("Rumble ready.");
        }

        // Runs once per frame, after the game has updated its vibration mixer.
        static void UpdateVibrationPostfix(object ___vibrationMixer)
        {
            float low = 0, high = 0;
            if (___vibrationMixer != null && Application.isFocused)
            {
                var v = getCurrentValues.Invoke(___vibrationMixer, null);
                low = Shape((float)fSmall.GetValue(v));   // the game sends Vibrate(Small, Large):
                high = Shape((float)fLarge.GetValue(v));  // first value -> left handle, second -> right
            }
            if (Mathf.Abs(low - sentLow) < 0.005f && Mathf.Abs(high - sentHigh) < 0.005f) return;
            sentLow = low;
            sentHigh = high;
            nativeSet(low, high);
        }

        static float Shape(float v) =>
            v > 0.01f ? Mathf.Clamp01(Mathf.Pow(v, Mathf.Clamp(curve.Value, 0.1f, 3f)) * Mathf.Clamp01(strength.Value)) : 0f;
    }
}
