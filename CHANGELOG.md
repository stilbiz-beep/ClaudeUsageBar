# Changelog

## 1.0.2 - 2026-12-10

### Changed
- Progress bars are 20% narrower, so the whole widget takes less room on the taskbar. The percentage stays centered inside each bar.

### Added
- The `chrome-extension` folder (fallback data source) and a `.gitignore` are now part of the repository.
- README: data sources, auto-renew, setup steps and known limits.

## 1.0.1 - 2026-12-10

### Fixed
- Startup crash on Windows PowerShell 5.1: the built-in helper code used a collection type (`HashSet`) from an assembly that wasn't referenced, so compiling it failed on the first lines. It now uses only types that are always available.
- The script file is now plain ASCII. Windows PowerShell reads UTF-8 files without a byte-order mark as ANSI, which turned the dashes in some messages into quote characters.
- Double-click to refresh now works; the drag handler used to swallow the second click.
- Errors in timers, painting and menu items are logged instead of being able to close the bar.

### Changed
- Background usage requests use .NET's built-in web request, polled by a timer, with a 15-second timeout. No PowerShell code runs on background threads.
- Startup errors always show a message box and are written to `debug.log`. The launcher also catches errors that stop the script before it runs, such as a damaged file.
- `last-run.log` records each startup step, the screen scale, where the bar was placed and why it is shown or hidden.
- Sign-in renewal runs Claude Code with its own input and output, so it can never wait for typing.
- New menu item: Data sources > Open log folder.

## 1.0.0 - 2026-12-09

- Docks beside the Windows 11 Widgets button and keeps itself above the taskbar.
- Percentage drawn inside each bar; optional reset countdowns.
- Background (non-blocking) usage requests; fewer timers; cached drawing objects.
- Hides behind full-screen apps (optional).
- Removed the session-key source.
- README, MIT license and changelog for publishing.
