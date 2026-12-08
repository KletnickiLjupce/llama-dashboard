# llama-server monitor

## Start it

1. Start llama-server as usual (keep `--metrics` in the command).
2. Double-click `start-dashboard.bat`. It starts the GPU helper and opens
   http://127.0.0.1:8081 in your browser.
3. If your server uses an API key, type it in the page and press **Connect**.

You can also open `index.html` directly as a file. Everything works except the
GPU panels, which need the helper (`gpu_helper.py`).

## Features

- GPU panels: VRAM used / free, temperature, power draw, clock, load,
  plus VRAM and power charts (from nvidia-smi through `gpu_helper.py`).
- Alerts at the top of the page:
  - VRAM within 1 GB of full (warning) or 512 MiB (red)
  - GPU temperature 80 °C (warning) / 85 °C (red)
  - context 80% / 90% full (the bar changes colour too)
  - generation speed far below your recent typical speed
    (usually means VRAM spilled into system RAM)

  The tab title gets a warning sign while an alert is active.
- Request history is saved in the browser and survives a refresh.
  **Export CSV** and **Clear history** buttons.
- "Label for new requests": type e.g. `ctx 114688, V q4_0` before a test.
  The label and context size are stored with each request so you can
  compare settings later.
- Prompt time per request, build info in the header, chart window
  selector (5 min / 30 min / 1 h), raw `/metrics` view.

## Terminal version (uses less memory than a browser tab)

Double-click `start-terminal-monitor.bat`, or run in PowerShell:

```powershell
.\terminal-monitor.ps1 -ApiKey mysecret123
```

It needs no Python and no helper: it calls nvidia-smi and llama-server itself.
It shows the same GPU and server numbers, the same alerts, and the last
requests. Press `q` to quit. A window about 100 columns wide works best.

Options: `-Url`, `-Interval` (seconds), `-Label "text"`, and `-Log` to append
every finished request to `llama-requests.csv` next to the script.

Edit the API key inside `start-terminal-monitor.bat` if yours is not `mysecret123`.

## Notes

- `gpu_helper.py` needs Python 3 and nvidia-smi. It listens on 127.0.0.1
  only (port 8081; set `GPU_HELPER_PORT` to change it).
- Shared GPU memory (the system-RAM spill that Task Manager shows) is not
  available from nvidia-smi. VRAM nearly full, or the slow-generation
  alert, are the warning signs to watch.
- Only the first slot is read, which is right for `-np 1`.
