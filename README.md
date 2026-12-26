# Antigravity quota

Live [Antigravity](https://antigravity.google/) (`agy`) quota in the Omarchy bar, read straight from
`agy usage` — **no agent turn, no tokens, nothing off the meter**.

![The quota card, showing weekly and 5-hour meters for the Gemini and Claude/GPT model groups](preview.png)

The card is also where you change things: which provider the bar reflects, which window it reads,
how a reset is written, and what the label counts — four buttons in the card, no settings dialog in
between.

In the bar it is one glyph and one number — percent, time to empty, or the countdown to the reset:

<p align="center"><img src="docs/bar.png" alt="The meter in the Omarchy bar: a quota glyph and the percentage left" width="84"></p>

## What it shows

One bar label with the meter you choose — Gemini's own, or the Claude/GPT group, weekly or 5-hour —
and a card with every limit window in the account:

- **Gemini · Weekly** and **Gemini · 5-hour** — the group `agy` shares across its Gemini models
- **Claude/GPT · Weekly** and **Claude/GPT · 5-hour** — the third-party models group
- each row: a meter for what is left, the percentage, and when the window refills
- under each row, **how fast it is going and how long it lasts** — `1.6%/h · empty in 6h 12m`, or
  `holding` when the last day was flat — beside a sparkline of the last two days
- a line naming the last refill it saw, and whether that refill moved the weekly deadline (a new
  week) or left it alone (a banked or holiday reset)
- **the verdict**: `runs out 1h 53m before the reset`, in the urgent colour, when the measured pace
  says the meter will not reach its own refill. Every other quota screen shows "how much is left" and
  "when it refills" as two facts and leaves the subtraction to you; that subtraction is the point
- the whole thing turns urgent below 20% remaining, which is where banked resets unlock
- a footer says when the reading was taken, so a stale number is never mistaken for a fresh one
- a **Settings** page in the card itself, where the four choices you actually change land as buttons:
  which provider the bar reflects, which window, how a reset reads, and what the label counts

![The card's settings page](docs/settings.png)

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

- **Left-click** the label for the card, **right-click** to read the quota again immediately,
  **middle-click** to switch the label between that provider's weekly and 5-hour window. The switch
  is remembered across restarts, and it steps aside as soon as you change the `metric` setting, so
  the setting never silently stops working.
- **Widget settings** (plugin settings in Omarchy, or inline in the bar entry in `shell.json`):
  - `refreshIntervalSec` — how often to read, default 300 s, minimum 60. One reading is a few seconds
    of `agy` start-up, so minutes rather than seconds is the sane range.
  - `provider` — `Gemini` (default) or `Claude/GPT`. Which group the bar label reflects. Matched on
    the bucket ids `agy` reports (`gemini-*`, `3p-*`), so a display rename cannot point it at the
    wrong account; the card always lists both groups.
  - `metric` — `Weekly` (default), `5-hour`, or `Lowest`. The window the label starts on (with
    `Lowest`, the tightest of that provider's windows). A middle-click overrides it.
  - `hideAbove` — a percentage, default 0. At or above it the label keeps only the glyph and drops
    the number, so a healthy day stays quiet. 0 always shows the number.
  - `label` — `Percent` (default), `Time to empty`, or `Reset countdown`: what the bar's single
    number means.
  - `lowWatermark` — a percentage, default 20. At or below it the bar reads as urgent and the watcher
    speaks up. 20 is where Google's banked resets unlock, which is why it is the default.
  - `resetStyle` — `Relative` (default) reads a refill as `13h 36m`, `Clock time` as `Sun 08:34`.
  - `refreshOnActivity` — default on. A `stat` of `agy`'s own history file every two minutes, and a
    real read only when it changed: the meter is current right after a session without polling
    `agy` any more often than your interval.
- **Settings in the card** — the footer's button opens the same four choices as buttons: provider,
  window, reset time, bar label. Each pick applies at once and survives a restart, because it is
  written to `~/.local/state/agy-quota/`; changing the matching setting in `shell.json` takes over
  again, so a click can never quietly outrank the setting. `omarchy-shell lukexodus.agy-quota settings`
  opens the card on that page from a keybinding.
- **When something breaks**, the card grows the one button that helps: `Log in` when the reading says
  you are signed out, `Copy diagnostics` when a read failed — `--doctor` on your clipboard, ready to
  paste into an issue.
- **The card's "Turn off" button**, or `bin/agy-quota-widget on|off|toggle|status`, collapses the
  meter to zero width and stops the timer — useful when you are not building. It remembers where the
  widget sat and puts it back there if it has since been taken off the bar. A keybinding is handy:

  ```lua
  -- ~/.config/hypr/bindings.lua
  o.bind("SUPER + SHIFT + U", "Antigravity quota", "~/.config/omarchy/plugins/lukexodus.agy-quota/bin/agy-quota --notify")
  o.bind("SUPER + ALT + U", "Antigravity meter on/off", "~/.config/omarchy/plugins/lukexodus.agy-quota/bin/agy-quota-widget toggle")
  ```

- **On demand**, without the bar: `bin/agy-quota --text` prints the four windows, `--compact` prints
  one line for a status bar — `11%w 67%5h!` (a `!` marks a window that will not reach its reset) —
  `--notify` sends the windows as a desktop notification, `--json` prints the record the widget
  reads, `--doctor` checks everything the meter needs (agy, sign-in, a live read, the history, the
  switch, the units, where it sits on the bar), `--version` prints what you are running.
- **Keybindings** for the same things the mouse does:

  ```lua
  o.bind("SUPER + ALT + W", "Antigravity window", "omarchy-shell lukexodus.agy-quota flipWindow")
  o.bind("SUPER + ALT + P", "Antigravity account", "omarchy-shell lukexodus.agy-quota flipProvider")
  ```

#### Pace, and the refill history behind it

Each successful reading appends one sample (at most one a minute, plus every time a meter moves up)
to `${XDG_CACHE_HOME:-~/.cache}/agy-quota/history.json`, kept for eight days. From that series the
reader fits a drain rate per bucket, restarts the fit at the current window's refill, and turns it
into a runway. That answers the question `/usage` cannot: not "how much is left", but "will it last
until the reset". Fewer than three samples over twenty minutes is not enough to say, so the line
simply stays away until it knows.

Because the samples include each window's reset time, a refill can be classified. Deadline moved: a
new week started. Deadline unchanged: Google refilled the meter without restarting the clock — a
banked or holiday reset, the kind that otherwise only shows up as a surprise.

## Background watching (optional)

`bin/agy-quota --watch` speaks only when something changed: a weekly meter refilled (a new week, a
banked reset, a holiday reset), a bucket fell under 20%, or a weekly window is paced to run out before
it refills (once per window, not every ten minutes). It keeps its own state, so it is silent
otherwise. Two unit files are in [`contrib/`](contrib/); copy them into `~/.config/systemd/user/`
and enable the timer:

```bash
cp contrib/agy-quota-watch.{service,timer} ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now agy-quota-watch.timer
```

The plugin stops at shipping the files: it never installs a unit or calls `systemctl` for you. If you
put the plugin somewhere other than the standard plugin directory, point `ExecStart` at your copy.

## How it works

- `BarWidget.qml` draws the label and the `PopupCard`, and polls `bin/agy-quota --json` on its timer.
  It paints the previous reading from the cache before the first call returns, so a shell restart
  shows numbers at once instead of a placeholder.
- `bin/agy-quota` runs `agy --log-file /dev/null usage --json` and normalises the answer. A failed
  refresh keeps the last known numbers, records why (`signed-out`, `offline`, `tls`, `timeout`,
  `shape`) and carries a line that says what to do about it.
- `bin/agy-quota-widget` flips a watched file, which is what makes the switch work in the tray just
  as well as on the bar, without restarting the shell.
- `history.json` is the only thing that grows: one small sample per reading, capped at 3000 and
  pruned to eight days. Deleting it costs you the pace line and the sparkline, nothing else.

### What keeps it honest

- **One fetch at a time.** Every caller — the widget's timer, the watcher, a keybinding — takes a
  lock, and a reading younger than ten seconds is reused rather than probed again, so pollers cannot
  multiply into concurrent CLI starts and token refreshes. `--force` is the one way to insist on a
  fresh read, and it is what a right-click does.
- **A queued read is not a failure.** Callers that arrive while another read is in flight wait up to
  20 s for it and then share its answer; if they have to give up, the last real numbers stay valid
  instead of dimming.
- **No hung meter.** `agy` is wrapped in a 45 s `timeout`, and the widget has its own 70 s watchdog
  that frees the timer even if the wrapper is wedged. A reading that failed to refresh keeps its
  number but dims the label and names its age in the tooltip, instead of freezing silently.
- **No log growth.** The CLI writes to `/dev/null`; set `AGY_QUOTA_LOG` to a path to keep one while
  debugging.
- **A bounded read.** The CLI's answer is read to a hard ceiling (8 MiB of stdout, the last 4 KiB of
  stderr, eight meters at most, every field clipped). Past that the reading is dropped rather than
  buffered, and the child's whole session is killed instead of left to finish a token refresh. State
  files are read with the same kind of ceiling, so a file that grew is treated as absent.
- **State written exclusively.** Each state file is written to an `mkstemp` temporary — created
  exclusively, mode 0600 — and renamed into place, so a file or symlink planted at a guessable name
  cannot redirect the write. Both state directories are `0700` and the code that opens a path for
  writing does not follow a symlink there.
- **State where it belongs.** The switch and the remembered position live in
  `${XDG_STATE_HOME:-~/.local/state}/agy-quota/`, so a cache cleaner cannot switch the meter back on
  behind your back. Readings and the watcher's state stay in
  `${XDG_CACHE_HOME:-~/.cache}/agy-quota/`.

## Tests

```bash
python3 -m pytest tests -q
```

47 tests over the parsing, the failure classification, the freshness window and the lock, the sample
history (throttling, jumps, pruning), the pace fit (drain, flat, restarted windows, too little data),
refill classification, the verdict's two directions, the watcher's transitions and its watermark, the
card's helpers' toggle-and-seed, `--compact`, the doctor's output, `--version`, and the widget's own
contract: the bucket ids it builds are the ids `agy` sends, every string key it asks for exists, and
the manifest's defaults match its schema. CI runs them on every push with `bash -n` and `py_compile`
alongside. The hardening tests are ordinary ones: a flooding CLI is cut off, a symlink at a state
path is replaced rather than written through, a state file past the ceiling reads as absent, and the
record keeps four meters with every field clipped.

## Remove

```bash
omarchy plugin remove lukexodus.agy-quota
rm -rf ~/.cache/agy-quota ~/.local/state/agy-quota
systemctl --user disable --now agy-quota-watch.timer 2>/dev/null  # if you added the timer
```

## Licence

MIT — see [LICENSE](LICENSE).

## What it runs

One command, and nothing else:

```
timeout 45 agy --log-file /dev/null usage --json
```

No credentials are read, stored, or sent anywhere; `agy` does its own auth and token refresh. No
`systemctl` call, no service management, no writes outside `~/.cache/agy-quota` and
`~/.local/state/agy-quota`. The optional watcher is a unit you copy yourself (see `contrib/`).

## Version history

- **1.4.1** — harden the read and the state files: the CLI's answer is read to a hard ceiling with its
  session killed past it, meters and fields are bounded before the record is kept, state files are
  written to an exclusive `mkstemp` temporary and renamed into place, and both state directories are
  `0700`. The switch's own flag stays a plain in-place write, because the widget's watch is on that
  path. Six tests cover the new guarantees.
- **1.4.0** — the card holds the controls: provider, window, reset time and label as buttons, written
  as seeded overrides in `~/.local/state/agy-quota` so a click never outranks the setting; a
  `lowWatermark` the bar's urgency and the watcher both follow; `Clock time` resets; `--compact` and
  an `agyqc` alias for a status line; a provider that still resolves if `agy` renames its bucket ids;
  `Log in` and `Copy diagnostics` when a reading breaks; and a quieter card — a sparkline only when
  the series has a trend in it, one accent per card, the percentage as the answer with the reset as
  its caption.

- **1.3.0** — the verdict (runs out before the reset, on the card, in `--text`, and as one watcher
  ping), label modes, `--doctor` and `--version`, IPC flips for keybindings, urgency that follows the
  meter on the bar, sparkline bars capped and right-anchored, and a queued read that no longer looks
  like a failure.
- **1.2.0** — `provider` (Gemini or Claude/GPT) and middle-click to switch the label's window, with
  the choice remembered per setting; the `Lowest` window now means "tightest of this provider".
- **1.1.0** — drain rate and time to empty per meter, a two-day sparkline, refill provenance (new
  window vs. the deadline unchanged), the `metric` and `hideAbove` settings, activity-driven refresh,
  tests and CI, `contrib/` units.
- **1.0.1** — one fetch at a time, a 45 s timeout and a 70 s watchdog, typed failures with a fix in
  each hint, stale-but-real numbers dimmed rather than blanked, state moved to `~/.local/state`.
- **1.0.0** — first release: the weekly and 5-hour meters, the card, the switch.

Not affiliated with Google. `agy` and Antigravity are Google's; this is only a display for the numbers
their CLI already fetches.
