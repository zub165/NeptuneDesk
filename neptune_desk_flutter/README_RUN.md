# Neptune Desk (Flutter) — Web / macOS / Android

Local-network controller for Elegoo Neptune 4 Pro (Moonraker/Fluidd) at a configured IP (default `192.168.5.27`).

## What it does
- Shows live printer status + nozzle/bed temps (polls Moonraker).
- Uploads a **ready `.gcode`** (sliced for Neptune 4 Pro) to the printer.
- Start (with confirmation), Pause/Resume/Cancel, Open Fluidd.
- Upload only stages a uniquely named file; it does **not** print until you confirm Start.

> STL auto-slice is **not** built into the Flutter web/android build (slicing needs local CuraEngine). For **STL -> auto-slice -> upload -> start** on this Mac, use the included Python app: `../desk.py` (double-click `../Start.command`). In Flutter, slice your model to `.gcode` for Elegoo Neptune 4 Pro (Cura/OrcaSlicer) then load the `.gcode`.

## Run (Web) — "run from web"
Prereq: Flutter installed (`flutter doctor`).

```bash
cd /Users/zubairmalik/Desktop/Applications/NeptuneDesk/neptune_desk_flutter
flutter pub get
flutter run -d chrome --web-hostname 0.0.0.0 --web-port 8080
```
Then open `http://<your-mac-lan-ip>:8080` from any device on the same network.

Or serve the built files:
```bash
flutter build web
python3 -m http.server 8080 --bind 0.0.0.0 --directory build/web
```
Open `http://<your-mac-lan-ip>:8080`.

**Important (web/CORS):** Browsers may block cross-origin requests from the web app to `http://192.168.5.27`. If status/upload fails in web:
- use the macOS or Android app (recommended), OR
- allow the app origin in Moonraker CORS (`moonraker.conf` `cors_domains`), OR
- run with a browser launched with web security disabled for local testing (not recommended generally).

## Run (macOS desktop)
```bash
cd /Users/zubairmalik/Desktop/Applications/NeptuneDesk/neptune_desk_flutter
flutter run -d macos
```
(Entitlements include outgoing network access.)

## Run (Android)
```bash
cd /Users/zubairmalik/Desktop/Applications/NeptuneDesk/neptune_desk_flutter
flutter run -d <android-device-id>
```
Android manifest includes INTERNET and cleartext HTTP (for local Moonraker).

## Configure
Tap the ⚙️ gear to set printer IP/host and optional Moonraker API key (memory only).

## Safety
- Trusted local network only. Bench/test models only. No patient use.
- Confirm bed clear, correct profile/preview, and stay at printer for first layer before starting.
- Physical printer not live-tested by this build. Use printer/Fluidd controls if communication fails.
