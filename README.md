# Claude Usage Bar

A small meter for the Windows taskbar that shows how much of your Claude plan you've used: the 5-hour session limit and the weekly limit, each as a bar with the percentage inside it and a countdown to its reset.

Current version: **1.0.2** (see [CHANGELOG.md](CHANGELOG.md)).

> Unofficial tool. Not affiliated with or endorsed by Anthropic. It reads usage from undocumented endpoints that may change or stop working without notice.

## Features

- Docks on the taskbar beside the Windows 11 Widgets button (or beside the system tray if that button can't be found) and stays above the taskbar.
- Percentage drawn inside each bar; reset countdowns beside them (can be turned off for a narrower bar).
- Solid dark style with rounded corners; bars turn amber at 60% and red at 85%.
- Shows only while the Claude desktop app is open (optional), and hides behind full-screen apps (optional).
- Usage requests run in the background, so the bar never freezes on a slow network.
- Can renew the Claude Code sign-in before it expires (see [Auto-renew](#auto-renew)).
- Plain Windows PowerShell 5.1 and Windows Forms: nothing to install.

## Requirements

- Windows 10 or 11 with Windows PowerShell 5.1 (built in).
- A Claude plan that shows usage limits (for example Pro or Max).
- At least one data source, below.

## Data sources

The bar tries these in order:

1. **Claude Code sign-in (recommended).** If [Claude Code](https://code.claude.com/docs/en/setup) is installed and signed in on the same PC, the bar reads `%USERPROFILE%\.claude\.credentials.json` and asks `api.anthropic.com` for your usage. It only reads that file and never edits it. Your plan's limits are shared across claude.ai, the desktop app and Claude Code, so the numbers are the same.
2. **Chrome extension (fallback).** The `chrome-extension` folder holds a small extension that reads usage from your signed-in claude.ai session in Chrome once a minute and sends it to the bar at `http://localhost:47321`. Chrome has to be open for live updates. The bar uses it when the Claude Code source has nothing to show.

### Auto-renew

When the Claude Code sign-in is about to expire, the bar runs Claude Code hidden so that Claude Code renews its own sign-in:

1. `claude auth status`, which makes no model request.
2. Only if the sign-in still isn't renewed: one tiny prompt (`Reply with OK`) to the Haiku model. This uses a very small amount of your plan's usage.

It tries at most once every 15 minutes. To turn it off, right-click the bar > **Data sources > Auto-renew Claude Code sign-in**, and renew by running `claude` yourself.

## Install

1. Download this repository (**Code > Download ZIP**) and unzip it into a folder, for example `Documents\ClaudeUsageBar`. Keep the `chrome-extension` folder next to `ClaudeUsageBar.ps1`.
2. If Windows blocks the files: right-click each file > Properties > **Unblock**.
3. Double-click **ClaudeUsageBar.vbs**.
4. Right-click the bar > **Start with Windows** to launch it at sign-in.

### Set up the Claude Code source

1. In PowerShell, install Claude Code: `irm https://claude.ai/install.ps1 | iex`
2. Open a new terminal, run `claude`, sign in in the browser, then type `/exit`.
3. Right-click the bar > **Data sources > Check status...**. The Claude Code source should say it's found and current.

If `claude` isn't recognized after installing, add `%USERPROFILE%\.local\bin` to your user PATH and open a new terminal.

### Set up the Chrome extension (optional)

1. Right-click the bar > **Data sources > Set up Chrome extension...** It opens `chrome://extensions` and copies the folder path.
2. Turn on **Developer mode** (top right), click **Load unpacked** and pick the `chrome-extension` folder.
3. Stay signed in to claude.ai in Chrome.

## Use

- **Hover** for exact numbers and reset times.
- **Double-click** to refresh.
- **Drag** to move it; **Reset position** docks it on the taskbar again.
- **Right-click** for the menu: data sources, status and auto-renew, refresh interval, display options, start with Windows, exit.

## Troubleshooting

The bar writes two logs to `%APPDATA%\ClaudeUsageBar`:

- `last-run.log`: every step of the most recent start, ending in "Running." when all went well.
- `debug.log`: errors and events (shown, hidden, where it was placed, sign-in renewals).

Print both in PowerShell:

```powershell
Get-Content "$env:APPDATA\ClaudeUsageBar\last-run.log","$env:APPDATA\ClaudeUsageBar\debug.log" -ErrorAction SilentlyContinue
```

To see every error directly, run it from a PowerShell window in the app folder:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\ClaudeUsageBar.ps1
```

Common cases:

- **Nothing appears:** with "Show only while Claude app is open" on, the bar hides until the Claude desktop app has a window open. `last-run.log` says why it is hidden.
- **"Another copy is already running"** in `last-run.log`: an earlier copy is still running out of sight. Stop it with:
  ```powershell
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -like '*ClaudeUsageBar*' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  ```
- **"Claude Code sign-in expired"**: run `claude` once in a terminal, or leave auto-renew on.
- **"Port 47321 in use"**: another program holds that port, so the Chrome extension source is off. The Claude Code source still works.

## Known limits

- Tested on one Windows 11 PC with Windows PowerShell 5.1. Other setups (Windows 10, several monitors, unusual display scaling, a left-aligned taskbar, other languages) may place or draw the bar differently. Bug reports are welcome.
- Both data sources use undocumented endpoints. If Anthropic changes them, the bar shows an error instead of numbers until it's updated.
- The Chrome extension is loaded unpacked (it isn't in the Chrome Web Store) and has had less testing than the Claude Code source.

## Privacy

The bar sends your Claude Code sign-in token only to `api.anthropic.com`. The Chrome extension talks only to `claude.ai` and sends usage numbers only to `localhost` on your PC. The logs contain window positions, status messages and errors, never the token or your account name.

## License

MIT. See [LICENSE](LICENSE).
