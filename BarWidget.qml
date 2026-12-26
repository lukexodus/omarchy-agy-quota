import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The bar half of `agy usage`: the number here is the server's own answer,
// not a cache an agent turn happened to refresh. Reading it costs no quota,
// because `agy usage` asks Google's quota endpoint and starts no model turn.
BarWidget {
  id: root
  moduleName: "lukexodus.agy-quota"
  // Switched off means off: no label, no gap on the bar, no reading started.
  implicitWidth: paused ? 0 : button.implicitWidth
  implicitHeight: paused ? 0 : button.implicitHeight

  // Set by ~/.local/bin/agy-quota-widget, which the keybinding and this card's
  // own control call. A watched file rather than a shell.json setting, so it
  // works the same in the tray drawer as on the bar.
  property bool paused: false
  readonly property string cacheDir: (Quickshell.env("XDG_CACHE_HOME") || ((Quickshell.env("HOME") || "") + "/.cache")) + "/agy-quota"
  // The switch is user state, not cache: a cleaner wiping ~/.cache must not
  // switch the meter back on behind your back.
  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || ((Quickshell.env("HOME") || "") + "/.local/state")) + "/agy-quota"
  readonly property string toggleHelper: binDir + "/agy-quota-widget"

  // The last record ~/.local/bin/agy-quota printed. Empty `groups` before the
  // first answer is not a failure; a later failure keeps the numbers it has
  // and marks them stale, so the bar never blanks out mid-day.
  property var groups: []
  property bool answered: false
  property bool failed: false
  property string failure: ""
  property string hint: ""
  // The machine-readable reason ("signed-out", "offline", ...) decides which
  // recovery the card offers.
  property string failureReason: ""
  property bool copied: false
  // The card shows one page at a time: the quota, or the controls.
  property bool settingsOpen: false
  // The last refill the reader watched happen, with whether it moved the
  // window's deadline (a new week) or left it alone (a banked reset).
  property var refill: null
  property bool refreshing: false
  // The last attempt was killed by the watchdog rather than answered.
  property bool stalled: false
  property bool popupOpen: false
  // Time as the widget last looked at it. The popup's countdowns read this
  // rather than Date.now(), so they tick while it is open.
  property double nowMs: Date.now()

  // The plugin ships the reader and the switch beside this file, so it works
  // wherever Omarchy installed it.
  readonly property string binDir: Qt.resolvedUrl("bin").toString().replace(/^file:\/\//, "")
  readonly property string helper: binDir + "/agy-quota"
  // A reading is one status call, but the CLI still takes a few seconds to
  // start, so this stays minutes rather than seconds.
  readonly property int intervalSeconds: Math.max(60, Number(setting("refreshIntervalSec", 300)))
  // Which account's meter the bar reflects. Matched on bucket ids (gemini-*,
  // 3p-*) rather than on the display names, which are free to change. A
  // keybinding can override the setting the same way a middle-click overrides
  // the window, and the override carries the setting it was made against.
  readonly property string providerSetting: String(setting("provider", "Gemini") || "Gemini")
  property string providerOverride: ""
  property string providerSeed: ""
  readonly property string provider: {
    var raw = providerOverride !== "" && providerSeed === providerSetting ? providerOverride : providerSetting
    var value = raw.toLowerCase()
    if (value.indexOf("cl") === 0 || value.indexOf("3p") === 0 || value.indexOf("third") === 0) return "claude"
    return "gemini"
  }
  readonly property string providerPrefix: provider === "claude" ? "3p-" : "gemini-"
  readonly property string providerName: provider === "claude" ? "Claude/GPT" : "Gemini"

  // The window the label starts on. A middle-click overrides it, and the
  // override yields as soon as this setting changes, so the setting never
  // silently stops working.
  readonly property string metricSetting: String(setting("metric", "Weekly") || "Weekly")
  property string windowOverride: ""
  property string windowSeed: ""
  readonly property string window: {
    if (windowOverride !== "" && windowSeed === metricSetting) return windowOverride
    var raw = metricSetting.toLowerCase()
    if (raw.indexOf("5") === 0 || raw.indexOf("five") === 0) return "fivehour"
    if (raw.indexOf("low") === 0) return "lowest"
    return "weekly"
  }

  // What the label's one number means. Percent is the default; the other two
  // answer "how long have I got" without opening the card.
  readonly property string labelSetting: String(setting("label", "Percent") || "Percent")
  property string labelOverride: ""
  property string labelSeed: ""
  readonly property string labelMode: {
    if (labelOverride !== "" && labelSeed === labelSetting) return labelOverride
    var raw = labelSetting.toLowerCase()
    if (raw.indexOf("empty") === 0 || raw.indexOf("time") === 0) return "empty"
    if (raw.indexOf("reset") === 0 || raw.indexOf("count") === 0) return "reset"
    return "percent"
  }
  readonly property int hideAbove: Math.max(0, Math.min(100, Number(setting("hideAbove", 0))))
  readonly property bool activityRefresh: setting("refreshOnActivity", true) !== false
  // Where "running low" starts. One number for the bar's urgency and the
  // watcher's ping, so they cannot disagree.
  // A reset can be read as "1d 18h" or as "Sat 00:34". Both are useful; the
  // clock is what you plan around. The card's own controls write an override,
  // seeded with the setting they were chosen against.
  readonly property string resetSetting: String(setting("resetStyle", "Relative") || "Relative")
  property string resetOverride: ""
  property string resetSeed: ""
  readonly property string resetStyle: {
    if (resetOverride !== "" && resetSeed === resetSetting) return resetOverride
    var raw = resetSetting.toLowerCase()
    if (raw.indexOf("clock") === 0 || raw.indexOf("absolute") === 0 || raw.indexOf("time") === 0) return "clock"
    return "relative"
  }
  readonly property int lowWatermark: Math.max(1, Math.min(99, Number(setting("lowWatermark", 20))))
  readonly property real lowFraction: lowWatermark / 100

  // Every limit window in the record, flattened: the popup draws one line per
  // bucket and reads whichever one the bar is showing.
  readonly property var rows: {
    var out = []
    for (var g = 0; g < groups.length; g++) {
      var group = groups[g] || {}
      var buckets = group.buckets || []
      for (var b = 0; b < buckets.length; b++) {
        var bucket = buckets[b] || {}
        var remaining = (typeof bucket.remaining === "number") ? bucket.remaining : -1
        out.push({
          title: String(group.name || "") + (bucket.label ? " \u00b7 " + String(bucket.label) : ""),
          remaining: remaining,
          resetsAt: String(bucket.resetsAt || ""),
          pace: bucket.pace || null,
          verdict: bucket.verdict || null,
          series: Array.isArray(bucket.series) ? bucket.series : [],
          low: remaining >= 0 && remaining < root.lowFraction
        })
      }
    }
    return out
  }

  function findBucket(id) {
    for (var g = 0; g < groups.length; g++) {
      var buckets = (groups[g] || {}).buckets || []
      for (var b = 0; b < buckets.length; b++) {
        if (String(buckets[b].id || "") === id) return buckets[b]
      }
    }
    return null
  }

  // The provider's group, found by name. This is the fallback for the day
  // `agy` renames its bucket ids: the labels and group names survive that,
  // the ids do not.
  function findGroupByName() {
    for (var g = 0; g < groups.length; g++) {
      var name = String((groups[g] || {}).name || "").toLowerCase()
      if (provider === "claude") {
        if (name.indexOf("claude") >= 0 || name.indexOf("gpt") >= 0
            || name.indexOf("3p") >= 0 || name.indexOf("third") >= 0) return groups[g]
      } else if (name.indexOf("gemini") >= 0) {
        return groups[g]
      }
    }
    return null
  }

  // A bucket by id first, then by the group's name and its label. The second
  // path only ever runs when the first one found nothing.
  function providerBucket(kind) {
    var byId = findBucket(providerPrefix + (kind === "fivehour" ? "5h" : "weekly"))
    if (byId) return byId
    var group = findGroupByName()
    if (!group) return null
    var buckets = group.buckets || []
    for (var i = 0; i < buckets.length; i++) {
      var label = String(buckets[i].label || "").toLowerCase()
      var isFive = label.indexOf("5") >= 0 || label.indexOf("hour") >= 0
      if (kind === "fivehour" ? isFive : !isFive) return buckets[i]
    }
    return buckets[0] || null
  }

  // True when the ids stopped matching and the name had to carry the search.
  readonly property bool providerFallback: answered
    && findBucket(providerPrefix + "weekly") === null && findGroupByName() !== null

  // The one meter the bar prints: the chosen provider, in the chosen window.
  // Weekly is the default because it is the one that runs out first; `lowest`
  // follows whichever of that provider's windows is tightest right now.
  readonly property var headline: {
    if (window === "lowest") return tightestBucket()
    return providerBucket(window) || providerBucket("weekly")
  }

  function tightestBucket() {
    var pool = []
    var group = findBucket(providerPrefix + "weekly") === null ? findGroupByName() : null
    if (group) {
      pool = group.buckets || []
    } else {
      for (var g = 0; g < groups.length; g++) {
        var buckets = (groups[g] || {}).buckets || []
        for (var b = 0; b < buckets.length; b++) {
          if (String(buckets[b].id || "").indexOf(providerPrefix) === 0) pool.push(buckets[b])
        }
      }
    }
    var best = null
    for (var i = 0; i < pool.length; i++) {
      var value = pool[i].remaining
      if (typeof value !== "number" || value < 0) continue
      if (best === null || value < best.remaining) best = pool[i]
    }
    return best
  }

  // Middle-click: the other window, same provider. The choice is written where
  // the widget can watch it, so it survives a restart without touching
  // shell.json — and it carries the setting it was made against.
  // Two things a failed reading can actually use: getting signed back in, and
  // a report worth pasting into an issue.
  readonly property bool signedOut: failed && failureReason === "signed-out"

  function logIn() {
    Commons.Util.execDetached("omarchy-launch-terminal agy login")
  }

  function copyDiagnostics() {
    diagnostics.running = true
  }

  // A quoted argument, so a setting like "Clock time" arrives intact and still
  // matches the value the override is compared against.
  function shellQuote(value) {
    return "'" + String(value === undefined || value === null ? "" : value).replace(/'/g, "'\\''") + "'"
  }

  function choose(kind, value, seed) {
    Commons.Util.execDetached(shellQuote(root.toggleHelper) + " " + kind + " " + value + " " + shellQuote(seed))
  }

  function chooseProvider(value) { choose("provider", value, providerSetting) }
  function chooseWindow(value) { choose("window", value, metricSetting) }
  function chooseReset(value) { choose("reset", value, resetSetting) }
  function chooseLabel(value) { choose("label", value, labelSetting) }

  function flipProvider() { chooseProvider(provider === "claude" ? "gemini" : "claude") }
  function flipWindow() { chooseWindow(window === "weekly" ? "fivehour" : "weekly") }
  // Urgent only for the meter the bar is actually showing. The old rule ("any
  // bucket under 20%") kept the icon lit by windows the label never mentions.
  readonly property bool low: headline !== null && typeof headline.remaining === "number"
    && headline.remaining >= 0 && headline.remaining < lowFraction

  // Drain rate and how long the meter lasts at it. Reading the raw number
  // tells you where you are; the rate tells you whether you will make it.
  function paceText(pace, remaining) {
    if (!pace || typeof pace.perHour !== "number") return ""
    if (remaining === 0) return strings.t("pace.emptyNow")
    if (pace.perHour > -0.005) return strings.t("pace.holding")
    var rate = Math.abs(pace.perHour) * 100
    var text = strings.t("pace.rate").arg(rate < 10 ? rate.toFixed(1) : String(Math.round(rate)))
    if (typeof pace.emptyInMs === "number" && pace.emptyInMs > 0) {
      text += " \u00b7 " + strings.t("pace.empty").arg(spanText(pace.emptyInMs))
    }
    return text
  }

  // "Runs out 4h before the reset" when the two numbers disagree, which is the
  // thing every other quota screen makes you work out yourself.
  function verdictText(verdict) {
    if (!verdict || typeof verdict.kind !== "string") return ""
    if (verdict.kind === "short" && verdict.marginMs > 0) {
      return strings.t("verdict.short").arg(spanText(verdict.marginMs))
    }
    if (verdict.kind === "lasts" && verdict.marginMs > 0) {
      return strings.t("verdict.spare").arg(spanText(verdict.marginMs))
    }
    if (verdict.kind === "lasts") return strings.t("verdict.lasts")
    return ""
  }

  // What a row says under its meter: the warning when there is one, else the rate.
  function rowNote(pace, remaining, verdict) {
    if (verdict && verdict.kind === "short") return verdictText(verdict)
    return paceText(pace, remaining)
  }

  function paceSuffix(pace, remaining) {
    var note = paceText(pace, remaining)
    return note ? " (" + note + ")" : ""
  }

  function spanText(ms) {
    var minutes = Math.max(0, Math.round(ms / 60000))
    var days = Math.floor(minutes / 1440)
    var hours = Math.floor((minutes % 1440) / 60)
    if (days > 0) return strings.t("reset.days").arg(days).arg(hours)
    if (hours > 0) return strings.t("reset.hours").arg(hours).arg(minutes % 60)
    return strings.t("reset.minutes").arg(minutes)
  }

  readonly property string refillNote: {
    var info = root.refill
    if (!info || !Array.isArray(info.buckets) || info.buckets.length === 0) return ""
    if (root.nowMs - (Number(info.at) || 0) > 3 * 24 * 3600 * 1000) return ""
    var parts = []
    for (var i = 0; i < info.buckets.length; i++) {
      var item = info.buckets[i] || {}
      var name = String(item.label || item.id || "")
      if (!name) continue
      var key = item.movedDeadline ? "refill.new" : "refill.kept"
      parts.push(strings.t(key).arg(name).arg(root.age(info.at, root.nowMs)))
    }
    return parts.join("; ")
  }

  function percentOf(value) {
    if (typeof value !== "number" || value < 0) return strings.t("widget.unknown")
    return Commons.I18n.formatNumber(Math.round(value * 100)) + "%"
  }

  function age(ms, now) {
    if (!ms) return ""
    var minutes = Math.max(0, Math.round((now - ms) / 60000))
    if (minutes < 1) return strings.t("age.now")
    if (minutes < 60) return strings.t("age.minutes").arg(minutes)
    var hours = Math.round(minutes / 60)
    if (hours < 24) return strings.t("age.hours").arg(hours)
    return strings.t("age.days").arg(Math.round(hours / 24))
  }

  function resetText(resetsAt, now) {
    if (!resetsAt) return ""
    if (resetStyle !== "clock") return countdown(resetsAt, now)
    var when = Date.parse(resetsAt)
    if (isNaN(when)) return ""
    return Qt.formatDateTime(new Date(when), "ddd HH:mm")
  }

  function countdown(resetsAt, now) {
    if (!resetsAt) return ""
    var when = Date.parse(resetsAt)
    if (isNaN(when)) return ""
    var seconds = (when - now) / 1000
    if (seconds <= 0) return strings.t("reset.now")
    var minutes = Math.round(seconds / 60)
    var days = Math.floor(minutes / 1440)
    var hours = Math.floor((minutes % 1440) / 60)
    if (days > 0) return strings.t("reset.days").arg(days).arg(hours)
    if (hours > 0) return strings.t("reset.hours").arg(hours).arg(minutes % 60)
    return strings.t("reset.minutes").arg(minutes)
  }

  // Hiding the number only makes sense for a percentage; a countdown is the
  // whole point of the other two modes.
  readonly property bool healthy: labelMode === "percent" && hideAbove > 0 && answered
    && headline !== null && typeof headline.remaining === "number"
    && headline.remaining * 100 >= hideAbove

  readonly property string labelValue: {
    if (!headline) return strings.t("widget.unknown")
    if (labelMode === "reset") {
      var left = resetText(String(headline.resetsAt || ""), nowMs)
      if (left !== "") return left
    }
    if (labelMode === "empty" && headline.pace && typeof headline.pace.emptyInMs === "number"
        && headline.pace.emptyInMs > 0) {
      return spanText(headline.pace.emptyInMs)
    }
    return percentOf(headline.remaining)
  }

  readonly property string label: {
    if (!answered) return failed ? strings.t("widget.failedLabel") : strings.t("widget.loading")
    // Above the threshold the number steps aside and only the glyph stays, so
    // a healthy day is quiet but still clickable.
    if (healthy) return "\u{f028a}"
    return "\u{f028a} " + labelValue
  }

  readonly property string tooltip: {
    if (!answered) return failed ? (failure || strings.t("widget.failed")) : strings.t("widget.loading")
    var words = strings.t(window === "fivehour" ? "widget.fivehour"
      : (window === "lowest" ? "widget.tightest" : "widget.week"))
    var parts = [root.providerName + " \u00b7 " + words]
    for (var i = 0; i < rows.length; i++) {
      var row = rows[i]
      var line = row.title + " " + percentOf(row.remaining) + " " + strings.t("widget.left") + paceSuffix(row.pace, row.remaining)
      var verdict = verdictText(row.verdict)
      if (verdict !== "") line += " \u2014 " + verdict
      parts.push(line)
    }
    if (failed) parts.push(strings.t("widget.staleAge").arg(root.age(root.fetchedAtMs, Date.now())))
    if (failed && hint) parts.push(hint)
    return parts.join("   \u00b7   ")
  }

  function apply(raw) {
    var parsed
    try {
      parsed = JSON.parse(String(raw))
    } catch (error) {
      failed = true
      failure = strings.t("widget.unreadable")
      refreshing = false
      return
    }
    if (!parsed || typeof parsed !== "object") {
      failed = true
      failure = strings.t("widget.unreadable")
      hint = strings.t("widget.unreadableHint")
      refreshing = false
      watchdog.stop()
      return
    }
    groups = Array.isArray(parsed.groups) ? parsed.groups : []
    failed = !parsed.ok
    failure = String(parsed.error || "")
    failureReason = String(parsed.reason || "")
    hint = String(parsed.hint || "")
    fetchedAtMs = Number(parsed.fetchedAt) || 0
    refill = parsed.refill || null
    answered = groups.length > 0
    refreshing = false
    stalled = false
    watchdog.stop()
  }

  // force skips the reader's ten-second freshness window, so a right-click is
  // a real probe rather than a repeat of the last answer.
  function refresh(force) {
    if (helperProc.running) return
    helperProc.command = ["bash", "-lc", helperPath(force)]
    refreshing = true
    stalled = false
    helperProc.running = true
    watchdog.restart()
  }

  function helperPath(force) {
    return helper + (force ? " --json --force" : " --json")
  }

  // The reader gives up on `agy` after 45s; this is the widget's own patience
  // with the wrapper, so a wedged shell or a killed process still frees the
  // timer instead of leaving the meter frozen on one reading.
  Process {
    id: diagnostics
    command: ["bash", "-lc", '"' + root.helper + '" --doctor | wl-copy']
    onExited: {
      root.copied = true
      copiedTimer.restart()
    }
  }

  Timer {
    id: copiedTimer
    interval: 4000
    onTriggered: root.copied = false
  }

  Timer {
    id: watchdog
    interval: 70000
    repeat: false
    onTriggered: {
      if (helperProc.running) {
        helperProc.running = false
        root.failed = true
        root.hint = strings.t("widget.timedOut")
      }
      root.refreshing = false
      root.stalled = true
    }
  }

  function close() {
    popupOpen = false
  }

  function togglePopup() {
    popupOpen = !popupOpen
    if (popupOpen) {
      settingsOpen = false
      refresh()
    }
  }

  // A keybinding can open the same card the icon does, and ask for a fresh
  // reading on its own: `omarchy-shell lukexodus.agy-quota toggle`.
  IpcHandler {
    target: "lukexodus.agy-quota"
    function toggle(): void { root.togglePopup() }
    function refresh(): void { root.refresh() }
    // The middle-click, and the provider switch, for a keybinding.
    function flipWindow(): void { root.flipWindow() }
    function settings(): void {
      root.popupOpen = true
      root.settingsOpen = true
    }
    function flipProvider(): void { root.flipProvider() }
  }

  Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // The record the previous reading left behind. Painting it first means a
  // shell reload shows the last numbers at once instead of a placeholder
  // until the first network call comes back.
  FileView {
    id: cacheFile
    path: root.cacheDir + "/last.json"
    printErrors: false
    onLoaded: root.apply(text())
  }

  // The window a middle-click picked, if any. Absent means the setting decides.
  FileView {
    id: windowFile
    path: root.stateDir + "/window.json"
    watchChanges: true
    // Absent until the first middle-click, which is not a problem to log.
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var parsed = null
      try {
        parsed = JSON.parse(text())
      } catch (error) {
        parsed = null
      }
      root.windowOverride = parsed && typeof parsed.metric === "string" ? parsed.metric : ""
      root.windowSeed = parsed && typeof parsed.seed === "string" ? parsed.seed : ""
    }
    onLoadFailed: {
      root.windowOverride = ""
      root.windowSeed = ""
    }
  }

  // The provider a keybinding picked, if any. Absent means the setting decides.
  FileView {
    id: providerFile
    path: root.stateDir + "/provider.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var parsed = null
      try {
        parsed = JSON.parse(text())
      } catch (error) {
        parsed = null
      }
      root.providerOverride = parsed && typeof parsed.provider === "string" ? parsed.provider : ""
      root.providerSeed = parsed && typeof parsed.seed === "string" ? parsed.seed : ""
    }
    onLoadFailed: {
      root.providerOverride = ""
      root.providerSeed = ""
    }
  }

  // The reset style and the label a control in the card picked, if any.
  FileView {
    id: resetFile
    path: root.stateDir + "/reset.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var parsed = null
      try {
        parsed = JSON.parse(text())
      } catch (error) {
        parsed = null
      }
      root.resetOverride = parsed && typeof parsed.style === "string" ? parsed.style : ""
      root.resetSeed = parsed && typeof parsed.seed === "string" ? parsed.seed : ""
    }
    onLoadFailed: {
      root.resetOverride = ""
      root.resetSeed = ""
    }
  }

  FileView {
    id: labelFile
    path: root.stateDir + "/label.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var parsed = null
      try {
        parsed = JSON.parse(text())
      } catch (error) {
        parsed = null
      }
      root.labelOverride = parsed && typeof parsed.style === "string" ? parsed.style : ""
      root.labelSeed = parsed && typeof parsed.seed === "string" ? parsed.seed : ""
    }
    onLoadFailed: {
      root.labelOverride = ""
      root.labelSeed = ""
    }
  }

  // The on/off switch itself. Watching the file means a keybinding flips it
  // without a shell restart, and the choice survives one.
  FileView {
    id: pausedFile
    path: root.stateDir + "/paused"
    watchChanges: true
    // Absent means switched on, which is not a problem worth logging.
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.paused = text().trim() === "1"
    onLoadFailed: root.paused = false
  }

  onPausedChanged: if (paused) popupOpen = false

  Process {
    id: helperProc
    command: ["bash", "-lc", root.helper + " --json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.apply(text)
    }
    onExited: root.refreshing = false
  }

  // One reading at startup and every interval after it. A failed reading
  // leaves the last numbers on the bar; the next tick tries again. Switched
  // off, no timer runs at all.
  Timer {
    interval: root.intervalSeconds * 1000
    repeat: true
    running: root.bar !== null && !root.paused
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // Sessions land in agy's own history file. Its mtime is a cheap "work just
  // happened" signal: one stat per couple of minutes, so the meter can answer
  // right after a session ends without polling agy (seconds per call) oftener.
  property double activitySeen: 0
  readonly property string activityFile: (Quickshell.env("HOME") || "") + "/.gemini/antigravity-cli/history.jsonl"

  Timer {
    interval: 120000
    repeat: true
    running: root.bar !== null && !root.paused && root.activityRefresh
    triggeredOnStart: true
    onTriggered: if (!activityStat.running) activityStat.running = true
  }

  Process {
    id: activityStat
    command: ["stat", "-c", "%Y", root.activityFile]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var stamp = parseInt(String(text).trim(), 10) || 0
        if (stamp <= root.activitySeen) return
        root.activitySeen = stamp
        // A reading taken moments ago already covers this session.
        if (Date.now() - root.fetchedAtMs < 120000) return
        root.refresh()
      }
    }
  }

  // The countdowns only move while someone is looking at them.
  Timer {
    interval: 30000
    repeat: true
    running: root.popupOpen
    onTriggered: root.nowMs = Date.now()
  }

  property double fetchedAtMs: 0

  WidgetButton {
    id: button
    anchors.fill: parent
    visible: !root.paused
    bar: root.bar
    text: root.label
    active: root.low && root.answered
    // Dimmed rather than blank: the number is real, just older than the timer
    // wanted it to be.
    dimmed: root.failed && root.answered
    tooltipText: root.tooltip
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton) {
        root.flipWindow()
        return
      }
      if (mouseButton === Qt.RightButton) {
        root.refresh(true)
        return
      }
      root.popupOpen = !root.popupOpen
      if (root.popupOpen) {
        root.settingsOpen = false
        root.refresh(true)
      }
    }
  }

  // A bucket's last two days as thin bars, so a drain that is about to fall
  // off a cliff looks different from one that has been flat for a day.
  component Sparkline: Item {
    id: spark
    property var points: []
    property color tone: Commons.Color.accent
    implicitHeight: Style.space(12)
    // Capped and right-anchored: with three samples the strip should look like
    // three thin bars against the right edge, not three blocks filling the row.
    readonly property real step: Math.min(Style.space(3), width / Math.max(1, points.length))
    // Scaled to the series' own range rather than 0-100%: the meter above
    // already says how much is left, so this only has to show the shape. The
    // floor on the range keeps a flat day from looking like a cliff.
    readonly property var window: {
      var low = 1
      var high = 0
      for (var i = 0; i < points.length; i++) {
        var value = Math.max(0, Math.min(1, Number(points[i][1]) || 0))
        if (value < low) low = value
        if (value > high) high = value
      }
      var half = Math.max((high - low) / 2, 0.03)
      var middle = (high + low) / 2
      var floor = Math.max(0, middle - half)
      return { low: floor, high: Math.max(Math.min(1, middle + half), floor + 0.06) }
    }
    readonly property real span: window.high - window.low
    // The data's own range, before the display window pads it.
    readonly property var extent: {
      var low = 1
      var high = 0
      for (var i = 0; i < points.length; i++) {
        var value = Math.max(0, Math.min(1, Number(points[i][1]) || 0))
        if (value < low) low = value
        if (value > high) high = value
      }
      return { low: low, high: high }
    }
    // Fewer than four samples, or a flat series, says nothing: an even row of
    // ticks, or a barcode at 100%, is decoration rather than data.
    readonly property bool meaningful: points.length >= 4 && (extent.high - extent.low) >= 0.02

    Repeater {
      model: spark.points

      delegate: Rectangle {
        required property var modelData
        required property int index
        readonly property real raw: Math.max(0, Math.min(1, Number(modelData[1]) || 0))
        readonly property real value: Math.max(0, Math.min(1, (raw - spark.window.low) / spark.span))
        x: Math.round(spark.width - (spark.points.length - index) * spark.step)
        width: Math.max(1, Math.round(spark.step) - 1)
        height: Math.max(1, Math.round(value * spark.height))
        y: spark.height - height
        radius: Math.min(width / 2, Style.space(1))
        color: spark.tone
        opacity: 0.7
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(320))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: strings.t("popup.title")
        color: Commons.Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }

      // When the last refill happened, and whether it moved the weekly clock:
      // that difference is a new week versus a banked (or holiday) reset.
      Text {
        textFormat: Text.PlainText
        visible: root.refillNote !== "" && !root.settingsOpen
        width: parent.width
        wrapMode: Text.WordWrap
        text: root.refillNote
        color: Commons.Color.accent
        opacity: 0.7
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Text {
        textFormat: Text.PlainText
        visible: root.providerFallback
        width: parent.width
        wrapMode: Text.WordWrap
        text: strings.t("popup.fallback")
        color: Commons.Color.popups.text
        opacity: 0.45
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Repeater {
        model: root.rows

        delegate: Column {
          id: row
          required property var modelData
          visible: !root.settingsOpen
          readonly property string resetText: root.resetText(modelData.resetsAt, root.nowMs)
          readonly property real fill: Math.max(0, Math.min(1, modelData.remaining < 0 ? 0 : modelData.remaining))
          width: column.width
          spacing: Style.space(4)

          Item {
            width: row.width
            height: figureRow.implicitHeight

            Text {
              id: rowName
              textFormat: Text.PlainText
              text: row.modelData.title
              color: Commons.Color.popups.text
              opacity: 0.72
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              anchors.left: parent.left
              anchors.right: figureRow.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              elide: Text.ElideRight
            }

            Row {
              id: figureRow
              spacing: Style.space(8)
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter

              // The number answers "how much is left"; the reset is the
              // footnote, so it is a size smaller and dimmer.
              Text {
                id: figure
                textFormat: Text.PlainText
                text: root.percentOf(row.modelData.remaining)
                color: row.modelData.low ? Commons.Color.urgent : Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                font.bold: true
              }

              Text {
                id: resetLabel
                textFormat: Text.PlainText
                text: row.resetText
                visible: text !== ""
                color: Commons.Color.popups.text
                opacity: 0.6
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                anchors.verticalCenter: parent.verticalCenter
              }
            }
          }

          // What is left of the window, as a meter rather than a number alone.
          // A bucket whose figure couldn't be read draws an empty track.
          Rectangle {
            width: row.width
            height: Style.space(4)
            radius: height / 2
            color: Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent)

            Rectangle {
              width: parent.width * row.fill
              height: parent.height
              radius: parent.radius
              color: row.modelData.low ? Commons.Color.urgent : Commons.Color.accent
            }
          }

          // How fast it is going and how long it lasts: the number /usage
          // makes you work out yourself, plus the shape of the last two days.
          Item {
            width: row.width
            height: visible ? Math.max(paceLabel.implicitHeight, spark.implicitHeight) : 0
            visible: paceLabel.text !== "" || spark.meaningful

            Text {
              id: paceLabel
              textFormat: Text.PlainText
              text: root.rowNote(row.modelData.pace, row.modelData.remaining, row.modelData.verdict)
              color: row.modelData.verdict && row.modelData.verdict.kind === "short"
                ? Commons.Color.urgent : Commons.Color.popups.text
              opacity: row.modelData.verdict && row.modelData.verdict.kind === "short" ? 1 : 0.62
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              anchors.left: parent.left
              anchors.right: spark.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              elide: Text.ElideRight
            }

            Sparkline {
              id: spark
              points: row.modelData.series || []
              tone: row.modelData.low ? Commons.Color.urgent : Commons.Color.accent
              visible: meaningful
              width: meaningful ? Style.space(72) : 0
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
            }
          }
        }
      }

      Text {
        textFormat: Text.PlainText
        visible: root.rows.length === 0 && !root.settingsOpen
        width: parent.width
        wrapMode: Text.WordWrap
        text: strings.t("popup.loading")
        color: Commons.Color.popups.text
        opacity: 0.72
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }

      Text {
        textFormat: Text.PlainText
        width: parent.width
        wrapMode: Text.WordWrap
        visible: !root.settingsOpen
        text: root.failed
          ? (strings.t("popup.stale") + (root.hint ? "\n" + root.hint : ""))
          : strings.t("popup.updated").arg(root.age(root.fetchedAtMs, root.nowMs))
        color: root.failed ? Commons.Color.urgent : Commons.Color.popups.text
        opacity: root.failed ? 1 : 0.6
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      // The controls live here rather than in a dialog, because this is where
      // you notice you want a different one. Each choice writes a small
      // override under ~/.local/state/agy-quota that the widget watches, so it
      // takes effect at once and survives a restart.
      Column {
        id: settingsPage
        width: parent.width
        visible: root.settingsOpen
        spacing: Style.space(8)

        Text {
          textFormat: Text.PlainText
          text: strings.t("panel.provider")
          color: Commons.Color.popups.text
          opacity: 0.55
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        Row {
          spacing: Style.space(6)

          Button {
            text: "Gemini"
            fontSize: Style.font.caption
            bordered: true
            selected: root.provider === "gemini"
            onClicked: root.chooseProvider("gemini")
          }

          Button {
            text: "Claude/GPT"
            fontSize: Style.font.caption
            bordered: true
            selected: root.provider === "claude"
            onClicked: root.chooseProvider("claude")
          }
        }

        Text {
          textFormat: Text.PlainText
          text: strings.t("panel.window")
          color: Commons.Color.popups.text
          opacity: 0.55
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        Row {
          spacing: Style.space(6)

          Button {
            text: strings.t("panel.week")
            fontSize: Style.font.caption
            bordered: true
            selected: root.window === "weekly"
            onClicked: root.chooseWindow("weekly")
          }

          Button {
            text: strings.t("panel.fivehour")
            fontSize: Style.font.caption
            bordered: true
            selected: root.window === "fivehour"
            onClicked: root.chooseWindow("fivehour")
          }

          Button {
            text: strings.t("panel.tightest")
            fontSize: Style.font.caption
            bordered: true
            selected: root.window === "lowest"
            onClicked: root.chooseWindow("lowest")
          }
        }

        Text {
          textFormat: Text.PlainText
          text: strings.t("panel.reset")
          color: Commons.Color.popups.text
          opacity: 0.55
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        Row {
          spacing: Style.space(6)

          Button {
            text: strings.t("panel.relative")
            fontSize: Style.font.caption
            bordered: true
            selected: root.resetStyle === "relative"
            onClicked: root.chooseReset("relative")
          }

          Button {
            text: strings.t("panel.clock")
            fontSize: Style.font.caption
            bordered: true
            selected: root.resetStyle === "clock"
            onClicked: root.chooseReset("clock")
          }
        }

        Text {
          textFormat: Text.PlainText
          text: strings.t("panel.label")
          color: Commons.Color.popups.text
          opacity: 0.55
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        Row {
          spacing: Style.space(6)

          Button {
            text: strings.t("panel.percent")
            fontSize: Style.font.caption
            bordered: true
            selected: root.labelMode === "percent"
            onClicked: root.chooseLabel("percent")
          }

          Button {
            text: strings.t("panel.timeLeft")
            fontSize: Style.font.caption
            bordered: true
            selected: root.labelMode === "empty"
            onClicked: root.chooseLabel("empty")
          }

          Button {
            text: strings.t("panel.resetLabel")
            fontSize: Style.font.caption
            bordered: true
            selected: root.labelMode === "reset"
            onClicked: root.chooseLabel("reset")
          }
        }
      }

      // The hint explains the clicks; the buttons are what you press. Each
      // gets its own line, so both stay on one line at caption size.
      Item {
        width: column.width
        height: hintLabel.visible
          ? hintLabel.implicitHeight + Style.space(6) + actions.implicitHeight
          : actions.implicitHeight

        Text {
          id: hintLabel
          textFormat: Text.PlainText
          visible: !root.settingsOpen
          text: root.copied ? strings.t("popup.copied") : strings.t("popup.hint")
          color: Commons.Color.popups.text
          opacity: 0.6
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          width: parent.width
          elide: Text.ElideRight
          anchors.left: parent.left
          anchors.top: parent.top
        }

        Row {
          id: actions
          spacing: Style.space(6)
          anchors.right: parent.right
          anchors.bottom: parent.bottom

          // The quota page and the controls, side by side in the same card.
          Button {
            text: root.settingsOpen ? strings.t("panel.done") : strings.t("panel.open")
            fontSize: Style.font.caption
            onClicked: root.settingsOpen = !root.settingsOpen
          }

          // Signed out is the one failure the card can fix: run the login in a
          // terminal, where the browser hand-off can actually happen.
          Button {
            visible: root.signedOut
            text: strings.t("popup.logIn")
            fontSize: Style.font.caption
            onClicked: {
              root.popupOpen = false
              root.logIn()
            }
          }

          // Anything that broke is worth a paste-ready report.
          Button {
            visible: root.failed
            text: strings.t("popup.diagnostics")
            fontSize: Style.font.caption
            onClicked: root.copyDiagnostics()
          }

          // The same switch the keybinding flips, so the meter can be put away
          // when no agent is being run.
          Button {
            id: turnOff
            text: strings.t("popup.turnOff")
            fontSize: Style.font.caption
            onClicked: {
              root.popupOpen = false
              Commons.Util.execDetached(root.toggleHelper + " off")
            }
          }
        }
      }
    }
  }
}
