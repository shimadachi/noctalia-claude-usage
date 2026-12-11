# Claude Usage

Your Claude plan limits in the Noctalia bar, with a detail panel. Colors are Noctalia palette roles throughout, so the
widget and panel follow whatever theme the shell is using.

- **Bar widget**: session (5-hour) and weekly usage as percentages. The value turns the `tertiary` color at the warning
  threshold and `error` at the critical one. The tooltip lists every limit with its reset countdown.
- **Panel**: one card per limit (session, weekly, per-model), each with a meter, the reset countdown and time, and a
  marker showing how much of the window's time has passed. Extra-usage credits are shown when the account has them on.
- **Service**: one background poller for the whole shell. The last good numbers are cached, so they are on screen
  right after a restart and stay there when a fetch fails.

Requires Noctalia 5.4 or newer (plugin API 43).

## Requirements

- [Claude Code](https://claude.com/claude-code), signed in with a Claude subscription (`claude`, then `/login`). The
  plugin reads the session Claude Code stores in `~/.claude/.credentials.json`.

## Install

Copy or symlink this folder into Noctalia's plugin directory, then enable it under **Settings → Plugins**:

```sh
ln -s "$PWD/claude-usage" "${XDG_DATA_HOME:-$HOME/.local/share}/noctalia/plugins/claude-usage"
```

Add the widget to a bar with the type `adacchi/claude-usage:usage`.

## Usage

| Action                    | Result                              |
| ------------------------- | ----------------------------------- |
| Left click the widget     | Open or close the panel             |
| Right click the widget    | Refresh now (rebindable)            |
| Middle click the widget   | Widget settings (Noctalia default)  |

```sh
noctalia msg panel-toggle adacchi/claude-usage:panel
noctalia msg plugin adacchi/claude-usage:poller all refresh
```

## Settings

Plugin (Settings → Plugins → Claude Usage):

| Setting              | Default | Notes                                                             |
| -------------------- | ------- | ----------------------------------------------------------------- |
| Refresh interval     | 5 min   | Opening the panel also refreshes numbers older than two minutes.  |
| Warning threshold    | 75%     | Drawn in `tertiary` from here.                                    |
| Critical threshold   | 90%     | Drawn in `error` from here.                                       |
| Show pace marker     | on      | The line on each meter marking how much of the window has passed. |
| Renew expired session | on     | Runs `claude -p /status` when the stored session has expired.     |
| Claude config folder | empty   | Advanced. Empty uses `$CLAUDE_CONFIG_DIR`, then `~/.claude`.      |

Widget (per bar widget): which window the bar shows (session and weekly, session, weekly, or the highest of all
limits), whether to show the icon, and whether to color the value by usage.

## What it touches

- **Reads** `<config folder>/.credentials.json` for Claude Code's OAuth access token. It never writes that file and
  never refreshes the token itself.
- **Network**: `GET https://api.anthropic.com/api/oauth/usage` with that token, and nothing else. This is the endpoint
  behind Claude Code's `/usage`; it is undocumented and may change.
- **Writes** `report.json` (the last usage numbers, no token) and a copy of the logo font in the plugin's data
  directory.
- **Spawns** `claude -p /status --no-session-persistence` when the stored session has expired or is rejected (at most
  once every 10 minutes), so Claude Code renews and saves it. That command makes no model call and keeps no
  transcript. Turn it off with "Renew expired session"; the last known usage then stays on screen until you next use
  Claude Code.
