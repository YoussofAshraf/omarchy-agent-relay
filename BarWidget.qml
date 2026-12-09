import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Agent Relay: when the coding agent you're using nears its usage limit, hand
// the task to another agent so it carries on from where the first one stopped.
//
// Bar: relay icon with the current agent's usage; it turns urgent when that
// agent crosses the threshold, and a notification offers the handoff.
// Panel: every agent's usage, a "Hand off to …" button per available agent,
// the last handoff, and (in mock mode) controls for the two fake agents.
//
// All the work is done by bin/agent-relay, which only reads files: Omarchy's
// usage records (kept by the Agents panel), the agent's session transcript and
// git. It writes .relay/handoff.md in the project and opens the next agent on it.
//
// Settings, all optional:
//   mock (false)       use two fake agents, mock-alpha and mock-beta, that spend
//                      no tokens; try the whole flow with them first
//   threshold (90)     usage percent that counts as near the limit
//   order ("claude codex opencode pi")  agents to prefer as the next one
//   refreshSec (30)    how often to re-read usage (5-600 seconds)
//   activeWindowMin (120) how long a recent session counts as active (5-1440 min)
//   autoHandoff (false) hand off by itself when the threshold is crossed,
//                      instead of only notifying (only for projects listed in
//                      autoHandoffDirs; other projects still ask via notification)
//   autoHandoffDirs ([]) project directories explicitly approved for automatic
//                      handoff without confirmation (exact paths; "~/" allowed)
//   via ("t3")         where the next agent opens: "t3" (T3 Code), "desktop"
//                      (the agent's desktop app) or "terminal" (its CLI). Each
//                      falls back to the ones after it, ending at the terminal.
//   memory ("")        optional MCP memory server (e.g. "cachly") referenced in
//                      the handoff so the next agent also loads prior lessons
//   handoffMaxAgeDays (0) optional age limit in days for Relay handoffs (0 = off)
Panel {
  id: root
  moduleName: "io.github.youssofashraf.agent-relay"
  ipcTarget: "io.github.youssofashraf.agent-relay"
  manageIpc: false

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string cli: decodeURIComponent(Qt.resolvedUrl("bin/agent-relay").toString().replace(/^file:\/\//, ""))

  property bool mock: setting("mock", false) === true
  property int threshold: {
    var n = Math.round(Number(setting("threshold", 90)))
    return isFinite(n) && n >= 1 && n <= 100 ? n : 90
  }
  readonly property string order: {
    var ids = String(setting("order", "claude codex opencode pi")).split(/\s+/).filter(function(id) {
      return Model.validId(id)
    })
    return ids.length > 0 ? ids.slice(0, 16).join(" ") : "claude codex opencode pi"
  }
  readonly property int refreshSec: {
    var n = Math.round(Number(setting("refreshSec", 30)))
    return isFinite(n) ? Math.max(5, Math.min(600, n)) : 30
  }
  readonly property int activeWindowMin: {
    var n = Math.round(Number(setting("activeWindowMin", 120)))
    return isFinite(n) && n >= 5 && n <= 1440 ? n : 120
  }
  readonly property bool autoHandoff: setting("autoHandoff", false) === true
  readonly property var autoHandoffDirs: {
    var v = setting("autoHandoffDirs", [])
    return Array.isArray(v) ? v : []
  }
  readonly property string homeDir: Quickshell.env("HOME") || ""
  readonly property string via: {
    var v = String(setting("via", "t3"))
    return ["t3", "desktop", "terminal"].indexOf(v) >= 0 ? v : "t3"
  }
  readonly property string memory: {
    var v = String(setting("memory", "")).trim()
    return Model.validMemory(v) ? v : ""
  }
  readonly property int handoffMaxAgeDays: {
    var n = Math.round(Number(setting("handoffMaxAgeDays", 0)))
    return isFinite(n) && n >= 0 && n <= 3650 ? n : 0
  }

  property var status: null
  property string error: ""
  property string message: ""
  property bool messageIsError: false
  property string lastAlertKey: ""
  property string pendingTarget: ""
  property real now: Date.now()

  readonly property var currentAgent: Model.find(status, status ? status.current : "")
  readonly property var targets: Model.targets(status)
  readonly property bool alert: status !== null && status.alert
  readonly property bool busy: handoffProc.running

  // Only the bar on the first monitor notifies and hands off by itself.
  readonly property var myScreen: button.QsWindow.window ? button.QsWindow.window.screen : null
  readonly property bool actsHere: myScreen !== null && Quickshell.screens.length > 0
    && myScreen.name === Quickshell.screens[0].name

  function baseArgs() {
    var args = [cli]
    if (mock) args.push("--mock")
    args = args.concat(["--threshold", String(threshold), "--order", order, "--via", via, "--active-window", String(activeWindowMin)])
    if (memory !== "") args.push("--memory", memory)
    if (handoffMaxAgeDays > 0) args.push("--max-age", String(handoffMaxAgeDays))
    return args
  }

  function displayDir(path) {
    if (!path) return ""
    return homeDir !== "" && path.indexOf(homeDir) === 0 ? "~" + path.slice(homeDir.length) : path
  }

  function agentName(id) {
    var a = Model.find(status, id)
    return a ? a.name : id
  }

  // ---------- Status ----------

  function refresh() {
    if (statusProc.running) return
    statusProc.command = baseArgs().concat(["status", "--json"])
    statusProc.running = true
  }

  function applyStatus(raw) {
    var s = Model.parseStatus(raw)
    if (!s) {
      error = strings.t("error.status")
      return
    }
    error = ""
    status = s
    now = Date.now()
    if (!s.alert) {
      lastAlertKey = ""
    } else if (Model.shouldNotify(s, lastAlertKey)) {
      lastAlertKey = Model.alertKey(s)
      if (actsHere) {
        if (autoHandoff && Model.canAutoHandoff(s, autoHandoffDirs, homeDir)) handoff(s.next)
        else notifyAlert(s)
      }
    }
  }

  function notifyAlert(s) {
    var a = Model.find(s, s.current)
    var title = strings.t("notify.title").arg(a ? a.name : s.current).arg(Commons.I18n.formatNumber(a ? a.percent : 0))
    var args = ["omarchy-notification-send", "--app-name", "Agent Relay", "-u", "critical", "-g", "\u{f04e1}", title]
    if (s.next === "") {
      Quickshell.execDetached(args.concat([strings.t("notify.none")]))
      return
    }
    if (s.activeDir === "" || s.contextId === "") {
      Quickshell.execDetached(args.concat([strings.t("notify.noProject")]))
      return
    }
    // Action words are fixed literals; dynamic args go after --with using an
    // opaque context handle so private project paths and session refs never
    // appear in notification or handoff process arguments.
    var action = ["--action", strings.t("action.handoffShort"), cli]
    if (mock) action.push("--mock")
    action = action.concat(["--threshold", String(threshold), "--via", via])
    if (handoffMaxAgeDays > 0) action = action.concat(["--max-age", String(handoffMaxAgeDays)])
    action = action.concat(["handoff", "--with", "--from", s.current, "--to", s.next, "--context", s.contextId])
    if (memory !== "") action = action.concat(["--memory", memory])
    var body = strings.t("notify.body").arg(agentName(s.next))
    Quickshell.execDetached(args.concat([body]).concat(action))
  }

  Process {
    id: statusProc
    stdout: StdioCollector { id: statusOut }
    stderr: StdioCollector { id: statusErr }
    onExited: function(exitCode, exitStatus) {
      if (exitCode === 0) root.applyStatus(statusOut.text)
      else root.error = Model.text(statusErr.text, 200) || strings.t("error.status")
    }
  }

  Timer {
    interval: root.refreshSec * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // ---------- Handoff ----------

  function handoff(to) {
    if (busy || !status || status.current === "" || !Model.validId(to)) return
    if (status.activeDir === "" || status.contextId === "") {
      messageIsError = true
      message = strings.t("error.noProject")
      return
    }
    pendingTarget = to
    message = ""
    handoffProc.command = baseArgs().concat(["handoff", "--from", status.current, "--to", to, "--context", status.contextId])
    handoffProc.running = true
  }

  Process {
    id: handoffProc
    stdout: StdioCollector { id: handoffOut }
    stderr: StdioCollector { id: handoffErr }
    onExited: function(exitCode, exitStatus) {
      if (exitCode === 0) {
        root.messageIsError = false
        var where = (handoffErr.text.match(/^opened: (t3|desktop|terminal)$/m) || [])[1] || "terminal"
        root.message = strings.t("message.handedOff." + where).arg(root.agentName(root.pendingTarget))
        Quickshell.execDetached(["omarchy-notification-send", "--app-name", "Agent Relay", "-g", "\u{f04e1}",
          root.message, strings.t("message.handoffFile")])
      } else {
        root.messageIsError = true
        root.message = Model.text(handoffErr.text.replace(/^agent-relay:\s*/, ""), 200) || strings.t("error.handoff")
      }
      refreshSoon.restart()
    }
  }

  Timer { id: refreshSoon; interval: 1200; onTriggered: root.refresh() }

  function runMock(args) {
    if (!mock) return
    Quickshell.execDetached([cli, "mock"].concat(args))
    refreshSoon.restart()
  }

  // Only ever opens a handoff file Relay wrote, never an arbitrary path.
  function openFile(path) {
    if (Model.isHandoffPath(path)) Quickshell.execDetached(["xdg-open", path])
  }

  function openDashboard(tab) {
    close()
    var payload = tab ? JSON.stringify({ tab: tab }) : "{}"
    if (bar && bar.shell && typeof bar.shell.summon === "function") {
      bar.shell.summon(moduleName, payload)
    } else {
      Quickshell.execDetached(["omarchy-shell", "shell", "toggle", moduleName, payload])
    }
  }

  onOpenedChanged: if (opened) { now = Date.now(); message = ""; refresh() }

  ShellIpc {
    target: "io.github.youssofashraf.agent-relay"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function dashboard(): void { root.openDashboard("") }
    function refresh(): void { root.refresh() }
    // Hand off now, to the suggested agent or to the one named.
    function handoff(to: string): void { root.handoff(to !== "" ? to : (root.status ? root.status.next : "")) }
    function status(): string { return root.status ? JSON.stringify(root.status) : "" }
  }

  // ---------- Bar ----------

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property bool showPercent: currentAgent !== null && currentAgent.hasLimits && !button.vertical

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.alert ? "\u{f0026}" : "\u{f04e1}"
    active: root.alert
    activeColor: Commons.Color.urgent
    labelText: root.showPercent ? Commons.I18n.formatNumber(root.currentAgent.percent) + "%" : ""
    slotSize: Style.bar.iconSlot * (root.showPercent ? 2.4 : 1)
    tooltipText: root.currentAgent
      ? strings.t("tooltip.agent").arg(root.currentAgent.name)
          .arg(root.currentAgent.hasLimits ? Commons.I18n.formatNumber(root.currentAgent.percent) + "%" : strings.t("agent.noLimits"))
      : strings.t("tooltip")
    onPressed: function(b) {
      if (b === Qt.RightButton || b === Qt.MiddleButton) root.openDashboard("")
      else root.toggle()
    }
  }

  // ---------- Panel ----------

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: FocusScope {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      Keys.onEscapePressed: root.close()

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(10)

        // ---------- Header ----------
        Column {
          width: parent.width
          spacing: Style.space(2)

          Row {
            spacing: Style.space(8)
            PlainText {
              text: strings.t("title")
              font.pixelSize: Style.font.title
              font.bold: true
            }
            PlainText {
              visible: root.mock
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("mode.mock")
              color: Commons.Color.accent
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }

          PlainText {
            width: parent.width
            wrapMode: Text.Wrap
            opacity: 0.7
            font.pixelSize: Style.font.caption
            text: root.status
              ? strings.t(root.autoHandoff ? "summary.auto" : "summary")
                  .arg(root.currentAgent ? root.currentAgent.name : strings.t("agent.unknown"))
                  .arg(Commons.I18n.formatNumber(root.threshold))
              : strings.t("summary.loading")
          }

          PlainText {
            visible: root.status !== null
            width: parent.width
            elide: Text.ElideMiddle
            opacity: 0.65
            font.pixelSize: Style.font.caption
            text: root.status && root.status.activeDir !== ""
              ? strings.t("project.active").arg(root.displayDir(root.status.activeDir))
              : strings.t("project.none")
          }
        }

        // ---------- Alert ----------
        Rectangle {
          visible: root.alert
          width: parent.width
          height: alertColumn.implicitHeight + Style.space(16)
          radius: Style.space(6)
          color: Qt.alpha(Commons.Color.urgent, 0.12)
          border.color: Qt.alpha(Commons.Color.urgent, 0.6)
          border.width: 1

          Column {
            id: alertColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: Style.space(8)
            spacing: Style.space(6)

            PlainText {
              width: parent.width
              wrapMode: Text.Wrap
              font.pixelSize: Style.font.body
              text: root.currentAgent
                ? strings.t("alert").arg(root.currentAgent.name)
                    .arg(Commons.I18n.formatNumber(root.currentAgent.percent)).arg(root.currentAgent.window)
                : ""
            }

            Button {
              visible: root.status !== null && root.status.next !== "" && root.status.contextId !== ""
              iconText: "\u{f04e1}"
              text: root.busy ? strings.t("action.working")
                : strings.t("action.handoff").arg(root.agentName(root.status ? root.status.next : ""))
              fontSize: Style.font.bodySmall
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              bordered: true
              enabled: !root.busy
              onClicked: root.handoff(root.status.next)
            }

            PlainText {
              visible: root.status !== null && root.status.next === ""
              width: parent.width
              wrapMode: Text.Wrap
              font.pixelSize: Style.font.caption
              text: strings.t("alert.none")
            }
          }
        }

        // ---------- Agents ----------
        Column {
          width: parent.width
          spacing: Style.space(8)

          Repeater {
            model: root.status ? root.status.agents : []

            Column {
              id: agentRow
              required property var modelData
              readonly property bool isCurrent: root.status && modelData.id === root.status.current
              readonly property bool canTake: modelData.installed && !modelData.over && !isCurrent
              width: parent.width
              spacing: Style.space(3)
              opacity: modelData.installed ? 1 : 0.45

              Item {
                width: parent.width
                height: Math.max(nameText.implicitHeight, rowButton.implicitHeight)

                PlainText {
                  id: nameText
                  anchors.left: parent.left
                  anchors.right: rowButton.visible ? rowButton.left : parent.right
                  anchors.rightMargin: Style.space(6)
                  anchors.verticalCenter: parent.verticalCenter
                  elide: Text.ElideRight
                  font.pixelSize: Style.font.body
                  font.bold: agentRow.isCurrent
                  text: (agentRow.isCurrent ? "\u{f0734} " : "") + agentRow.modelData.name
                }

                Button {
                  id: rowButton
                  visible: agentRow.canTake && root.status && root.status.current !== "" && root.status.contextId !== ""
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  text: strings.t("action.handoffShort")
                  fontSize: Style.font.caption
                  verticalPadding: Style.space(2)
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  bordered: true
                  enabled: !root.busy
                  tooltipText: strings.t("action.handoff").arg(agentRow.modelData.name)
                  onClicked: root.handoff(agentRow.modelData.id)
                }
              }

              PlainText {
                width: parent.width
                elide: Text.ElideRight
                font.pixelSize: Style.font.caption
                opacity: 0.7
                color: agentRow.modelData.over ? Commons.Color.urgent : root.bar.foreground
                text: agentRow.detail()
              }

              // Usage meter
              Rectangle {
                visible: agentRow.modelData.hasLimits
                width: parent.width
                height: Style.space(4)
                radius: height / 2
                color: Qt.alpha(root.bar.foreground, 0.12)

                Rectangle {
                  width: parent.width * agentRow.modelData.percent / 100
                  height: parent.height
                  radius: parent.radius
                  color: agentRow.modelData.over ? Commons.Color.urgent : Commons.Color.accent
                  Behavior on width { NumberAnimation { duration: Style.duration(200) } }
                }
              }

              function detail() {
                var a = modelData
                if (!a.installed) return strings.t("agent.notInstalled")
                if (!a.hasLimits) return strings.t("agent.noLimits")
                var parts = [Commons.I18n.formatNumber(a.percent) + "%"]
                if (a.window) parts.push(a.window)
                var m = Model.minutesUntil(a.resetsAt, root.now)
                if (m > 0) {
                  var d = Model.durationParts(m)
                  var text = strings.t(d[0])
                  for (var i = 1; i < d.length; i++) text = text.arg(Commons.I18n.formatNumber(d[i]))
                  parts.push(strings.t("agent.resets").arg(text))
                }
                if (a.stale) parts.push(strings.t("agent.stale"))
                return parts.join(" · ")
              }
            }
          }

          PlainText {
            visible: root.status !== null && root.status.agents.length === 0
            width: parent.width
            wrapMode: Text.Wrap
            font.pixelSize: Style.font.bodySmall
            opacity: 0.7
            text: strings.t("agents.empty")
          }
        }

        PlainText {
          visible: root.message !== "" || root.error !== ""
          width: parent.width
          wrapMode: Text.Wrap
          font.pixelSize: Style.font.caption
          color: root.error !== "" || root.messageIsError ? Commons.Color.urgent : root.bar.foreground
          text: root.error !== "" ? root.error : root.message
        }

        // ---------- Last handoff ----------
        PanelSeparator { foreground: root.bar.foreground; visible: lastRow.visible }

        Item {
          id: lastRow
          readonly property var last: root.status ? root.status.lastHandoff : null
          visible: last !== null
          width: parent.width
          height: Math.max(lastText.implicitHeight, openButton.implicitHeight)

          Column {
            id: lastText
            anchors.left: parent.left
            anchors.right: openButton.left
            anchors.rightMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(1)

            PlainText {
              width: parent.width
              elide: Text.ElideRight
              font.pixelSize: Style.font.bodySmall
              text: lastRow.last
                ? strings.t("last").arg(root.agentName(lastRow.last.from)).arg(root.agentName(lastRow.last.to))
                : ""
            }
            PlainText {
              width: parent.width
              elide: Text.ElideMiddle
              font.pixelSize: Style.font.caption
              opacity: 0.6
              text: lastRow.last ? lastRow.last.dir.replace(Quickshell.env("HOME"), "~") : ""
            }
          }

          Button {
            id: openButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            iconText: "\u{f0219}"
            text: strings.t("action.openHandoff")
            fontSize: Style.font.caption
            verticalPadding: Style.space(2)
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            bordered: true
            onClicked: root.openFile(lastRow.last ? lastRow.last.file : "")
          }
        }

        // ---------- Mock controls ----------
        PanelSeparator { foreground: root.bar.foreground; visible: root.mock }

        Column {
          visible: root.mock
          width: parent.width
          spacing: Style.space(6)

          PlainText {
            width: parent.width
            wrapMode: Text.Wrap
            font.pixelSize: Style.font.caption
            opacity: 0.7
            text: strings.t("mock.hint")
          }

          Flow {
            width: parent.width
            spacing: Style.space(4)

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
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                bordered: true
                onClicked: root.runMock(modelData.args)
              }
            }
          }
        }

        Item {
          width: parent.width
          height: Math.max(dashButton.implicitHeight, refreshButton.implicitHeight)

          Button {
            id: dashButton
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            iconText: "\u{f056e}"
            text: strings.t("action.dashboard")
            fontSize: Style.font.caption
            verticalPadding: Style.space(2)
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            bordered: true
            onClicked: root.openDashboard("")
          }

          PanelActionButton {
            id: refreshButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            iconText: "\u{f0450}"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            tooltipText: strings.t("action.refresh")
            onClicked: root.refresh()
          }
        }
      }
    }
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.bar.foreground
    font.family: root.bar.fontFamily
  }
}
