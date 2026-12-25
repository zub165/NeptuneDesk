NEPTUNE DESK  |  Local Mac controller for Elegoo Neptune 4 Pro (192.168.5.27)
Keep the folder together. Install Python 3 with Tk from python.org if needed.
Double-click Start.command. Or: open Terminal, type python3 + space, drag desk.py in, press Return.

What it does (local network only, no inbound server, no ChatGPT connection):
- Shows live Moonraker/Fluidd status and nozzle/bed temperatures.
- Load STL / G-code: select an .stl and Neptune Desk auto-slices it for the Neptune 4 Pro using the local Elegoo CuraEngine (installed on this Mac) with the settings shown, then uploads the generated G-code. Or select a ready .gcode to upload as-is.
- Upload creates a uniquely named copy on the printer (gcodes/) — it does NOT start printing.
- Review & start sends a start command only after confirmation. Verify bed is clear, profile/preview is correct, and stay at the printer for the first layer.
- Pause / Resume / Cancel act on the current job (with confirmation).
- Open Fluidd for full controls/preview.

Slicer notes:
- Auto-slice uses /Applications/Elegoo Cura.app (CuraEngine) and a basic Neptune 4 Pro profile (235x235x270, 0.4mm nozzle, Marlin). Adjust layer/temp/speed/infill in the app.
- Always verify the sliced preview (Fluidd/G-code viewer) before printing. Auto-slice is a convenience, not a guarantee of suitability for every model.
- For best results you can still slice in Cura/OrcaSlicer with an Elegoo Neptune 4 Pro profile and load the .gcode here.

Safety / checks:
- Trusted local network only (HTTP). If Moonraker needs a key, use API key (session only; do not share).
- G-code basic checks block obvious wrong/printer-mismatched files; they cannot prove motion safety.
- If IP changes, confirm on printer and update HOST in desk.py.
- Use printer's own controls if communication fails. Check actual state before retrying.
- Bench/test models only. No patient use. No print files included. Physical printer not yet connected/tested by this app build.
