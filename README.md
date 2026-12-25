# Antigravity quota

Live [Antigravity](https://antigravity.google/) (`agy`) quota in the Omarchy bar, read straight from
`agy usage` — **no agent turn, no tokens, nothing off the meter**.

![The quota card, showing weekly and 5-hour meters for the Gemini and Claude/GPT model groups](preview.png)

## What it shows

One bar label with the weekly Gemini meter, and a card with every limit window in the account:

- **Gemini · Weekly** and **Gemini · 5-hour** — the group `agy` shares across its Gemini models
- **Claude/GPT · Weekly** and **Claude/GPT · 5-hour** — the third-party models group
- each row: a meter for what is left, the percentage, and when the window refills
- the whole thing turns urgent below 20% remaining, which is where banked resets unlock
- a footer says when the reading was taken, so a stale number is never mistaken for a fresh one

`agy usage` asks Google's quota endpoint directly. It is a status call, not a model call: the answer
comes back with `num_turns: 0`, no tokens, and no conversation, so reading the meter never costs
quota. That is the point of this widget — the `/usage` screen inside `agy` shows a cached snapshot
that only refreshes while a session is alive, so it can lag behind the server for hours.

## Requirements

- Omarchy (Quattro shell) with the bar
- The `agy` CLI installed and signed in — `agy login`. `agy usage` handles auth and token refresh
  itself, and this widget never reads a credential, never asks you to share one, and never talks to
  the network on its own.
- `python3` (used by `bin/agy-quota`) and `jq` (used by `bin/agy-quota-widget`)

## Install

```bash
omarchy plugin add https://github.com/lukexodus/omarchy-agy-quota
omarchy bar put lukexodus.agy-quota --section left --after omarchy.workspaces
```

Or add it from the Omarchy plugin menu and drag it where you want it. The manifest asks for the right
section, but any section works — the widget sizes itself to its label.

## Use

- **Left-click** the label for the card, **right-click** to read the quota again immediately.
- **Refresh interval** is a widget setting (`refreshIntervalSec`, default 300 s, minimum 60). One
  reading is a few seconds of `agy` start-up, so minutes rather than seconds is the sane range.
- **The card's "Turn off" button**, or `bin/agy-quota-widget on|off|toggle|status`, collapses the
  meter to zero width and stops the timer — useful when you are not building. It remembers where the
  widget sat and puts it back there if it has since been taken off the bar. A keybinding is handy:

  ```lua
  -- ~/.config/hypr/bindings.lua
  o.bind("SUPER + SHIFT + U", "Antigravity quota", "~/.config/omarchy/plugins/lukexodus.agy-quota/bin/agy-quota --notify")
  o.bind("SUPER + ALT + U", "Antigravity meter on/off", "~/.config/omarchy/plugins/lukexodus.agy-quota/bin/agy-quota-widget toggle")
  ```

- **On demand**, without the bar: `bin/agy-quota --text` prints the four windows, `--notify` sends
  them as a desktop notification, `--json` prints the record the widget reads.

### Background watching (optional)

`bin/agy-quota --watch` speaks only when something changed: a weekly meter refilled (a new week, a
banked reset, a holiday reset), or a bucket fell under 20%. It keeps its own state, so it is silent
otherwise. Run it from a systemd user timer every ten minutes:

```ini
# ~/.config/systemd/user/agy-quota-watch.service
[Unit]
Description=Watch Antigravity (agy) quota for refills and low limits

[Service]
Type=oneshot
ExecStart=%h/.config/omarchy/plugins/lukexodus.agy-quota/bin/agy-quota --watch
Nice=10
```

```ini
# ~/.config/systemd/user/agy-quota-watch.timer
[Unit]
Description=Check Antigravity quota every ten minutes

[Timer]
OnBootSec=2min
OnUnitActiveSec=10min
AccuracySec=30s

[Install]
WantedBy=timers.target
```

```bash
systemctl --user daemon-reload
systemctl --user enable --now agy-quota-watch.timer
```

## How it works

- `BarWidget.qml` draws the label and the `PopupCard`, and polls `bin/agy-quota --json` on its timer.
  It paints the previous reading from the cache before the first call returns, so a shell restart
  shows numbers at once instead of a placeholder.
- `bin/agy-quota` runs `agy --log-file /dev/null usage --json` and normalises the answer. A failed
  refresh keeps the last known numbers, records why (`signed-out`, `offline`, `tls`, `timeout`,
  `shape`) and carries a line that says what to do about it.
- `bin/agy-quota-widget` flips a watched file, which is what makes the switch work in the tray just
  as well as on the bar, without restarting the shell.

### What keeps it honest

- **One fetch at a time.** Every caller — the widget's timer, the watcher, a keybinding — takes a
  lock, and a reading younger than ten seconds is reused rather than probed again, so pollers cannot
  multiply into concurrent CLI starts and token refreshes. `--force` is the one way to insist on a
  fresh read, and it is what a right-click does.
- **No hung meter.** `agy` is wrapped in a 45 s `timeout`, and the widget has its own 70 s watchdog
  that frees the timer even if the wrapper is wedged. A reading that failed to refresh keeps its
  number but dims the label and names its age in the tooltip, instead of freezing silently.
- **No log growth.** The CLI writes to `/dev/null`; set `AGY_QUOTA_LOG` to a path to keep one while
  debugging.
- **State where it belongs.** The switch and the remembered position live in
  `${XDG_STATE_HOME:-~/.local/state}/agy-quota/`, so a cache cleaner cannot switch the meter back on
  behind your back. Readings and the watcher's state stay in
  `${XDG_CACHE_HOME:-~/.cache}/agy-quota/`.

## Remove

```bash
omarchy plugin remove lukexodus.agy-quota
rm -rf ~/.cache/agy-quota ~/.local/state/agy-quota
systemctl --user disable --now agy-quota-watch.timer 2>/dev/null  # if you added the timer
```

## Licence

MIT — see [LICENSE](LICENSE).

Not affiliated with Google. `agy` and Antigravity are Google's; this is only a display for the numbers
their CLI already fetches.
