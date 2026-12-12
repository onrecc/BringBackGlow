# BringBackGlow

A menu bar control for the illuminated lid logo on the PROLED MacBook Pro.

Website: https://bbg.saarikko.dev

Out of the box the logo's brightness is tied to the display: turn the screen down and the logo dims with it. BringBackGlow separates the two. Pick a level for the logo, or turn it off, and the display stays exactly where you left it.

- **Auto**: the stock behaviour. The logo follows display brightness and room light.
- **Custom**: the logo holds the level you set with the slider.
- **Effect**: the logo animates. The slider sets the brightest point.
  - **Breathe**: slow fade in and out, like the old sleep light.
  - **Heartbeat**: a double pulse.
  - **Candle**: gentle, uneven flicker.
  - **Music**: pulses with whatever the Mac is playing, weighted toward the bass. Works with headphones and with the speakers muted.
- **Off**: the logo stays dark.

In every mode the logo still goes dark when the display sleeps or the lid closes. Quitting BringBackGlow hands the logo back to the system.

## Requirements

- A MacBook Pro with the lit lid logo. Developed and tested on `Mac17,13` (M5 Pro) running macOS 27.2. On any other Mac the panel says there is nothing to control.
- Xcode command line tools, to build.

## Build

```bash
./build.sh
```

```bash
open build/BringBackGlow.app
```

That produces an ad-hoc signed app, which is fine on the Mac that built it. To hand the app to other people, sign it with a Developer ID certificate and notarize it:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
```

```bash
ditto -c -k --keepParent build/BringBackGlow.app build/BringBackGlow.zip
```

```bash
xcrun notarytool submit build/BringBackGlow.zip --keychain-profile YOUR_PROFILE --wait
```

```bash
xcrun stapler staple build/BringBackGlow.app
```

`APP_NAME`, `BUNDLE_ID` and `VERSION` can be overridden the same way.

## How it works

The logo is a separate LED on its own PWM channel (`bklb-backlight` in the device tree, driven by `AppleARMPWMDevice`). `corebrightnessd` owns it and works out its brightness from three lookup tables:

| Property | Maps |
| --- | --- |
| `LEPWMBrightnessNitsMapping` | display nits → logo nits |
| `LEPWMLuxToMinNitsRestrictionMapping` | ambient lux → lowest allowed logo nits |
| `LEPWMLuxToMaxNitsRestrictionMapping` | ambient lux → highest allowed logo nits |

These are readable and writable through `BrightnessSystemClient` in the private CoreBrightness framework, with no special entitlement. BringBackGlow replaces the first table with a flat line at the level you chose and opens up the other two so room light no longer clamps it. "Auto" writes the original tables back; they are captured the first time the app sees them unmodified.

One wrinkle: the daemon only recalculates the logo when it receives a display-brightness update. After changing the tables, BringBackGlow writes the display's current brightness value back to it unchanged, which triggers the recalculation without altering the screen. If the display is already mid-ramp, BringBackGlow leaves it alone and lets the ramp do the job.

### Effects

Effects re-send a level about 20 times a second. macOS limits how fast the logo is allowed to change: brightening, it can at most double roughly every 0.19 s, and dimming it halves roughly every 0.14 s, no matter how far away the target is. So the quick effects don't try for strobe-like flashes. Heartbeat and Music keep a raised floor (a fifth and a quarter of the peak) and hold each peak long enough for the LED to get there.

Music uses a Core Audio system tap (macOS 14.2 or later) to read the output level. macOS asks once for permission to capture system audio; nothing is recorded or stored, only a running loudness figure is kept. Until permission is given the logo just rests at its floor.

`tools/lectl.m` is the small probe used to find all this. It reads and writes any `corebrightnessd` property:

```bash
clang -fobjc-arc -framework Foundation -F/System/Library/PrivateFrameworks -framework CoreBrightness tools/lectl.m -o build/lectl
```

```bash
build/lectl get LEPWMState LEPWMBrightnessNitsMapping
```

## Caveats

- This relies on private, undocumented interfaces. A macOS update can rename or remove them, and the app would then report that there is nothing to control.
- `corebrightnessd` forgets custom tables when it restarts, so the setting only holds while BringBackGlow is running. Turn on "Open at login" to keep it across reboots. Until BringBackGlow starts at login, the logo behaves as stock.
- While an effect runs, the display's current brightness value is re-written to it (unchanged) up to 20 times a second, and the app wakes that often too. It is light work, but it is not free on battery.
- In a dark room macOS may hold the logo to roughly 180 nits until the light sensor next reports a change, even if you asked for more.
- The slider's range is the one Apple's own tables use, 12.5 to 1000 nits. On power the system applies a small boost on top, so the readout in the panel can be about 10% above the level you picked.
- Not affiliated with or endorsed by Apple.
