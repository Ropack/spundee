---
name: verify-app
description: Run the Spundee app and check a change works for real (Windows, web or Android emulator), with screenshots. Use after UI changes or when asked to run/screenshot the app.
---

# verify-app

Pick the fastest target that exercises the change:

1. **Windows desktop** (default, fastest): `flutter run -d windows`. Screenshot via the user's
   screen is not available to the agent, so prefer web for visual checks.
2. **Web** (visual checks by the agent): `flutter run -d web-server --web-port 8080`
   in the background, then open `http://localhost:8080` in the built-in browser,
   navigate the changed flow, take screenshots.
3. **Android emulator** (platform-specific behavior): `flutter emulators` to list,
   `flutter emulators --launch <id>`, wait for `flutter devices` to show it,
   then `flutter run -d <device-id>`. Screenshot: `adb exec-out screencap -p > shot.png`
   (save into the scratchpad, not the repo).

Report what was checked, what worked, and anything broken. Stop the running app afterwards.
