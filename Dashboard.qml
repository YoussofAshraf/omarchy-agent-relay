import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Agent Relay Dashboard: a responsive native Hyprland window (FloatingWindow)
// showing live agent usage, the bound project and session, handoff controls
// with an optional note, recent handoff history, and every plugin setting.
//
// Loaded by Omarchy Shell as the plugin's `panel` entry point.
// All work goes through bin/agent-relay and `omarchy bar set` (argv arrays,
// no shell interpolation). All displayed text uses PlainText.
Item {
  id: root

  property var shell: null
  property var manifest: null
  property bool opened: false

  readonly property string pluginId: manifest && manifest.id
    ? String(manifest.id) : "io.github.youssofashraf.agent-relay"
  readonly property string cli: decodeURIComponent(Qt.resolvedUrl("bin/agent-relay").toString().replace(/^file:\/\//, ""))
  readonly property string homeDir: Quickshell.env("HOME") || ""

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // Theme colors
  readonly property color bg: Commons.Color.menu.background
  readonly property color fg: Commons.Color.menu.text
  readonly property color muted: Util.alpha(fg, 0.62)
  readonly property color subtleBg: Util.alpha(fg, 0.05)
  readonly property color cardBorder: Util.alpha(fg, 0.14)
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: Commons.Color.urgent
  readonly property string fontFamily: Style.font.family

  // Live settings read from ~/.config/omarchy/shell.json
  property var cfg: Model.parseWidgetSettings("", pluginId)
  property var status: null
  property var history: []
  property real now: Date.now()

  property string activeTab: "overview"   // compact mode: overview | history | settings
  property string rightTab: "history"     // wide mode right column: history | settings
  property string noteText: ""
  property string orderDraft: ""
  property string memoryDraft: ""
  property string refreshDraft: ""
  property string pendingTarget: ""
  property string toastText: ""
  property bool toastIsError: false

  readonly property var currentAgent: Model.find(status, status ? status.current : "")
  readonly property bool busy: handoffProc.running || cleanProc.running || approveProc.running || saveProc.running
  readonly property bool alert: status !== null && status.alert
  readonly property var approvedDirs: status && Array.isArray(status.approvedDirs) ? status.approvedDirs : []
  readonly property bool currentProjectApproved: {
    if (!status || status.activeDir === "") return false
    var h = Model.cleanDir(homeDir)
    var list = approvedDirs.concat(cfg.autoHandoffDirs || [])
    for (var i = 0; i < list.length; i++) {
      if (Model.cleanDir(list[i], h) === status.activeDir) return true
    }
    return false
  }

  function open(payloadJson) {
    if (payloadJson && typeof payloadJson === "string") {
      try {
        var p = JSON.parse(payloadJson)
        if (p && (p.tab === "history" || p.tab === "settings" || p.tab === "overview")) {
          activeTab = p.tab
          if (p.tab === "history" || p.tab === "settings") rightTab = p.tab
        }
      } catch (e) {}
    }
    if (opened) {
      Quickshell.execDetached(["hyprctl", "dispatch", 'hl.dsp.focus({ window = "title:^' + strings.t("title") + '$" })'])
      refreshAll()
      return
    }
    opened = true
    toastText = ""
    configView.reload()
    refreshAll()
  }

  function close() {
    opened = false
    toastTimer.stop()
  }

  function dismiss() {
    if (!opened) return
    if (shell && typeof shell.hide === "function") shell.hide(pluginId)
    else close()
  }

  function showToast(msg, isErr) {
    toastText = Model.text(msg, 240)
    toastIsError = isErr === true
    toastTimer.restart()
  }

  function displayDir(path) {
    if (!path) return ""
    return homeDir !== "" && path.indexOf(homeDir) === 0 ? "~" + path.slice(homeDir.length) : path
  }

  function displaySession(ref) {
    if (!ref) return ""
    var idx = ref.lastIndexOf("/")
    return idx >= 0 ? ref.slice(idx + 1) : ref
  }

  function agentName(id) {
    var a = Model.find(status, id)
    return a ? a.name : id
  }

  function formatDuration(minutes) {
    if (minutes <= 0) return ""
    var d = Model.durationParts(minutes)
    var text = strings.t(d[0])
    for (var i = 1; i < d.length; i++) text = text.arg(Commons.I18n.formatNumber(d[i]))
    return text
  }

  function baseArgs() {
    var args = [cli]
    if (cfg.mock) args.push("--mock")
    args = args.concat(["--threshold", String(cfg.threshold), "--order", cfg.order, "--via", cfg.via, "--active-window", String(cfg.activeWindowMin)])
    if (cfg.memory !== "") args.push("--memory", cfg.memory)
    if (cfg.handoffMaxAgeDays > 0) args.push("--max-age", String(cfg.handoffMaxAgeDays))
    return args
  }

  function syncDrafts() {
    orderDraft = cfg.order
    memoryDraft = cfg.memory
    refreshDraft = String(cfg.refreshSec)
  }

  function reloadConfig() {
    cfg = Model.parseWidgetSettings(configView.text(), pluginId)
    syncDrafts()
  }

  function refreshAll() {
    refreshStatus()
    refreshHistory()
  }

  function refreshStatus() {
    if (statusProc.running) return
    statusProc.command = baseArgs().concat(["status", "--json"])
    statusProc.running = true
  }

  function refreshHistory() {
    if (logProc.running) return
    logProc.command = baseArgs().concat(["log", "--json", "25"])
    logProc.running = true
  }

  function handoff(to) {
    if (busy || !status || status.current === "" || !Model.validId(to)) return
    if (status.activeDir === "" || status.contextId === "") {
      showToast(strings.t("error.noProject"), true)
      return
    }
    pendingTarget = to
    var cmd = baseArgs().concat(["handoff", "--from", status.current, "--to", to, "--context", status.contextId])
    var trimmedNote = noteText.trim()
    if (trimmedNote !== "") {
      cmd.push("--note-stdin")
      handoffProc.pendingStdin = trimmedNote.slice(0, 2000)
      handoffProc.stdinEnabled = true
    } else {
      handoffProc.pendingStdin = ""
      handoffProc.stdinEnabled = false
    }
    handoffProc.command = cmd
    handoffProc.running = true
  }

  function cleanContext(contextId, fallbackDir) {
    if (busy) return
    if (Model.validContextId(contextId)) {
      cleanProc.pendingStdin = ""
      cleanProc.stdinEnabled = false
      cleanProc.command = baseArgs().concat(["clean", "--context", contextId])
      cleanProc.running = true
    } else if (fallbackDir) {
      cleanProc.pendingStdin = fallbackDir + "\n"
      cleanProc.stdinEnabled = true
      cleanProc.command = baseArgs().concat(["clean", "--dir-stdin"])
      cleanProc.running = true
    }
  }

  function runMock(args) {
    if (!cfg.mock) return
    Quickshell.execDetached([cli, "mock"].concat(args))
    refreshSoon.restart()
  }

  function openHandoffFile(path) {
    if (Model.isHandoffPath(path)) Quickshell.execDetached(["xdg-open", path])
  }

  function saveSetting(key, value) {
    if (saveProc.running) return
    saveProc.pendingKey = key
    saveProc.command = ["omarchy", "bar", "set", pluginId, key, JSON.stringify(value), "--json"]
    saveProc.running = true
  }

  function toggleApproveActive() {
    if (busy || !status || !Model.validContextId(status.contextId)) return
    approveProc.pendingStdin = ""
    approveProc.stdinEnabled = false
    approveProc.command = baseArgs().concat(["approve", "--toggle", "--context", status.contextId])
    approveProc.running = true
  }

  function removeApprovedDir(entry) {
    if (busy || !entry) return
    approveProc.pendingStdin = entry + "\n"
    approveProc.stdinEnabled = true
    approveProc.command = baseArgs().concat(["approve", "--remove-stdin"])
    approveProc.running = true
  }

  // ---------- Config watcher & processes ----------

  FileView {
    id: configView
    path: root.homeDir + "/.config/omarchy/shell.json"
    preload: false
    watchChanges: root.opened
    printErrors: false
    onLoaded: {
      root.reloadConfig()
      if (root.opened) root.refreshAll()
    }
    onFileChanged: reload()
  }

  Process {
    id: statusProc
    stdout: StdioCollector { id: statusOut }
    stderr: StdioCollector { id: statusErr }
    onExited: function(exitCode) {
      if (exitCode === 0) {
        var s = Model.parseStatus(statusOut.text)
        if (s) {
          root.status = s
          root.now = Date.now()
        }
      } else {
        root.showToast(Model.text(statusErr.text, 200) || strings.t("error.status"), true)
      }
    }
  }

  Process {
    id: logProc
    stdout: StdioCollector { id: logOut }
    onExited: function(exitCode) {
      if (exitCode === 0) root.history = Model.parseLog(logOut.text)
    }
  }

  Process {
    id: handoffProc
    property string pendingStdin: ""
    stdout: StdioCollector { id: handoffOut }
    stderr: StdioCollector { id: handoffErr }
    onStarted: {
      if (stdinEnabled) {
        write(pendingStdin)
        pendingStdin = ""
        stdinEnabled = false
      }
    }
    onExited: function(exitCode) {
      pendingStdin = ""
      if (exitCode === 0) {
        var where = (handoffErr.text.match(/^opened: (t3|desktop|terminal)$/m) || [])[1] || "terminal"
        root.noteText = ""
        root.showToast(strings.t("message.handedOff." + where).arg(root.agentName(root.pendingTarget)), false)
      } else {
        root.showToast(Model.text(handoffErr.text.replace(/^agent-relay:\s*/, ""), 200) || strings.t("error.handoff"), true)
      }
      refreshSoon.restart()
    }
  }

  Process {
    id: cleanProc
    property string pendingStdin: ""
    stdout: StdioCollector { id: cleanOut }
    stderr: StdioCollector { id: cleanErr }
    onStarted: {
      if (stdinEnabled) {
        write(pendingStdin)
        pendingStdin = ""
        stdinEnabled = false
      }
    }
    onExited: function(exitCode) {
      pendingStdin = ""
      if (exitCode === 0) root.showToast(cleanOut.text.trim() || strings.t("dashboard.cleaned"), false)
      else root.showToast(Model.text(cleanErr.text.replace(/^agent-relay:\s*/, ""), 200) || strings.t("error.handoff"), true)
      refreshSoon.restart()
    }
  }

  Process {
    id: approveProc
    property string pendingStdin: ""
    stdout: StdioCollector { id: approveOut }
    stderr: StdioCollector { id: approveErr }
    onStarted: {
      if (stdinEnabled) {
        write(pendingStdin)
        pendingStdin = ""
        stdinEnabled = false
      }
    }
    onExited: function(exitCode) {
      pendingStdin = ""
      if (exitCode === 0) root.showToast(approveOut.text.trim() || strings.t("dashboard.saved").arg("approvedDirs"), false)
      else root.showToast(Model.text(approveErr.text.replace(/^agent-relay:\s*/, ""), 200) || strings.t("dashboard.saveError"), true)
      refreshSoon.restart()
    }
  }

  Process {
    id: saveProc
    property string pendingKey: ""
    stderr: StdioCollector { id: saveErr }
    onExited: function(exitCode) {
      if (exitCode === 0) {
        configView.reload()
        root.showToast(strings.t("dashboard.saved").arg(pendingKey), false)
      } else {
        root.showToast(Model.text(saveErr.text, 200) || strings.t("dashboard.saveError"), true)
      }
    }
  }

  Timer {
    id: pollTimer
    interval: root.cfg.refreshSec * 1000
    repeat: true
    running: root.opened
    onTriggered: root.refreshAll()
  }

  Timer { id: refreshSoon; interval: 900; onTriggered: root.refreshAll() }
  Timer { id: toastTimer; interval: 4500; onTriggered: root.toastText = "" }

  // ---------- Native Hyprland Window ----------

  FloatingWindow {
    id: win
    visible: root.opened
    title: strings.t("title")
    color: root.bg
    minimumSize: Qt.size(480, 400)
    implicitWidth: Style.space(1040)
    implicitHeight: Style.space(700)

    readonly property bool wide: width >= Style.space(760)

    onClosed: root.dismiss()

    FocusScope {
      id: rootFocus
      anchors.fill: parent
      focus: root.opened

      Keys.onEscapePressed: root.dismiss()
      Keys.onPressed: function(e) {
        if ((e.modifiers & Qt.ControlModifier) && e.key === Qt.Key_R) {
          root.refreshAll()
          e.accepted = true
        }
      }

      ColumnLayout {
        anchors.fill: parent
        anchors.margins: Style.space(16)
        spacing: Style.space(12)

        // ---------- Top Bar ----------
        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(10)

          PlainText {
            text: "\u{f04e1}"
            font.pixelSize: Style.font.title + 2
            color: root.alert ? root.urgent : root.accent
          }

          PlainText {
            text: strings.t("title")
            font.pixelSize: Style.font.title
            font.bold: true
          }

          Badge {
            visible: root.cfg.mock
            label: strings.t("mode.mock")
            tint: root.accent
          }

          Badge {
            visible: root.cfg.memory !== ""
            label: "MCP: " + root.cfg.memory
            tint: root.accent
          }

          Badge {
            visible: root.cfg.autoHandoff
            label: strings.t("dashboard.autoBadge")
            tint: root.fg
          }

          Item { Layout.fillWidth: true }

          Button {
            visible: root.status !== null && root.status.contextId !== ""
            iconText: "\u{f00e2}"
            text: win.wide ? strings.t("dashboard.clean") : ""
            fontSize: Style.font.caption
            verticalPadding: Style.space(3)
            foreground: root.fg
            fontFamily: root.fontFamily
            bordered: true
            enabled: !root.busy
            tooltipText: strings.t("dashboard.cleanTooltip")
            onClicked: root.cleanContext(root.status.contextId, "")
          }

          Button {
            iconText: "\u{f0450}"
            text: win.wide ? strings.t("action.refresh") : ""
            fontSize: Style.font.caption
            verticalPadding: Style.space(3)
            foreground: root.fg
            fontFamily: root.fontFamily
            bordered: true
            onClicked: root.refreshAll()
          }
        }

        // ---------- Compact-mode Tab Switcher ----------
        RowLayout {
          visible: !win.wide
          Layout.fillWidth: true
          spacing: Style.space(6)

          TabPill {
            Layout.fillWidth: true
            label: strings.t("dashboard.tab.overview")
            active: root.activeTab === "overview"
            onClicked: root.activeTab = "overview"
          }
          TabPill {
            Layout.fillWidth: true
            label: strings.t("dashboard.tab.history") + (root.history.length > 0 ? " (" + root.history.length + ")" : "")
            active: root.activeTab === "history"
            onClicked: root.activeTab = "history"
          }
          TabPill {
            Layout.fillWidth: true
            label: strings.t("dashboard.tab.settings")
            active: root.activeTab === "settings"
            onClicked: root.activeTab = "settings"
          }
        }

        // ---------- Main Responsive Body ----------
        RowLayout {
          Layout.fillWidth: true
          Layout.fillHeight: true
          spacing: Style.space(14)

          // ----- Left Column (Overview: Active Context + Agents) -----
          Flickable {
            visible: win.wide || root.activeTab === "overview"
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: win.wide ? win.width * 0.56 : win.width
            contentWidth: width
            contentHeight: overviewCol.implicitHeight + Style.space(8)
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            ColumnLayout {
              id: overviewCol
              width: parent.width
              spacing: Style.space(12)

              // Active Context & Quick Handoff Card
              Rectangle {
                Layout.fillWidth: true
                implicitHeight: heroCol.implicitHeight + Style.space(24)
                radius: Style.space(8)
                color: root.alert ? Qt.alpha(root.urgent, 0.1) : root.subtleBg
                border.color: root.alert ? Qt.alpha(root.urgent, 0.55) : root.cardBorder
                border.width: 1

                ColumnLayout {
                  id: heroCol
                  anchors.fill: parent
                  anchors.margins: Style.space(12)
                  spacing: Style.space(8)

                  RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(8)

                    PlainText {
                      text: strings.t("dashboard.activeSection")
                      font.pixelSize: Style.font.caption
                      font.bold: true
                      color: root.alert ? root.urgent : root.muted
                    }

                    Item { Layout.fillWidth: true }

                    PlainText {
                      visible: root.currentAgent !== null && root.currentAgent.hasLimits
                      text: root.currentAgent ? Commons.I18n.formatNumber(root.currentAgent.percent) + "%" : ""
                      font.pixelSize: Style.font.title
                      font.bold: true
                      color: root.alert ? root.urgent : root.accent
                    }
                  }

                  PlainText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    font.pixelSize: Style.font.subtitle
                    font.bold: true
                    text: root.currentAgent ? root.currentAgent.name : strings.t("agent.unknown")
                  }

                  // Active progress bar
                  Rectangle {
                    visible: root.currentAgent !== null && root.currentAgent.hasLimits
                    Layout.fillWidth: true
                    height: Style.space(6)
                    radius: height / 2
                    color: Util.alpha(root.fg, 0.12)

                    Rectangle {
                      width: parent.width * (root.currentAgent ? root.currentAgent.percent : 0) / 100
                      height: parent.height
                      radius: parent.radius
                      color: root.alert ? root.urgent : root.accent
                      Behavior on width { NumberAnimation { duration: Style.duration(200) } }
                    }
                  }

                  // Bound project & session metadata
                  GridLayout {
                    Layout.fillWidth: true
                    columns: 2
                    columnSpacing: Style.space(8)
                    rowSpacing: Style.space(4)

                    PlainText {
                      text: strings.t("dashboard.projectLabel")
                      font.pixelSize: Style.font.caption
                      color: root.muted
                    }
                    PlainText {
                      Layout.fillWidth: true
                      elide: Text.ElideMiddle
                      font.pixelSize: Style.font.caption
                      font.bold: root.status !== null && root.status.activeDir !== ""
                      text: root.status && root.status.activeDir !== ""
                        ? root.displayDir(root.status.activeDir)
                        : strings.t("project.none")
                    }

                    PlainText {
                      visible: root.status !== null && root.status.activeSession !== ""
                      text: strings.t("dashboard.sessionLabel")
                      font.pixelSize: Style.font.caption
                      color: root.muted
                    }
                    PlainText {
                      visible: root.status !== null && root.status.activeSession !== ""
                      Layout.fillWidth: true
                      elide: Text.ElideMiddle
                      font.pixelSize: Style.font.caption
                      color: root.muted
                      text: root.status ? root.displaySession(root.status.activeSession) : ""
                    }

                    PlainText {
                      text: strings.t("dashboard.nextLabel")
                      font.pixelSize: Style.font.caption
                      color: root.muted
                    }
                    PlainText {
                      Layout.fillWidth: true
                      elide: Text.ElideRight
                      font.pixelSize: Style.font.caption
                      text: root.status && root.status.next !== ""
                        ? root.agentName(root.status.next) + " (" + root.cfg.via + ")"
                        : strings.t("alert.none")
                    }
                  }

                  // Optional handoff note field
                  Rectangle {
                    Layout.fillWidth: true
                    height: Style.space(32)
                    radius: Style.space(5)
                    color: Util.alpha(root.fg, 0.06)
                    border.color: noteField.activeFocus ? root.accent : root.cardBorder
                    border.width: 1

                    TextInput {
                      id: noteField
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(8)
                      anchors.rightMargin: Style.space(8)
                      verticalAlignment: TextInput.AlignVCenter
                      color: root.fg
                      selectionColor: Util.alpha(root.accent, 0.35)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      clip: true
                      text: root.noteText
                      onTextChanged: root.noteText = text
                      Keys.onEscapePressed: rootFocus.forceActiveFocus()
                    }

                    PlainText {
                      visible: noteField.text === "" && !noteField.activeFocus
                      anchors.verticalCenter: parent.verticalCenter
                      anchors.left: parent.left
                      anchors.right: parent.right
                      anchors.leftMargin: Style.space(8)
                      anchors.rightMargin: Style.space(8)
                      elide: Text.ElideRight
                      font.pixelSize: Style.font.caption
                      color: root.muted
                      text: strings.t("dashboard.notePlaceholder")
                    }
                  }

                  // Primary Handoff action row
                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.space(8)

                    Button {
                      visible: root.status !== null && root.status.next !== "" && root.status.contextId !== ""
                      iconText: "\u{f04e1}"
                      text: root.busy ? strings.t("action.working")
                        : strings.t("action.handoff").arg(root.agentName(root.status ? root.status.next : ""))
                      fontSize: Style.font.bodySmall
                      foreground: root.fg
                      fontFamily: root.fontFamily
                      bordered: true
                      enabled: !root.busy
                      onClicked: root.handoff(root.status.next)
                    }

                    Button {
                      visible: root.cfg.autoHandoff && root.status !== null && root.status.contextId !== "" && !root.cfg.mock
                      iconText: root.currentProjectApproved ? "\u{f012c}" : "\u{f0415}"
                      text: root.currentProjectApproved
                        ? strings.t("dashboard.autoApproved")
                        : strings.t("dashboard.approveProject")
                      fontSize: Style.font.caption
                      verticalPadding: Style.space(3)
                      foreground: root.fg
                      fontFamily: root.fontFamily
                      bordered: true
                      enabled: !root.busy
                      onClicked: root.toggleApproveActive()
                    }
                  }
                }
              }

              // Agents section title
              PlainText {
                text: strings.t("dashboard.agentsSection")
                font.pixelSize: Style.font.caption
                font.bold: true
                color: root.muted
              }

              // All Agents list
              Repeater {
                model: root.status ? root.status.agents : []

                Rectangle {
                  id: agentCard
                  required property var modelData
                  readonly property bool isCurrent: root.status !== null && modelData.id === root.status.current
                  readonly property bool canTake: modelData.installed && !modelData.over && !isCurrent
                    && root.status !== null && root.status.contextId !== ""

                  Layout.fillWidth: true
                  implicitHeight: agentCardCol.implicitHeight + Style.space(18)
                  radius: Style.space(7)
                  color: isCurrent ? Util.alpha(root.accent, 0.08) : root.subtleBg
                  border.color: modelData.over ? Qt.alpha(root.urgent, 0.5)
                    : (isCurrent ? Qt.alpha(root.accent, 0.45) : root.cardBorder)
                  border.width: 1
                  opacity: modelData.installed ? 1 : 0.48

                  ColumnLayout {
                    id: agentCardCol
                    anchors.fill: parent
                    anchors.margins: Style.space(9)
                    spacing: Style.space(5)

                    RowLayout {
                      Layout.fillWidth: true
                      spacing: Style.space(6)

                      PlainText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        font.pixelSize: Style.font.body
                        font.bold: agentCard.isCurrent
                        text: (agentCard.isCurrent ? "\u{f0734} " : "") + agentCard.modelData.name
                      }

                      Badge {
                        visible: agentCard.isCurrent
                        label: strings.t("dashboard.activeBadge")
                        tint: root.accent
                      }

                      Button {
                        visible: agentCard.canTake
                        text: strings.t("action.handoffShort")
                        fontSize: Style.font.caption
                        verticalPadding: Style.space(2)
                        foreground: root.fg
                        fontFamily: root.fontFamily
                        bordered: true
                        enabled: !root.busy
                        onClicked: root.handoff(agentCard.modelData.id)
                      }
                    }

                    PlainText {
                      Layout.fillWidth: true
                      elide: Text.ElideRight
                      font.pixelSize: Style.font.caption
                      color: agentCard.modelData.over ? root.urgent : root.muted
                      text: {
                        var a = agentCard.modelData
                        if (!a.installed) return strings.t("agent.notInstalled")
                        if (!a.hasLimits) return strings.t("agent.noLimits")
                        var parts = [Commons.I18n.formatNumber(a.percent) + "%"]
                        if (a.window) parts.push(a.window)
                        var m = Model.minutesUntil(a.resetsAt, root.now)
                        if (m > 0) parts.push(strings.t("agent.resets").arg(root.formatDuration(m)))
                        if (a.stale) parts.push(strings.t("agent.stale"))
                        return parts.join(" · ")
                      }
                    }

                    Rectangle {
                      visible: agentCard.modelData.hasLimits
                      Layout.fillWidth: true
                      height: Style.space(4)
                      radius: height / 2
                      color: Util.alpha(root.fg, 0.12)

                      Rectangle {
                        width: parent.width * agentCard.modelData.percent / 100
                        height: parent.height
                        radius: parent.radius
                        color: agentCard.modelData.over ? root.urgent : root.accent
                        Behavior on width { NumberAnimation { duration: Style.duration(200) } }
                      }
                    }
                  }
                }
              }

              // Mock controls when mock mode is enabled
              Rectangle {
                visible: root.cfg.mock
                Layout.fillWidth: true
                implicitHeight: mockCol.implicitHeight + Style.space(18)
                radius: Style.space(7)
                color: Util.alpha(root.accent, 0.06)
                border.color: Qt.alpha(root.accent, 0.35)
                border.width: 1

                ColumnLayout {
                  id: mockCol
                  anchors.fill: parent
                  anchors.margins: Style.space(9)
                  spacing: Style.space(6)

                  PlainText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    font.pixelSize: Style.font.caption
                    color: root.muted
                    text: strings.t("mock.hint")
                  }

                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.space(6)

                    Repeater {
                      model: [
                        { label: "mock.setup", args: ["setup"] },
                        { label: "mock.alphaHigh", args: ["set", "mock-alpha", "95"] },
                        { label: "mock.betaHigh", args: ["set", "mock-beta", "95"] },
                        { label: "mock.bothLow", args: ["reset"] }
                      ]
                      Button {
                        required property var modelData
                        text: strings.t(modelData.label)
                        fontSize: Style.font.caption
                        verticalPadding: Style.space(2)
                        foreground: root.fg
                        fontFamily: root.fontFamily
                        bordered: true
                        onClicked: root.runMock(modelData.args)
                      }
                    }
                  }
                }
              }
            }
          }

          // Vertical divider in wide mode
          Rectangle {
            visible: win.wide
            Layout.fillHeight: true
            width: 1
            color: root.cardBorder
          }

          // ----- Right Column (History + Settings) -----
          ColumnLayout {
            visible: win.wide || root.activeTab === "history" || root.activeTab === "settings"
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: win.wide ? win.width * 0.44 : win.width
            spacing: Style.space(10)

            // Wide-mode right-column tabs
            RowLayout {
              visible: win.wide
              Layout.fillWidth: true
              spacing: Style.space(6)

              TabPill {
                Layout.fillWidth: true
                label: strings.t("dashboard.tab.history") + (root.history.length > 0 ? " (" + root.history.length + ")" : "")
                active: root.rightTab === "history"
                onClicked: root.rightTab = "history"
              }
              TabPill {
                Layout.fillWidth: true
                label: strings.t("dashboard.tab.settings")
                active: root.rightTab === "settings"
                onClicked: root.rightTab = "settings"
              }
            }

            // ---- History Tab ----
            Flickable {
              visible: (win.wide && root.rightTab === "history") || (!win.wide && root.activeTab === "history")
              Layout.fillWidth: true
              Layout.fillHeight: true
              contentWidth: width
              contentHeight: histCol.implicitHeight + Style.space(8)
              clip: true
              boundsBehavior: Flickable.StopAtBounds

              ColumnLayout {
                id: histCol
                width: parent.width
                spacing: Style.space(8)

                PlainText {
                  visible: root.history.length === 0
                  Layout.fillWidth: true
                  wrapMode: Text.Wrap
                  font.pixelSize: Style.font.bodySmall
                  color: root.muted
                  text: strings.t("dashboard.historyEmpty")
                }

                Repeater {
                  model: root.history

                  Rectangle {
                    id: histRow
                    required property var modelData
                    Layout.fillWidth: true
                    implicitHeight: histRowCol.implicitHeight + Style.space(16)
                    radius: Style.space(7)
                    color: root.subtleBg
                    border.color: root.cardBorder
                    border.width: 1

                    ColumnLayout {
                      id: histRowCol
                      anchors.fill: parent
                      anchors.margins: Style.space(8)
                      spacing: Style.space(4)

                      RowLayout {
                        Layout.fillWidth: true
                        spacing: Style.space(6)

                        PlainText {
                          Layout.fillWidth: true
                          elide: Text.ElideRight
                          font.pixelSize: Style.font.bodySmall
                          font.bold: true
                          text: root.agentName(histRow.modelData.from) + " → " + root.agentName(histRow.modelData.to)
                        }

                        Badge {
                          visible: histRow.modelData.via !== ""
                          label: histRow.modelData.via
                          tint: root.fg
                        }

                        PlainText {
                          font.pixelSize: Style.font.caption
                          color: root.muted
                          text: {
                            var m = Model.minutesSince(histRow.modelData.at, root.now)
                            return m < 1 ? strings.t("dashboard.justNow")
                              : strings.t("dashboard.ago").arg(root.formatDuration(m))
                          }
                        }
                      }

                      PlainText {
                        Layout.fillWidth: true
                        elide: Text.ElideMiddle
                        font.pixelSize: Style.font.caption
                        color: root.muted
                        text: root.displayDir(histRow.modelData.dir)
                      }

                      RowLayout {
                        Layout.fillWidth: true
                        spacing: Style.space(6)

                        Item { Layout.fillWidth: true }

                        Button {
                          visible: histRow.modelData.contextId !== "" || histRow.modelData.dir !== ""
                          text: strings.t("dashboard.clean")
                          fontSize: Style.font.caption
                          verticalPadding: Style.space(2)
                          foreground: root.fg
                          fontFamily: root.fontFamily
                          bordered: true
                          enabled: !root.busy
                          onClicked: root.cleanContext(histRow.modelData.contextId, histRow.modelData.dir)
                        }

                        Button {
                          visible: Model.isHandoffPath(histRow.modelData.file)
                          iconText: "\u{f0219}"
                          text: strings.t("action.openHandoff")
                          fontSize: Style.font.caption
                          verticalPadding: Style.space(2)
                          foreground: root.fg
                          fontFamily: root.fontFamily
                          bordered: true
                          onClicked: root.openHandoffFile(histRow.modelData.file)
                        }
                      }
                    }
                  }
                }
              }
            }

            // ---- Settings Tab ----
            Flickable {
              visible: (win.wide && root.rightTab === "settings") || (!win.wide && root.activeTab === "settings")
              Layout.fillWidth: true
              Layout.fillHeight: true
              contentWidth: width
              contentHeight: setCol.implicitHeight + Style.space(12)
              clip: true
              boundsBehavior: Flickable.StopAtBounds

              ColumnLayout {
                id: setCol
                width: parent.width
                spacing: Style.space(10)

                // Watch Interval (refreshSec)
                SettingCard {
                  title: strings.t("dashboard.set.refreshSec")
                  hint: strings.t("dashboard.set.refreshSecHint")

                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.space(6)
                    Repeater {
                      model: [
                        { sec: 10, label: "10s" },
                        { sec: 30, label: "30s" },
                        { sec: 60, label: "1m" },
                        { sec: 120, label: "2m" },
                        { sec: 300, label: "5m" }
                      ]
                      ChoicePill {
                        required property var modelData
                        label: modelData.label
                        active: root.cfg.refreshSec === modelData.sec
                        onClicked: root.saveSetting("refreshSec", modelData.sec)
                      }
                    }
                  }

                  RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(6)

                    Rectangle {
                      Layout.fillWidth: true
                      height: Style.space(28)
                      radius: Style.space(4)
                      color: Util.alpha(root.fg, 0.06)
                      border.color: refreshInput.activeFocus ? root.accent : root.cardBorder
                      border.width: 1

                      TextInput {
                        id: refreshInput
                        anchors.fill: parent
                        anchors.leftMargin: Style.space(8)
                        anchors.rightMargin: Style.space(8)
                        verticalAlignment: TextInput.AlignVCenter
                        color: root.fg
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        clip: true
                        text: root.refreshDraft
                        onTextChanged: root.refreshDraft = text
                        Keys.onEscapePressed: rootFocus.forceActiveFocus()
                      }

                      PlainText {
                        visible: refreshInput.text === "" && !refreshInput.activeFocus
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.leftMargin: Style.space(8)
                        font.pixelSize: Style.font.caption
                        color: root.muted
                        text: strings.t("dashboard.set.refreshPlaceholder")
                      }
                    }

                    Button {
                      text: strings.t("dashboard.save")
                      fontSize: Style.font.caption
                      verticalPadding: Style.space(2)
                      foreground: root.fg
                      fontFamily: root.fontFamily
                      bordered: true
                      enabled: {
                        var n = Number(root.refreshDraft.trim())
                        return !root.busy && /^\d+$/.test(root.refreshDraft.trim()) && n >= 5 && n <= 600
                      }
                      onClicked: root.saveSetting("refreshSec", Math.round(Number(root.refreshDraft.trim())))
                    }
                  }
                }

                // Active Agent Window (activeWindowMin)
                SettingCard {
                  title: strings.t("dashboard.set.activeWindow")
                  hint: strings.t("dashboard.set.activeWindowHint")

                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.space(6)
                    Repeater {
                      model: [
                        { min: 30, label: "30m" },
                        { min: 60, label: "1h" },
                        { min: 120, label: "2h" },
                        { min: 360, label: "6h" },
                        { min: 1440, label: "24h" }
                      ]
                      ChoicePill {
                        required property var modelData
                        label: modelData.label
                        active: root.cfg.activeWindowMin === modelData.min
                        onClicked: root.saveSetting("activeWindowMin", modelData.min)
                      }
                    }
                  }
                }

                // Threshold
                SettingCard {
                  title: strings.t("dashboard.set.threshold")
                  hint: strings.t("dashboard.set.thresholdHint")

                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.space(6)
                    Repeater {
                      model: [70, 80, 85, 90, 95]
                      ChoicePill {
                        required property int modelData
                        label: Commons.I18n.formatNumber(modelData) + "%"
                        active: root.cfg.threshold === modelData
                        onClicked: root.saveSetting("threshold", modelData)
                      }
                    }
                  }
                }

                // Launch Via
                SettingCard {
                  title: strings.t("dashboard.set.via")
                  hint: strings.t("dashboard.set.viaHint")

                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.space(6)
                    Repeater {
                      model: [
                        { id: "t3", label: "T3 Code" },
                        { id: "desktop", label: "Desktop" },
                        { id: "terminal", label: "Terminal" }
                      ]
                      ChoicePill {
                        required property var modelData
                        label: modelData.label
                        active: root.cfg.via === modelData.id
                        onClicked: root.saveSetting("via", modelData.id)
                      }
                    }
                  }
                }

                // Optional MCP Memory
                SettingCard {
                  title: strings.t("dashboard.set.memory")
                  hint: strings.t("dashboard.set.memoryHint")

                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.space(6)
                    ChoicePill {
                      label: strings.t("dashboard.off")
                      active: root.cfg.memory === ""
                      onClicked: root.saveSetting("memory", "")
                    }
                    ChoicePill {
                      label: "cachly"
                      active: root.cfg.memory === "cachly"
                      onClicked: root.saveSetting("memory", "cachly")
                    }
                  }

                  RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(6)

                    Rectangle {
                      Layout.fillWidth: true
                      height: Style.space(28)
                      radius: Style.space(4)
                      color: Util.alpha(root.fg, 0.06)
                      border.color: memInput.activeFocus ? root.accent : root.cardBorder
                      border.width: 1

                      TextInput {
                        id: memInput
                        anchors.fill: parent
                        anchors.leftMargin: Style.space(8)
                        anchors.rightMargin: Style.space(8)
                        verticalAlignment: TextInput.AlignVCenter
                        color: root.fg
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        clip: true
                        text: root.memoryDraft
                        onTextChanged: root.memoryDraft = text
                        Keys.onEscapePressed: rootFocus.forceActiveFocus()
                      }

                      PlainText {
                        visible: memInput.text === "" && !memInput.activeFocus
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.leftMargin: Style.space(8)
                        font.pixelSize: Style.font.caption
                        color: root.muted
                        text: strings.t("dashboard.set.memoryPlaceholder")
                      }
                    }

                    Button {
                      text: strings.t("dashboard.save")
                      fontSize: Style.font.caption
                      verticalPadding: Style.space(2)
                      foreground: root.fg
                      fontFamily: root.fontFamily
                      bordered: true
                      enabled: !root.busy && (root.memoryDraft.trim() === "" || Model.validMemory(root.memoryDraft.trim()))
                      onClicked: root.saveSetting("memory", root.memoryDraft.trim())
                    }
                  }
                }

                // Handoff Retention
                SettingCard {
                  title: strings.t("dashboard.set.maxAge")
                  hint: strings.t("dashboard.set.maxAgeHint")

                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.space(6)
                    Repeater {
                      model: [
                        { days: 0, label: strings.t("dashboard.set.keep10") },
                        { days: 1, label: "1d" },
                        { days: 7, label: "7d" },
                        { days: 30, label: "30d" }
                      ]
                      ChoicePill {
                        required property var modelData
                        label: modelData.label
                        active: root.cfg.handoffMaxAgeDays === modelData.days
                        onClicked: root.saveSetting("handoffMaxAgeDays", modelData.days)
                      }
                    }
                  }
                }

                // Auto Handoff & Approved Projects
                SettingCard {
                  title: strings.t("dashboard.set.autoHandoff")
                  hint: strings.t("dashboard.set.autoHandoffHint")

                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.space(6)
                    ChoicePill {
                      label: strings.t("dashboard.off")
                      active: !root.cfg.autoHandoff
                      onClicked: root.saveSetting("autoHandoff", false)
                    }
                    ChoicePill {
                      label: strings.t("dashboard.on")
                      active: root.cfg.autoHandoff
                      onClicked: root.saveSetting("autoHandoff", true)
                    }
                  }

                  ColumnLayout {
                    visible: root.cfg.autoHandoff || root.approvedDirs.length > 0
                    Layout.fillWidth: true
                    spacing: Style.space(4)

                    Repeater {
                      model: root.approvedDirs

                      RowLayout {
                        id: dirChip
                        required property string modelData
                        Layout.fillWidth: true
                        spacing: Style.space(6)

                        PlainText {
                          Layout.fillWidth: true
                          elide: Text.ElideMiddle
                          font.pixelSize: Style.font.caption
                          text: root.displayDir(dirChip.modelData)
                        }

                        Button {
                          text: "✕"
                          fontSize: Style.font.caption
                          verticalPadding: Style.space(1)
                          foreground: root.fg
                          fontFamily: root.fontFamily
                          bordered: true
                          enabled: !root.busy
                          onClicked: root.removeApprovedDir(dirChip.modelData)
                        }
                      }
                    }

                    Button {
                      visible: root.status !== null && root.status.contextId !== "" && !root.currentProjectApproved
                      iconText: "\u{f0415}"
                      text: strings.t("dashboard.approveProject")
                      fontSize: Style.font.caption
                      verticalPadding: Style.space(2)
                      foreground: root.fg
                      fontFamily: root.fontFamily
                      bordered: true
                      enabled: !root.busy
                      onClicked: root.toggleApproveActive()
                    }
                  }
                }

                // Agent Order
                SettingCard {
                  title: strings.t("dashboard.set.order")
                  hint: strings.t("dashboard.set.orderHint")

                  RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(6)

                    Rectangle {
                      Layout.fillWidth: true
                      height: Style.space(28)
                      radius: Style.space(4)
                      color: Util.alpha(root.fg, 0.06)
                      border.color: orderInput.activeFocus ? root.accent : root.cardBorder
                      border.width: 1

                      TextInput {
                        id: orderInput
                        anchors.fill: parent
                        anchors.leftMargin: Style.space(8)
                        anchors.rightMargin: Style.space(8)
                        verticalAlignment: TextInput.AlignVCenter
                        color: root.fg
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        clip: true
                        text: root.orderDraft
                        onTextChanged: root.orderDraft = text
                        Keys.onEscapePressed: rootFocus.forceActiveFocus()
                      }
                    }

                    Button {
                      text: strings.t("dashboard.save")
                      fontSize: Style.font.caption
                      verticalPadding: Style.space(2)
                      foreground: root.fg
                      fontFamily: root.fontFamily
                      bordered: true
                      enabled: !root.busy && root.orderDraft.trim() !== ""
                      onClicked: root.saveSetting("order", root.orderDraft.trim())
                    }
                  }
                }

                // Mock mode toggle
                SettingCard {
                  title: strings.t("dashboard.set.mock")
                  hint: strings.t("dashboard.set.mockHint")

                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.space(6)
                    ChoicePill {
                      label: strings.t("dashboard.off")
                      active: !root.cfg.mock
                      onClicked: root.saveSetting("mock", false)
                    }
                    ChoicePill {
                      label: strings.t("dashboard.on")
                      active: root.cfg.mock
                      onClicked: root.saveSetting("mock", true)
                    }
                  }
                }
              }
            }
          }
        }

        // ---------- Status Toast Footer ----------
        Rectangle {
          visible: root.toastText !== ""
          Layout.fillWidth: true
          implicitHeight: toastLabel.implicitHeight + Style.space(12)
          radius: Style.space(5)
          color: root.toastIsError ? Qt.alpha(root.urgent, 0.14) : Qt.alpha(root.accent, 0.12)
          border.color: root.toastIsError ? Qt.alpha(root.urgent, 0.5) : Qt.alpha(root.accent, 0.45)
          border.width: 1

          PlainText {
            id: toastLabel
            anchors.fill: parent
            anchors.margins: Style.space(6)
            wrapMode: Text.Wrap
            font.pixelSize: Style.font.caption
            color: root.toastIsError ? root.urgent : root.fg
            text: root.toastText
          }
        }
      }
    }
  }

  // ---------- Reusable Local Components ----------

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.fg
    font.family: root.fontFamily
  }

  component Badge: Rectangle {
    property string label: ""
    property color tint: root.accent
    implicitWidth: badgeText.implicitWidth + Style.space(10)
    implicitHeight: badgeText.implicitHeight + Style.space(4)
    radius: Style.space(4)
    color: Util.alpha(tint, 0.15)
    border.color: Util.alpha(tint, 0.4)
    border.width: 1

    PlainText {
      id: badgeText
      anchors.centerIn: parent
      font.pixelSize: Style.font.caption - 1
      font.bold: true
      color: parent.tint
      text: parent.label
    }
  }

  component TabPill: Rectangle {
    property string label: ""
    property bool active: false
    signal clicked()

    implicitHeight: Style.space(28)
    radius: Style.space(5)
    color: active ? Util.alpha(root.accent, 0.18) : root.subtleBg
    border.color: active ? Qt.alpha(root.accent, 0.65) : root.cardBorder
    border.width: 1

    PlainText {
      anchors.centerIn: parent
      font.pixelSize: Style.font.caption
      font.bold: parent.active
      color: parent.active ? root.fg : root.muted
      text: parent.label
    }

    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.PointingHandCursor
      onClicked: parent.clicked()
    }
  }

  component ChoicePill: Rectangle {
    property string label: ""
    property bool active: false
    signal clicked()

    implicitWidth: pillText.implicitWidth + Style.space(14)
    implicitHeight: Style.space(26)
    radius: Style.space(4)
    color: active ? Util.alpha(root.accent, 0.2) : Util.alpha(root.fg, 0.05)
    border.color: active ? Qt.alpha(root.accent, 0.7) : root.cardBorder
    border.width: 1

    PlainText {
      id: pillText
      anchors.centerIn: parent
      font.pixelSize: Style.font.caption
      font.bold: parent.active
      text: parent.label
    }

    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.PointingHandCursor
      onClicked: parent.clicked()
    }
  }

  component SettingCard: Rectangle {
    property string title: ""
    property string hint: ""
    default property alias body: innerCol.data

    Layout.fillWidth: true
    implicitHeight: innerCol.implicitHeight + Style.space(18)
    radius: Style.space(7)
    color: root.subtleBg
    border.color: root.cardBorder
    border.width: 1

    ColumnLayout {
      id: innerCol
      anchors.fill: parent
      anchors.margins: Style.space(9)
      spacing: Style.space(6)

      PlainText {
        Layout.fillWidth: true
        font.pixelSize: Style.font.bodySmall
        font.bold: true
        text: title
      }

      PlainText {
        visible: hint !== ""
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        font.pixelSize: Style.font.caption
        color: root.muted
        text: hint
      }
    }
  }
}
