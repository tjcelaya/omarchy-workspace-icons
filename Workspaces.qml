import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.Commons
// QtQuick 6.12 has a Color singleton of its own, so the palette is always Commons.Color.
import qs.Commons as Commons
import qs.Ui

// Workspace switcher that renders "1: [icons] | 2: [icons] | 3: | ..." — each workspace
// number followed by the icons of the windows on it. Window-to-icon resolution runs in
// bin/wsicons-state (desktop entries, Omarchy webapps, the program inside terminals); this
// file turns its icon names into image paths with the same themed lookup the launcher uses.
BarWidget {
  id: root
  moduleName: "tjcelaya.workspace-icons"

  readonly property string stateScript: {
    var url = String(Qt.resolvedUrl("bin/wsicons-state"))
    return decodeURIComponent(url.replace(/^file:\/\//, ""))
  }

  readonly property string separator: String(root.setting("separator", "|"))
  readonly property bool dedupe: root.setting("dedupe", true) !== false
  readonly property int pollSec: Math.max(1, Number(root.setting("pollSec", 3)) || 3)
  readonly property int iconSize: Math.max(10, Number(root.setting("iconSize", 14)) || 14)
  readonly property var persistentIds: parseIds(String(root.setting("persistentWorkspaces", "1-5")))
  // "omarchy bar set" stores true as the string "true" unless --json is given.
  readonly property bool perMonitor: isTrue(root.setting("perMonitor", false))
  // Hyprland monitor of the bar surface this instance lives on (one bar per monitor).
  readonly property var screenMonitor: root.QsWindow.window && root.QsWindow.window.screen
    ? Hyprland.monitorFor(root.QsWindow.window.screen) : null
  readonly property color textColor: bar && bar.barForeground ? bar.barForeground : Commons.Color.bar.text
  readonly property color activeColor: bar && bar.urgent ? bar.urgent : Commons.Color.bar.active

  // [{ws, class, title, program, icon, glyph}] from the last helper run.
  property var windows: []

  function isTrue(value) {
    return value === true || String(value).trim().toLowerCase() === "true"
  }

  function parseIds(raw) {
    var ids = []
    var parts = raw.split(/[,\s]+/)
    for (var i = 0; i < parts.length; i++) {
      var range = parts[i].match(/^(\d+)(?:-(\d+))?$/)
      if (!range) continue
      var first = Number(range[1])
      var last = range[2] ? Number(range[2]) : first
      for (var id = first; id <= last && id <= 99; id++) {
        if (ids.indexOf(id) === -1) ids.push(id)
      }
    }
    return ids
  }

  // Names of the outputs the shell draws a bar on. A mirrored or disabled monitor has no
  // wl_output, so Hyprland can leave a workspace on it that no bar would otherwise list.
  function barOutputNames() {
    var names = []
    var screens = Quickshell.screens
    for (var i = 0; i < screens.length; i++) names.push(screens[i].name)
    return names
  }

  // With perMonitor, a workspace that lives on another monitor with a bar is left to that
  // bar; a persistent workspace that does not exist yet shows on every bar.
  function workspaceIds() {
    var elsewhere = []
    var ids = []
    var outputs = root.perMonitor ? barOutputNames() : []
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      var id = values[i].id
      if (id <= 0) continue
      var monitor = values[i].monitor
      if (root.perMonitor && root.screenMonitor && monitor && monitor.name !== root.screenMonitor.name
          && outputs.indexOf(monitor.name) !== -1) {
        elsewhere.push(id)
      } else if (ids.indexOf(id) === -1) {
        ids.push(id)
      }
    }
    for (var p = 0; p < root.persistentIds.length; p++) {
      var pid = root.persistentIds[p]
      if (ids.indexOf(pid) === -1 && elsewhere.indexOf(pid) === -1) ids.push(pid)
    }
    for (var j = 0; j < root.windows.length; j++) {
      var ws = root.windows[j].ws
      if (ws > 0 && ids.indexOf(ws) === -1 && elsewhere.indexOf(ws) === -1) ids.push(ws)
    }
    ids.sort(function(left, right) { return left - right })
    return ids
  }

  function iconSource(icon) {
    var value = String(icon || "")
    if (value.charAt(0) === "/") return Util.fileUrl(value)
    if (value.length > 0) {
      var themed = Quickshell.iconPath(value, true)
      if (themed.length > 0) return themed
    }
    return ""
  }

  // Image source or glyph for a window: {source, glyph}.
  function windowIcon(w) {
    if (w.glyph) return { source: "", glyph: w.glyph }
    var source = root.iconSource(w.icon)
    if (source === "") {
      var entry = DesktopEntries.heuristicLookup(w["class"])
      source = entry ? root.iconSource(entry.icon) : ""
    }
    if (source === "") source = Quickshell.iconPath("application-x-executable", true)
    return { source: source, glyph: "" }
  }

  function windowsOn(ws) {
    return root.windows.filter(function(w) { return w.ws === ws })
  }

  // Bar icons for one workspace, in window order, one per distinct icon when deduping.
  function iconsFor(ws) {
    var items = []
    var seen = ({})
    var list = root.windowsOn(ws)
    for (var i = 0; i < list.length; i++) {
      var item = root.windowIcon(list[i])
      var key = item.glyph || item.source
      if (root.dedupe && seen[key]) continue
      seen[key] = true
      items.push(item)
    }
    return items
  }

  // Hover panel rows for one workspace: each window, then the agents inside it.
  function rowsFor(ws) {
    var rows = []
    var list = root.windowsOn(ws)
    for (var i = 0; i < list.length; i++) {
      var w = list[i]
      var icon = root.windowIcon(w)
      rows.push({ kind: "window", ws: ws, source: icon.source, glyph: icon.glyph, address: w.address,
                  title: w.title || w["class"], subtitle: w.program || "" , status: "", focus: [], stop: [] })
      var agents = w.agents || []
      for (var j = 0; j < agents.length; j++) {
        var a = agents[j]
        var dir = String(a.cwd || "").replace(/\/$/, "").split("/").pop() || a.cwd
        rows.push({ kind: "agent", ws: ws, source: "", glyph: a.status === "working" ? "\uDB81\uDC6E" : "\uDB80\uDD8D",
                    address: "", title: a.agent + " · " + dir, subtitle: [a.cwd, a.status, a.pane].filter(function(x) { return x }).join(" · "),
                    status: a.status || "", focus: a.focus || [], stop: a.stop || [] })
      }
    }
    return rows
  }

  function focusWindow(address) {
    if (!root.bar || !address) return
    root.bar.run("hyprctl dispatch " + Util.shellQuote("hl.dsp.focus({ window = \"address:" + address + "\" })")
      + " >/dev/null 2>&1 || hyprctl dispatch focuswindow " + Util.shellQuote("address:" + address))
  }

  function activateRow(row) {
    if (row.kind === "agent" && row.focus.length > 0) Quickshell.execDetached(row.focus)
    else root.focusWindow(row.address)
    root.hoverCell = null
    root.panelCell = null
  }

  // Ask a window to close; the app may prompt or refuse. Older Hyprland takes the classic dispatcher.
  function closeWindow(address) {
    if (!root.bar || !address) return
    root.bar.run("hyprctl dispatch " + Util.shellQuote("hl.dsp.window.close({ window = \"address:" + address + "\" })")
      + " >/dev/null 2>&1 || hyprctl dispatch closewindow " + Util.shellQuote("address:" + address))
  }

  // Middle click ends what a row stands for. An agent row runs the stop argv that modelctl-agents
  // supplies (its herdr pane is closed, a plain process gets SIGTERM); a window row asks the
  // window to close. The panel stays open so the row can be watched going away.
  function closeRow(row) {
    if (row.kind === "agent") {
      if (row.stop.length > 0) Quickshell.execDetached(row.stop)
      return
    }
    root.closeWindow(row.address)
  }

  function focusWorkspace(id) {
    if (!root.bar) return
    root.bar.run("hyprctl dispatch " + Util.shellQuote("hl.dsp.focus({ workspace = \"" + id + "\" })"))
  }

  function moveWindowToWorkspace(address, targetWs) {
    var ws = Math.floor(Number(targetWs))
    var addr = String(address || "")
    if (!root.bar || ws <= 0 || !/^0x[0-9a-fA-F]+$/.test(addr)) return
    var expr = 'hl.dsp.window.move({ workspace = "' + ws + '", follow = false, window = "address:' + addr + '" })'
    root.bar.run("(hyprctl dispatch " + Util.shellQuote(expr)
      + " >/dev/null 2>&1 || hyprctl dispatch movetoworkspacesilent " + Util.shellQuote(ws + ",address:" + addr) + ")")
    eventDebounce.restart()
  }

  function refresh() {
    if (stateProc.running) {
      refreshAgain = true
      return
    }
    stateProc.running = true
  }

  property bool refreshAgain: false
  property var pendingWindows: null

  // Drag-and-drop state for moving a window row from the hover panel to a workspace cell.
  property bool dragging: false
  property string dragAddress: ""
  property int dragSourceWs: -1
  property string dragIconSource: ""
  property string dragGlyph: ""
  property string dragTitle: ""
  property real dragScreenX: 0
  property real dragScreenY: 0
  property int dropTargetWs: -1

  function barToScreenPoint(scenePoint) {
    var win = root.QsWindow.window
    var x = scenePoint.x
    var y = scenePoint.y
    if (!win || !win.screen) return { x: x, y: y }
    var pos = root.bar ? root.bar.position : "top"
    if (pos === "bottom") y += Math.max(0, win.screen.height - win.height)
    else if (pos === "right") x += Math.max(0, win.screen.width - win.width)
    return { x: x, y: y }
  }

  function popupToBarScenePoint(popupPoint) {
    var win = root.QsWindow.window
    var cell = root.panelCell
    if (!win || !cell) return { x: popupPoint.x, y: popupPoint.y }
    var cellPos = cell.mapToItem(null, 0, 0)
    var pos = root.bar ? root.bar.position : "top"
    var barW = win.width > 0 ? win.width : (win.screen ? win.screen.width : 0)
    var originX = barW > 0 ? Math.max(0, Math.min(cellPos.x, Math.max(0, barW - panelWindow.width))) : cellPos.x
    var originY = pos === "bottom" ? (cellPos.y - 4 - panelWindow.height) : (cellPos.y + cell.height + 4)
    return { x: originX + popupPoint.x, y: originY + popupPoint.y }
  }

  function hitTestWorkspace(scenePoint) {
    var pos = root.bar ? root.bar.position : "top"
    var padAlong = 4
    var padEdge = 16
    var padInner = 6
    for (var i = 0; i < wsRepeater.count; i++) {
      var group = wsRepeater.itemAt(i)
      if (!group || !group.cellItem) continue
      var cell = group.cellItem
      var p = cell.mapToItem(null, 0, 0)
      var hit = false
      if (pos === "bottom") {
        hit = scenePoint.x >= p.x - padAlong && scenePoint.x <= p.x + cell.width + padAlong
          && scenePoint.y >= p.y - padInner && scenePoint.y <= p.y + cell.height + padEdge
      } else if (pos === "left") {
        hit = scenePoint.y >= p.y - padAlong && scenePoint.y <= p.y + cell.height + padAlong
          && scenePoint.x >= p.x - padEdge && scenePoint.x <= p.x + cell.width + padInner
      } else if (pos === "right") {
        hit = scenePoint.y >= p.y - padAlong && scenePoint.y <= p.y + cell.height + padAlong
          && scenePoint.x >= p.x - padInner && scenePoint.x <= p.x + cell.width + padEdge
      } else {
        hit = scenePoint.x >= p.x - padAlong && scenePoint.x <= p.x + cell.width + padAlong
          && scenePoint.y >= p.y - padEdge && scenePoint.y <= p.y + cell.height + padInner
      }
      if (hit) return group.modelData
    }
    return -1
  }

  function beginDrag(address, sourceWs, iconSource, glyph, title, barScenePoint) {
    if (!address) return
    panelClose.stop()
    root.dragAddress = address
    root.dragSourceWs = sourceWs
    root.dragIconSource = iconSource || ""
    root.dragGlyph = glyph || ""
    root.dragTitle = title || ""
    root.dragging = true
    root.updateDrag(barScenePoint)
  }

  function updateDrag(barScenePoint) {
    if (!root.dragging) return
    var sp = root.barToScreenPoint(barScenePoint)
    root.dragScreenX = sp.x
    root.dragScreenY = sp.y
    root.dropTargetWs = root.hitTestWorkspace(barScenePoint)
  }

  function finishDrag() {
    if (root.dragging && root.dropTargetWs > 0 && root.dropTargetWs !== root.dragSourceWs) {
      root.moveWindowToWorkspace(root.dragAddress, root.dropTargetWs)
    }
    root.endDrag()
  }

  function cancelDrag() {
    root.endDrag()
  }

  function endDrag() {
    root.dragging = false
    root.dragAddress = ""
    root.dragSourceWs = -1
    root.dragIconSource = ""
    root.dragGlyph = ""
    root.dragTitle = ""
    root.dropTargetWs = -1
    root.hoverCell = null
    root.panelCell = null
    if (root.pendingWindows !== null) {
      root.windows = root.pendingWindows
      root.pendingWindows = null
    }
  }

  // Workspace cell under the pointer. The panel stays while the cell or the panel is hovered.
  property Item hoverCell: null
  property Item panelCell: null
  readonly property var panelRows: panelCell ? root.rowsFor(panelCell.ws) : []

  onHoverCellChanged: {
    if (root.dragging) return
    if (hoverCell) { panelCell = hoverCell; panelClose.stop() }
    else panelClose.restart()
  }

  Timer {
    id: panelClose
    interval: 250
    onTriggered: if (!root.dragging && !root.hoverCell && !panelHover.hovered) root.panelCell = null
  }

  PopupWindow {
    id: panelWindow
    visible: root.panelCell !== null && root.panelRows.length > 0
    color: "transparent"
    implicitWidth: Math.ceil(panelBubble.implicitWidth)
    implicitHeight: Math.ceil(panelBubble.implicitHeight)

    anchor {
      item: root.panelCell
      adjustment: PopupAdjustment.Slide
      edges: Edges.Top | Edges.Left
      gravity: root.bar && root.bar.position === "bottom" ? (Edges.Top | Edges.Right) : (Edges.Bottom | Edges.Right)
      rect.x: 0
      rect.y: root.bar && root.bar.position === "bottom" ? -4 : (root.panelCell ? root.panelCell.height + 4 : 0)
      rect.width: 1
      rect.height: 1
    }

    BorderSurface {
      id: panelBubble
      implicitWidth: panelColumn.implicitWidth + 16
      implicitHeight: panelColumn.implicitHeight + 12
      color: Commons.Color.tooltip.background
      borderSpec: Border.surfaceSpec("tooltip", "border", Commons.Color.tooltip.border, 1)
      radius: Style.cornerRadius
      opacity: root.dragging ? 0.35 : 1

      Behavior on opacity {
        NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
      }

      HoverHandler {
        id: panelHover
        onHoveredChanged: if (!hovered) panelClose.restart()
      }

      Column {
        id: panelColumn
        anchors.centerIn: parent
        spacing: 2

        Repeater {
          model: root.panelRows

          Rectangle {
            id: row
            required property var modelData
            readonly property bool agent: modelData.kind === "agent"
            readonly property real indent: agent ? 8 + root.iconSize + 8 : 8
            readonly property real textWidth: Math.min(Math.max(titleText.implicitWidth, subtitleText.visible ? subtitleText.implicitWidth : 0), 360)
            width: indent + rowContent.implicitWidth + 8
            height: rowContent.implicitHeight + 8
            radius: Style.cornerRadius / 2
            color: rowArea.containsMouse && !root.dragging ? Qt.rgba(Commons.Color.tooltip.text.r, Commons.Color.tooltip.text.g, Commons.Color.tooltip.text.b, 0.12) : "transparent"
            opacity: root.dragging && !row.agent && row.modelData.address === root.dragAddress ? 0.35 : 1

            RowLayout {
              id: rowContent
              anchors.left: parent.left
              anchors.leftMargin: row.indent
              anchors.verticalCenter: parent.verticalCenter
              spacing: 8

              Item {
                implicitWidth: root.iconSize
                implicitHeight: root.iconSize
                Image {
                  anchors.fill: parent
                  visible: row.modelData.glyph === ""
                  source: row.modelData.source
                  sourceSize.width: root.iconSize * 2
                  sourceSize.height: root.iconSize * 2
                  fillMode: Image.PreserveAspectFit
                  smooth: true
                }
                Text {
                  anchors.centerIn: parent
                  visible: row.modelData.glyph !== ""
                  text: row.modelData.glyph
                  color: row.modelData.status === "working" ? root.activeColor : Commons.Color.tooltip.text
                  font.family: root.bar ? root.bar.fontFamily : Style.font.family
                  font.pixelSize: root.iconSize
                }
              }

              ColumnLayout {
                spacing: 1
                Layout.preferredWidth: row.textWidth
                Text {
                  id: titleText
                  Layout.preferredWidth: row.textWidth
                  textFormat: Text.PlainText
                  text: row.modelData.title
                  elide: Text.ElideRight
                  color: Commons.Color.tooltip.text
                  font.family: root.bar ? root.bar.fontFamily : Style.font.family
                  font.pixelSize: Style.font.body
                }
                Text {
                  id: subtitleText
                  Layout.preferredWidth: row.textWidth
                  visible: row.modelData.subtitle !== ""
                  textFormat: Text.PlainText
                  text: row.modelData.subtitle
                  elide: Text.ElideRight
                  color: Commons.Color.tooltip.text
                  opacity: 0.6
                  font.family: root.bar ? root.bar.fontFamily : Style.font.family
                  font.pixelSize: Style.font.bodySmall
                }
              }
            }

            MouseArea {
              id: rowArea
              anchors.fill: parent
              hoverEnabled: true
              acceptedButtons: Qt.LeftButton | Qt.MiddleButton
              cursorShape: dragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor
              readonly property bool draggable: !row.agent && row.modelData.address !== ""
              property bool dragging: false
              property int pressButton: Qt.NoButton
              property real pressedX: 0
              property real pressedY: 0
              onPressed: function(mouse) {
                dragging = false
                pressButton = mouse.button
                pressedX = mouse.x
                pressedY = mouse.y
                mouse.accepted = true
              }
              onPositionChanged: function(mouse) {
                if (!draggable || pressButton !== Qt.LeftButton || !(mouse.buttons & Qt.LeftButton)) return
                var dist = Math.abs(mouse.x - pressedX) + Math.abs(mouse.y - pressedY)
                if (!dragging && dist >= Style.space(4)) {
                  dragging = true
                  var p = root.popupToBarScenePoint(rowArea.mapToItem(null, mouse.x, mouse.y))
                  root.beginDrag(row.modelData.address, row.modelData.ws, row.modelData.source, row.modelData.glyph, row.modelData.title, p)
                } else if (dragging) {
                  root.updateDrag(root.popupToBarScenePoint(rowArea.mapToItem(null, mouse.x, mouse.y)))
                }
              }
              onReleased: function(mouse) {
                var wasDragging = dragging
                var btn = pressButton
                dragging = false
                pressButton = Qt.NoButton
                if (wasDragging) {
                  root.finishDrag()
                } else if (mouse.x >= 0 && mouse.x <= width && mouse.y >= 0 && mouse.y <= height) {
                  if (btn === Qt.MiddleButton) root.closeRow(row.modelData)
                  else root.activateRow(row.modelData)
                }
              }
              onCanceled: {
                var wasDragging = dragging
                dragging = false
                pressButton = Qt.NoButton
                if (wasDragging) root.cancelDrag()
              }
            }
          }
        }
      }
    }
  }

  Process {
    id: stateProc
    command: [
      "python3", root.stateScript,
      "--terminals", String(root.setting("terminalClasses", "foot,footclient,Alacritty,kitty,com.mitchellh.ghostty,org.omarchy.agent")),
      "--programs", String(root.setting("programIcons", "")),
      "--agent-icon", String(root.setting("agentIcon", "\uDB81\uDE74"))
    ]
    stdout: StdioCollector {
      onStreamFinished: {
        try {
          var parsed = JSON.parse(text).windows || []
          if (root.dragging) root.pendingWindows = parsed
          else root.windows = parsed
        } catch (e) {
          console.warn("workspace-icons: bad helper output:", e)
        }
      }
    }
    onExited: function(code) {
      if (code !== 0) console.warn("workspace-icons: helper exited with", code)
      if (root.refreshAgain) {
        root.refreshAgain = false
        root.refresh()
      }
    }
  }

  // Window events refresh quickly; the timer catches programs starting or exiting inside a
  // terminal, which Hyprland does not report.
  Timer {
    id: eventDebounce
    interval: 120
    onTriggered: root.refresh()
  }

  Timer {
    interval: root.pollSec * 1000
    running: true
    repeat: true
    onTriggered: root.refresh()
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      switch (event.name) {
      case "openwindow":
      case "closewindow":
      case "movewindow":
      case "movewindowv2":
      case "windowtitle":
      case "windowtitlev2":
      case "activewindow":
      case "createworkspace":
      case "destroyworkspace":
        eventDebounce.restart()
      }
    }
  }

  Component.onCompleted: root.refresh()

  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

  implicitWidth: grid.implicitWidth + trailingGap
  implicitHeight: grid.implicitHeight

  GridLayout {
    id: grid
    anchors.fill: parent
    anchors.rightMargin: root.trailingGap
    flow: root.vertical ? GridLayout.TopToBottom : GridLayout.LeftToRight
    rows: root.vertical ? -1 : 1
    columns: root.vertical ? 1 : -1
    columnSpacing: 0
    rowSpacing: root.vertical ? Style.space(2) : 0

    Repeater {
      id: wsRepeater
      model: root.workspaceIds()

      RowLayout {
        id: group
        required property int modelData
        required property int index

        readonly property var icons: root.iconsFor(modelData)
        readonly property bool focused: Hyprland.focusedWorkspace !== null && Hyprland.focusedWorkspace.id === modelData
        readonly property bool occupied: icons.length > 0
        readonly property Item cellItem: cell

        spacing: 0

        Text {
          visible: !root.vertical && group.index > 0 && root.separator.length > 0
          text: root.separator
          color: root.textColor
          opacity: 0.35
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.body
          Layout.leftMargin: Style.spaceReal(1)
          Layout.rightMargin: Style.spaceReal(1)
        }

        WidgetButton {
          id: cell
          bar: root.bar
          text: ""
          labelVisible: false
          hasVisualContent: true
          useActiveColor: false
          dimmed: !group.occupied && !group.focused
          // The bar's shared tooltip is centered plain text; this widget shows its own panel.
          tooltipText: ""
          readonly property int ws: group.modelData
          onTooltipHoveredChanged: {
            if (tooltipHovered) root.hoverCell = cell
            else if (root.hoverCell === cell) root.hoverCell = null
          }
          fixedWidth: root.vertical ? root.barSize : content.implicitWidth + Style.spaceReal(3) * 2
          fixedHeight: root.vertical ? content.implicitHeight + Style.spaceReal(2) * 2 : root.barSize
          onPressed: function() { root.focusWorkspace(group.modelData) }

          Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: Style.cornerRadius / 2
            color: Util.alpha(root.activeColor, 0.22)
            border.width: 1
            border.color: Util.alpha(root.activeColor, 0.75)
            opacity: root.dragging && root.dropTargetWs === group.modelData && root.dropTargetWs !== root.dragSourceWs ? 1 : 0
            visible: opacity > 0
            Behavior on opacity {
              NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
            }
          }

          Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.leftMargin: Style.spaceReal(2)
            anchors.rightMargin: Style.spaceReal(2)
            height: 2
            radius: 1
            color: root.activeColor
            visible: group.focused && !root.vertical
          }

          GridLayout {
            id: content
            anchors.centerIn: parent
            flow: root.vertical ? GridLayout.TopToBottom : GridLayout.LeftToRight
            rows: root.vertical ? -1 : 1
            columns: root.vertical ? 1 : -1
            columnSpacing: Style.spaceReal(1.5)
            rowSpacing: Style.spaceReal(1)

            Text {
              text: (group.modelData === 10 ? "0" : String(group.modelData)) + (root.vertical ? "" : ":")
              color: group.focused ? root.activeColor : root.textColor
              font.family: root.bar ? root.bar.fontFamily : Style.font.family
              font.pixelSize: Style.font.body
              font.bold: group.focused
              Layout.alignment: Qt.AlignCenter
            }

            Repeater {
              model: group.icons

              Item {
                required property var modelData
                implicitWidth: root.iconSize
                implicitHeight: root.iconSize
                Layout.alignment: Qt.AlignCenter

                Image {
                  anchors.fill: parent
                  visible: modelData.glyph === ""
                  source: modelData.source
                  sourceSize.width: root.iconSize * 2
                  sourceSize.height: root.iconSize * 2
                  fillMode: Image.PreserveAspectFit
                  smooth: true
                  asynchronous: true
                }

                Text {
                  anchors.centerIn: parent
                  visible: modelData.glyph !== ""
                  text: modelData.glyph
                  color: root.textColor
                  font.family: root.bar ? root.bar.fontFamily : Style.font.family
                  font.pixelSize: root.iconSize
                }
              }
            }
          }
        }
      }
    }
  }

  PanelWindow {
    id: dragGhostWindow
    readonly property bool validDrop: root.dropTargetWs > 0 && root.dropTargetWs !== root.dragSourceWs
    readonly property var hostScreen: root.QsWindow.window ? root.QsWindow.window.screen : null
    screen: hostScreen
    visible: root.dragging && hostScreen !== null
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "workspace-icons-drag-ghost"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }

    // Empty input region so the ghost never steals the active pointer grab.
    mask: Region {}

    BorderSurface {
      x: Math.round(root.dragScreenX - width / 2)
      y: Math.round(root.dragScreenY - height / 2)
      implicitWidth: ghostRow.implicitWidth + 12
      implicitHeight: ghostRow.implicitHeight + 8
      color: Commons.Color.tooltip.background
      borderSpec: Border.surfaceSpec("tooltip", "border", dragGhostWindow.validDrop ? root.activeColor : Commons.Color.tooltip.border, 1)
      radius: Style.cornerRadius
      opacity: 0.94

      RowLayout {
        id: ghostRow
        anchors.centerIn: parent
        spacing: 6

        Item {
          implicitWidth: root.iconSize
          implicitHeight: root.iconSize
          Image {
            anchors.fill: parent
            visible: root.dragGlyph === ""
            source: root.dragIconSource
            sourceSize.width: root.iconSize * 2
            sourceSize.height: root.iconSize * 2
            fillMode: Image.PreserveAspectFit
            smooth: true
          }
          Text {
            anchors.centerIn: parent
            visible: root.dragGlyph !== ""
            textFormat: Text.PlainText
            text: root.dragGlyph
            color: Commons.Color.tooltip.text
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: root.iconSize
          }
        }

        Text {
          visible: root.dragTitle !== ""
          Layout.maximumWidth: 180
          textFormat: Text.PlainText
          text: root.dragTitle
          elide: Text.ElideRight
          color: Commons.Color.tooltip.text
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.bodySmall
        }
      }
    }
  }
}
