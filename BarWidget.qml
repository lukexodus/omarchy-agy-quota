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

  // Every limit window in the record, flattened: the popup draws one line per
  // bucket, whatever group it belongs to, and the bar reads the lowest of them.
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
          low: remaining >= 0 && remaining < 0.2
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

  // The weekly Gemini meter is the one that runs out first and the one the
  // 5-hour window refills under, so it is what the bar shows.
  readonly property var headline: findBucket("gemini-weekly")
  readonly property real lowest: {
    var value = -1
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].remaining >= 0 && (value < 0 || rows[i].remaining < value)) value = rows[i].remaining
    }
    return value
  }
  readonly property bool low: lowest >= 0 && lowest < 0.2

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

  readonly property string label: {
    if (!answered) return failed ? strings.t("widget.failedLabel") : strings.t("widget.loading")
    return "\u{f028a} " + percentOf(headline ? headline.remaining : -1)
  }

  readonly property string tooltip: {
    if (!answered) return failed ? (failure || strings.t("widget.failed")) : strings.t("widget.loading")
    var parts = []
    for (var i = 0; i < rows.length; i++) {
      parts.push(rows[i].title + " " + percentOf(rows[i].remaining) + " " + strings.t("widget.left"))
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
    hint = String(parsed.hint || "")
    fetchedAtMs = Number(parsed.fetchedAt) || 0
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
    if (popupOpen) refresh()
  }

  // A keybinding can open the same card the icon does, and ask for a fresh
  // reading on its own: `omarchy-shell lukexodus.agy-quota toggle`.
  IpcHandler {
    target: "lukexodus.agy-quota"
    function toggle(): void { root.togglePopup() }
    function refresh(): void { root.refresh() }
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
      if (mouseButton === Qt.RightButton) {
        root.refresh(true)
        return
      }
      root.popupOpen = !root.popupOpen
      if (root.popupOpen) root.refresh(true)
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

      Repeater {
        model: root.rows

        delegate: Column {
          id: row
          required property var modelData
          readonly property string resetText: root.countdown(modelData.resetsAt, root.nowMs)
          readonly property real fill: Math.max(0, Math.min(1, modelData.remaining < 0 ? 0 : modelData.remaining))
          width: column.width
          spacing: Style.space(4)

          Item {
            width: row.width
            height: figure.implicitHeight

            Text {
              id: rowName
              textFormat: Text.PlainText
              text: row.modelData.title
              color: Commons.Color.popups.text
              opacity: 0.72
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              anchors.left: parent.left
              anchors.right: figure.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              elide: Text.ElideRight
            }

            Text {
              id: figure
              textFormat: Text.PlainText
              text: root.percentOf(row.modelData.remaining) + (row.resetText ? "   " + row.resetText : "")
              color: row.modelData.low ? Commons.Color.urgent : Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              font.bold: true
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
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
        }
      }

      Text {
        textFormat: Text.PlainText
        visible: root.rows.length === 0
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
        text: root.failed
          ? (strings.t("popup.stale") + (root.hint ? "\n" + root.hint : ""))
          : strings.t("popup.updated").arg(root.age(root.fetchedAtMs, root.nowMs))
        color: root.failed ? Commons.Color.urgent : Commons.Color.popups.text
        opacity: root.failed ? 1 : 0.55
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Item {
        width: column.width
        height: Math.max(hintLabel.implicitHeight, turnOff.implicitHeight)

        Text {
          id: hintLabel
          textFormat: Text.PlainText
          text: strings.t("popup.hint")
          color: Commons.Color.popups.text
          opacity: 0.45
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          width: Math.max(1, parent.width - turnOff.width - Style.space(10))
          wrapMode: Text.WordWrap
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
        }

        // The same switch the keybinding flips, so the meter can be put away
        // when no agent is being run.
        Button {
          id: turnOff
          text: strings.t("popup.turnOff")
          fontSize: Style.font.caption
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          onClicked: {
            root.popupOpen = false
            Commons.Util.execDetached(root.toggleHelper + " off")
          }
        }
      }
    }
  }
}
