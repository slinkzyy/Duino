import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Dialogs
import QtQuick.Layouts
import Duino 1.0

ApplicationWindow {
    id: win
    visible: true
    width: 1240
    height: 780
    minimumWidth: 480
    minimumHeight: 420
    title: backend.projectLoaded ? (backend.projectName + " — Duino") : "Duino"
    color: bgBase

    Material.theme: theme.isDark ? Material.Dark : Material.Light
    Material.accent: theme.accent
    Material.roundedScale: theme.radius

    property int activeSideTab: 0 // 0=Explorer, 1=Boards, 2=Libraries, 3=Docs
    property bool sideBarVisible: true
    property int activeBottomTab: 0 // 0=Output, 1=Serial Monitor, 2=Plotter
    property bool bottomPanelVisible: true
    property bool autoScrollSerial: true
    property bool serialPoppedOut: false
    property bool plotterPoppedOut: false
    property var serialCommandHistory: []
    property bool showProjectPicker: false
    property bool showNewProject: false
    property bool showThemePicker: false
    property bool showCommandPalette: false
    property string commandPaletteQuery: ""
    property bool serialHexMode: false
    property var activeSymbolInfo: ({})
    property string themeSearchQuery: ""
    property string themeModeFilter: "All" // "All", "Dark", "Light", "Imported"
    property string themeImportNotice: ""
    property bool showLibraryFiles: false
    property bool showModulePhotos: true
    property int editorFontSize: 13
    property string selectedStarterSlug: "blink"
    property bool newProjTldrMode: false
    readonly property string autoGenLibWarning: qsTr("Duino auto-generated a starter C++/Dlang bridge by scanning this Arduino library's headers. It hasn't been hand-curated yet — it may not cover every feature and might need manual edits.")
    property string libSearchQuery: ""
    property string libCategoryFilter: "All"
    property bool libCardTldrMode: false
    property bool libCatalogLoaded: false
    property var hoveredLibItem: null
    property real hoveredLibY: 120
    readonly property bool showingLibCard: backend.selectedLibraryCard !== undefined
                                           && backend.selectedLibraryCard.name !== undefined
                                           && backend.selectedLibraryCard.name.length > 0
    property var completionItems: []
    property int completionIndex: 0
    property bool suppressNextCompletion: false
    property bool showFindBar: false
    property bool showReplaceRow: false
    property string findQuery: ""
    property string replaceQuery: ""
    property var findMatches: []
    property int findMatchIdx: -1
    property int errorHighlightLine: -1
    property bool showNewFileInput: false
    property int cursorLine: 1
    property int cursorCol: 1

    function ensureLibraryCatalogLoaded() {
        if (!libCatalogLoaded) {
            libCatalogLoaded = true
            backend.searchLibraries(libSearchQuery, libCategoryFilter)
        }
        if (backend.projectLoaded) {
            backend.refreshInstalledLibraries()
        }
    }

    function runLibrarySearch() {
        libCatalogLoaded = true
        if (libCategoryFilter === "Installed") {
            backend.refreshInstalledLibraries()
        } else {
            backend.searchLibraries(libSearchQuery, libCategoryFilter)
        }
    }

    Timer {
        id: libSearchDebounce
        interval: 320
        repeat: false
        onTriggered: runLibrarySearch()
    }

    function openNewProjectModal() {
        showProjectPicker = false
        backend.clearInitError()
        newProjNameInput.text = ""
        newProjFolderEdited = false
        newProjFolderInput.text = backend.homeDir + "/MyDuinoProject"
        newProjUseCatalog = false
        selectedNewBoard = null
        selectedStarterSlug = "blink"
        newProjTldrMode = false
        showNewProject = true
        backend.detectBoards(false)
    }

    function switchEditorFile(relPath) {
        if (!relPath || relPath.length === 0) return
        if (backend.activeFile.length > 0) {
            var flick = editorScroll.contentItem
            backend.saveTabViewState(codeArea.cursorPosition, flick ? flick.contentY : 0)
        }
        backend.closeLibraryCard()
        backend.openFile(relPath)
    }

    function jumpToDefinitionAtCursor() {
        if (!backend.projectLoaded || showingLibCard) return
        var def = backend.findDefinition(codeArea.text, codeArea.cursorPosition)
        if (!def) return
        if (def.found && def.relPath) {
            jumpToLocation(def.relPath, def.line || 1, def.col || 1)
        } else if (def.anchor) {
            backend.openDocs(def.anchor)
        }
    }

    property var outlineItems: []

    onClosing: function(close) {
        backend.saveAllDirtyTabs()
    }

    function toggleLineComment() {
        if (!backend.projectLoaded || showingLibCard) return
        var txt = codeArea.text
        var s0 = Math.min(codeArea.selectionStart, codeArea.selectionEnd)
        var s1 = Math.max(codeArea.selectionStart, codeArea.selectionEnd)
        var blockStart = txt.lastIndexOf("\n", s0 - 1) + 1
        var blockEnd = txt.indexOf("\n", s1)
        if (blockEnd < 0) blockEnd = txt.length
        var lines = txt.slice(blockStart, blockEnd).split("\n")
        var allCommented = true
        for (var i = 0; i < lines.length; ++i) {
            if (lines[i].trim().length > 0 && !/^\s*\/\//.test(lines[i])) {
                allCommented = false
                break
            }
        }
        for (var j = 0; j < lines.length; ++j) {
            if (allCommented) {
                lines[j] = lines[j].replace(/^(\s*)\/\/\s?/, "$1")
            } else if (lines[j].trim().length > 0) {
                lines[j] = lines[j].replace(/^(\s*)/, "$1// ")
            }
        }
        var replaced = lines.join("\n")
        codeArea.remove(blockStart, blockEnd)
        codeArea.insert(blockStart, replaced)
        if (s0 !== s1) codeArea.select(blockStart, blockStart + replaced.length)
        else codeArea.cursorPosition = Math.min(codeArea.length, blockStart + replaced.length)
    }

    property bool newProjFolderEdited: false
    property bool newProjUseCatalog: false
    property var selectedNewBoard: null

    Connections {
        target: backend
        function onProjectCreated(dirPath) {
            showNewProject = false
        }
        function onEditorChanged() {
            if (codeArea.text !== backend.editorText) {
                codeArea.text = backend.editorText
                var targetCur = backend.activeTabCursorPos()
                codeArea.cursorPosition = Math.min(targetCur, codeArea.length)
                var targetScroll = backend.activeTabScrollY()
                if (targetScroll > 0) {
                    Qt.callLater(function() {
                        var flick = editorScroll.contentItem
                        if (flick) {
                            flick.contentY = Math.min(targetScroll, Math.max(0, flick.contentHeight - flick.height))
                        }
                    })
                }
            }
        }
    }

    onActiveChanged: {
        if (active && backend.projectLoaded) {
            backend.refreshProjectFiles(false)
        }
    }

    component RailIcon: Canvas {
        property string iconName: "files"
        property color iconColor: textMuted
        width: 18
        height: 18
        antialiasing: true
        onIconNameChanged: requestPaint()
        onIconColorChanged: requestPaint()
        onPaint: {
            var ctx = getContext("2d")
            ctx.reset()
            ctx.clearRect(0, 0, width, height)
            ctx.strokeStyle = iconColor
            ctx.fillStyle = iconColor
            ctx.lineWidth = 1.55
            ctx.lineCap = "round"
            ctx.lineJoin = "round"

            if (iconName === "files") {
                ctx.beginPath()
                ctx.moveTo(4, 2.5); ctx.lineTo(10.5, 2.5); ctx.lineTo(14.5, 6.5)
                ctx.lineTo(14.5, 15.5); ctx.lineTo(4, 15.5); ctx.closePath()
                ctx.stroke()
                ctx.beginPath()
                ctx.moveTo(10.5, 2.5); ctx.lineTo(10.5, 6.5); ctx.lineTo(14.5, 6.5)
                ctx.stroke()
            } else if (iconName === "boards") {
                ctx.strokeRect(5, 5, 8, 8)
                ctx.beginPath()
                ctx.moveTo(7.5, 2); ctx.lineTo(7.5, 5)
                ctx.moveTo(10.5, 2); ctx.lineTo(10.5, 5)
                ctx.moveTo(7.5, 13); ctx.lineTo(7.5, 16)
                ctx.moveTo(10.5, 13); ctx.lineTo(10.5, 16)
                ctx.moveTo(2, 7.5); ctx.lineTo(5, 7.5)
                ctx.moveTo(2, 10.5); ctx.lineTo(5, 10.5)
                ctx.moveTo(13, 7.5); ctx.lineTo(16, 7.5)
                ctx.moveTo(13, 10.5); ctx.lineTo(16, 10.5)
                ctx.stroke()
            } else if (iconName === "libs") {
                ctx.beginPath()
                ctx.moveTo(9, 2); ctx.lineTo(15.5, 5.5); ctx.lineTo(15.5, 12.5)
                ctx.lineTo(9, 16); ctx.lineTo(2.5, 12.5); ctx.lineTo(2.5, 5.5); ctx.closePath()
                ctx.stroke()
                ctx.beginPath()
                ctx.moveTo(2.5, 5.5); ctx.lineTo(9, 9); ctx.lineTo(15.5, 5.5)
                ctx.moveTo(9, 9); ctx.lineTo(9, 16)
                ctx.stroke()
            } else if (iconName === "docs") {
                ctx.beginPath()
                ctx.moveTo(2.5, 4); ctx.lineTo(7.5, 4); ctx.quadraticCurveTo(9, 4, 9, 6)
                ctx.lineTo(9, 15); ctx.quadraticCurveTo(9, 13.5, 7.5, 13.5); ctx.lineTo(2.5, 13.5); ctx.closePath()
                ctx.stroke()
                ctx.beginPath()
                ctx.moveTo(15.5, 4); ctx.lineTo(10.5, 4); ctx.quadraticCurveTo(9, 4, 9, 6)
                ctx.lineTo(9, 15); ctx.quadraticCurveTo(9, 13.5, 10.5, 13.5); ctx.lineTo(15.5, 13.5); ctx.closePath()
                ctx.stroke()
            } else if (iconName === "panel") {
                ctx.strokeRect(2.5, 3, 13, 12)
                ctx.beginPath()
                ctx.moveTo(2.5, 10.5); ctx.lineTo(15.5, 10.5)
                ctx.stroke()
            } else if (iconName === "theme") {
                ctx.beginPath()
                ctx.arc(9, 9, 6.2, 0, Math.PI * 2)
                ctx.stroke()
                ctx.beginPath()
                ctx.arc(6.8, 7.2, 1.1, 0, Math.PI * 2)
                ctx.arc(10.8, 6.6, 1.1, 0, Math.PI * 2)
                ctx.arc(12.0, 10.2, 1.1, 0, Math.PI * 2)
                ctx.fill()
            } else if (iconName === "build") {
                ctx.beginPath()
                ctx.moveTo(4, 9.5); ctx.lineTo(7.5, 13); ctx.lineTo(14.5, 5.5)
                ctx.stroke()
            } else if (iconName === "flash") {
                ctx.beginPath()
                ctx.moveTo(10, 2); ctx.lineTo(4.5, 10); ctx.lineTo(9, 10)
                ctx.lineTo(8, 16); ctx.lineTo(13.5, 8); ctx.lineTo(9, 8); ctx.closePath()
                ctx.fill()
            } else if (iconName === "lock") {
                ctx.strokeRect(4.5, 8.2, 9, 6.8)
                ctx.beginPath()
                ctx.arc(9, 8.2, 2.8, Math.PI, 0)
                ctx.stroke()
            } else if (iconName === "unlock") {
                ctx.strokeRect(4.5, 8.2, 9, 6.8)
                ctx.beginPath()
                ctx.arc(9, 7.5, 2.8, Math.PI, -0.35)
                ctx.stroke()
            }
        }
    }

    component SerialLogPane: Rectangle {
        id: pane
        property string placeholderText: ""
        property bool autoScroll: true
        property int historyCursor: -1
        property string draftBeforeHistory: ""
        color: bgInput
        clip: true

        function scrollToBottom() {
            var flick = logScroll.contentItem
            if (!flick) return
            flick.contentY = Math.max(0, flick.contentHeight - flick.height)
        }

        function focusPrompt() {
            replInput.forceActiveFocus()
        }

        function lineEndingLabel(mode) {
            if (mode === "CRLF") return "\\r\\n"
            if (mode === "CR") return "\\r"
            if (mode === "NONE") return "raw"
            return "\\n"
        }

        function formatSerialHex(str) {
            if (!str || str.length === 0) return ""
            var out = ""
            for (var i = 0; i < str.length; ++i) {
                var c = str.charCodeAt(i) & 0xFF
                var h = c.toString(16).toUpperCase()
                if (h.length < 2) h = "0" + h
                out += h + (c === 10 ? "\n" : " ")
            }
            return out
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            ScrollView {
                id: logScroll
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                background: Rectangle { color: bgInput }

                TextArea {
                    id: logArea
                    readOnly: true
                    selectByMouse: true
                    wrapMode: TextEdit.Wrap
                    text: ""
                    color: textPrimary
                    font.family: "monospace"
                    font.pixelSize: 12
                    padding: 10
                    topPadding: 10
                    bottomPadding: 10
                    leftPadding: 10
                    rightPadding: 10
                    topInset: 0
                    bottomInset: 0
                    leftInset: 0
                    rightInset: 0
                    background: Rectangle { color: bgInput }

                    Component.onCompleted: {
                        if (backend.serialLog.length > 0) {
                            logArea.text = backend.serialLog
                            if (pane.autoScroll) Qt.callLater(pane.scrollToBottom)
                        }
                    }

                    // Typing directly while focused on the log seamlessly routes to the fused `>` prompt
                    Keys.onPressed: function(event) {
                        if ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_C || event.key === Qt.Key_A)) {
                            return
                        }
                        if (event.text.length > 0 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
                            replInput.forceActiveFocus()
                            if (backend.serialInstantMode) {
                                backend.sendSerialChar(event.text)
                            } else if (event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter) {
                                replInput.text += event.text
                                replInput.cursorPosition = replInput.text.length
                            }
                            event.accepted = true
                        }
                    }
                }

                Text {
                    visible: logArea.length === 0 && pane.placeholderText.length > 0
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 10
                    wrapMode: Text.WordWrap
                    text: pane.placeholderText
                    color: textMuted
                    font.family: "monospace"
                    font.pixelSize: 12
                }
            }

            // Fused Terminal / REPL Prompt Bar (`> ` line mode or `⚡` instant keystroke mode)
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 32
                color: bgChrome
                Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: borderCol }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 8
                    spacing: 6

                    Text {
                        text: backend.serialInstantMode ? "⚡" : ">"
                        color: backend.serialInstantMode ? warnColor : theme.accent
                        font.family: "monospace"
                        font.pixelSize: 13
                        font.bold: true
                        Layout.alignment: Qt.AlignVCenter
                    }

                    TextField {
                        id: replInput
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        verticalAlignment: TextInput.AlignVCenter
                        color: textPrimary
                        placeholderTextColor: textMuted
                        selectionColor: bgSelection
                        selectedTextColor: textPrimary
                        font.family: "monospace"
                        font.pixelSize: 12
                        leftPadding: 2
                        rightPadding: 4
                        topPadding: 0
                        bottomPadding: 0
                        topInset: 0
                        bottomInset: 0
                        background: Item {}
                        placeholderText: backend.serialInstantMode
                                         ? qsTr("Instant keystroke mode — every keypress transmits immediately...")
                                         : (backend.monitorRunning
                                            ? qsTr("Send to board... (Enter to send · ↑↓ history)")
                                            : qsTr("Start Serial Monitor or type & press Enter to send..."))

                        onAccepted: {
                            if (backend.serialInstantMode) return
                            var line = text
                            backend.sendSerialLine(line)
                            if (line.length > 0) {
                                var hist = win.serialCommandHistory.slice()
                                if (hist.length === 0 || hist[hist.length - 1] !== line) {
                                    hist.push(line)
                                    if (hist.length > 50) hist.shift()
                                    win.serialCommandHistory = hist
                                }
                            }
                            text = ""
                            pane.historyCursor = -1
                            pane.draftBeforeHistory = ""
                        }

                        Keys.onPressed: function(event) {
                            if (backend.serialInstantMode) {
                                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                    var eol = backend.serialLineEnding === "CRLF" ? "\r\n"
                                              : (backend.serialLineEnding === "CR" ? "\r" : "\n")
                                    backend.sendSerialChar(eol)
                                    event.accepted = true
                                    return
                                }
                                if (event.text.length > 0 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
                                    backend.sendSerialChar(event.text)
                                    event.accepted = true
                                    return
                                }
                                return
                            }

                            if (event.key === Qt.Key_Up) {
                                var histUp = win.serialCommandHistory
                                if (histUp.length > 0) {
                                    if (pane.historyCursor < 0) {
                                        pane.draftBeforeHistory = replInput.text
                                        pane.historyCursor = histUp.length - 1
                                    } else if (pane.historyCursor > 0) {
                                        pane.historyCursor--
                                    }
                                    replInput.text = histUp[pane.historyCursor]
                                    replInput.cursorPosition = replInput.text.length
                                }
                                event.accepted = true
                            } else if (event.key === Qt.Key_Down) {
                                var histDn = win.serialCommandHistory
                                if (pane.historyCursor >= 0) {
                                    if (pane.historyCursor < histDn.length - 1) {
                                        pane.historyCursor++
                                        replInput.text = histDn[pane.historyCursor]
                                    } else {
                                        pane.historyCursor = -1
                                        replInput.text = pane.draftBeforeHistory
                                    }
                                    replInput.cursorPosition = replInput.text.length
                                }
                                event.accepted = true
                            }
                        }
                    }

                    // Local Echo toggle pill
                    Rectangle {
                        implicitWidth: echoPillTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: backend.serialLocalEcho ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.16) : bgInput
                        border.color: backend.serialLocalEcho ? theme.accent : borderCol
                        border.width: 1
                        Text {
                            id: echoPillTxt
                            anchors.centerIn: parent
                            text: qsTr("Echo")
                            color: backend.serialLocalEcho ? theme.accent : textMuted
                            font.family: "monospace"
                            font.pixelSize: 10
                            font.bold: backend.serialLocalEcho
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.serialLocalEcho = !backend.serialLocalEcho
                        }
                        ToolTip.visible: echoPillHover.hovered
                        ToolTip.text: qsTr("Echo sent input (» text) into the Serial Monitor transcript")
                        HoverHandler { id: echoPillHover }
                    }

                    // Quick TX Macro Pills (status, help, reset)
                    Repeater {
                        model: ["status", "help", "reset"]
                        delegate: Rectangle {
                            visible: pane.width >= 540
                            implicitWidth: macroTxt.implicitWidth + 10
                            implicitHeight: 20
                            radius: Math.min(4, theme.radius)
                            color: macroHover.hovered ? bgHover : bgInput
                            border.color: macroHover.hovered ? theme.accent : borderCol
                            border.width: 1
                            Text {
                                id: macroTxt
                                anchors.centerIn: parent
                                text: modelData
                                color: macroHover.hovered ? textPrimary : textMuted
                                font.family: "monospace"
                                font.pixelSize: 10
                            }
                            HoverHandler { id: macroHover }
                            ToolTip.visible: macroHover.hovered
                            ToolTip.text: qsTr("Click to send '%1' over Serial").arg(modelData)
                            ToolTip.delay: 250
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: backend.sendSerialLine(modelData)
                            }
                        }
                    }

                    // Line Ending cycle pill (\n -> \r\n -> \r -> raw)
                    Rectangle {
                        implicitWidth: eolPillTxt.implicitWidth + 12
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: bgInput
                        border.color: borderCol
                        border.width: 1
                        Text {
                            id: eolPillTxt
                            anchors.centerIn: parent
                            text: pane.lineEndingLabel(backend.serialLineEnding)
                            color: textSecondary
                            font.family: "monospace"
                            font.pixelSize: 10
                            font.bold: true
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.cycleSerialLineEnding()
                        }
                        ToolTip.visible: eolPillHover.hovered
                        ToolTip.text: qsTr("Line ending appended on Enter (click to cycle: \\n · \\r\\n · \\r · raw)")
                        HoverHandler { id: eolPillHover }
                    }

                    // Instant keystroke mode toggle pill
                    Rectangle {
                        implicitWidth: instPillTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: backend.serialInstantMode ? Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.18) : bgInput
                        border.color: backend.serialInstantMode ? warnColor : borderCol
                        border.width: 1
                        Text {
                            id: instPillTxt
                            anchors.centerIn: parent
                            text: qsTr("Instant")
                            color: backend.serialInstantMode ? warnColor : textMuted
                            font.family: "monospace"
                            font.pixelSize: 10
                            font.bold: backend.serialInstantMode
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                backend.serialInstantMode = !backend.serialInstantMode
                                replInput.text = ""
                                replInput.forceActiveFocus()
                            }
                        }
                        ToolTip.visible: instPillHover.hovered
                        ToolTip.text: qsTr("Send every keypress immediately without pressing Enter (great for WASD / single-key menus)")
                        HoverHandler { id: instPillHover }
                    }
                }
            }
        }

        Connections {
            target: backend
            function onSerialChunkAppended(chunk) {
                var flick = logScroll.contentItem
                var savedY = flick ? flick.contentY : 0
                var formatted = win.serialHexMode ? pane.formatSerialHex(chunk) : chunk
                logArea.insert(logArea.length, formatted)
                if (pane.autoScroll) {
                    Qt.callLater(pane.scrollToBottom)
                } else if (flick) {
                    Qt.callLater(function() {
                        if (!pane.autoScroll && flick) {
                            flick.contentY = Math.min(savedY, Math.max(0, flick.contentHeight - flick.height))
                        }
                    })
                }
            }
            function onSerialLogTrimmed(charsRemoved) {
                var flick = logScroll.contentItem
                var savedY = flick ? flick.contentY : 0
                var prevH = flick ? flick.contentHeight : 0
                var removeLen = Math.min(charsRemoved, logArea.length)
                if (removeLen > 0)
                    logArea.remove(0, removeLen)
                if (pane.autoScroll) {
                    Qt.callLater(pane.scrollToBottom)
                } else if (flick) {
                    Qt.callLater(function() {
                        if (!pane.autoScroll && flick) {
                            var delta = Math.max(0, prevH - flick.contentHeight)
                            flick.contentY = Math.max(0, savedY - delta)
                        }
                    })
                }
            }
            function onSerialLogCleared() {
                logArea.clear()
            }
        }

        onAutoScrollChanged: {
            if (autoScroll) Qt.callLater(scrollToBottom)
        }
        onVisibleChanged: {
            if (visible && autoScroll) Qt.callLater(scrollToBottom)
        }
    }

    component SerialPlotterPane: ColumnLayout {
        id: plotPane
        spacing: 0

        readonly property var yStepPresets: [0, 0.25, 0.5, 1, 5, 10, 50, 100, 500]
        function cycleYStep() {
            var cur = backend.plotter.yStep
            for (var i = 0; i < yStepPresets.length; ++i) {
                if (Math.abs(cur - yStepPresets[i]) < 0.001) {
                    backend.plotter.yStep = yStepPresets[(i + 1) % yStepPresets.length]
                    return
                }
            }
            backend.plotter.yStep = 0
        }
        function cycleAxisChannel(which) {
            var cnt = backend.plotter.channelCount
            if (cnt <= 0) return
            if (which === "x") backend.plotter.xChannel = (backend.plotter.xChannel + 1) % cnt
            else if (which === "y") backend.plotter.yChannel = (backend.plotter.yChannel + 1) % cnt
            else if (which === "z") backend.plotter.zChannel = (backend.plotter.zChannel + 1) % cnt
        }
        function channelLabelAt(idx) {
            var names = backend.plotter.channelNames
            if (!names || idx < 0 || idx >= names.length) return "CH" + (idx + 1)
            return names[idx]
        }

        // Instrument Control Strip (horizontally scrollable on narrow tiled windows)
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 32
            color: bgSubheader
            clip: true
            Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: borderCol; z: 2 }

            Flickable {
                anchors.fill: parent
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                contentWidth: Math.max(width, plotCtrlRow.implicitWidth)
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds
                clip: true

                RowLayout {
                    id: plotCtrlRow
                    width: Math.max(parent.width, implicitWidth)
                    height: parent.height
                    spacing: 6

                // View Mode selector: Wave | 2D XY | 3D XYZ
                RowLayout {
                    spacing: 2
                    Repeater {
                        model: [
                            { id: "waveform", label: "Wave" },
                            { id: "xy",       label: "2D XY" },
                            { id: "xyz",      label: "3D XYZ" }
                        ]
                        delegate: Rectangle {
                            readonly property bool active: backend.plotter.viewMode === modelData.id
                            implicitWidth: vmTxt.implicitWidth + 12
                            implicitHeight: 20
                            radius: Math.min(4, theme.radius)
                            color: active ? theme.accent : bgInput
                            border.color: active ? theme.accent : borderCol
                            border.width: 1
                            Text {
                                id: vmTxt
                                anchors.centerIn: parent
                                text: modelData.label
                                color: active ? theme.accentForeground : textSecondary
                                font.pixelSize: 10
                                font.bold: active
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: backend.plotter.viewMode = modelData.id
                            }
                        }
                    }
                }

                Rectangle { width: 1; height: 14; color: borderCol }

                // Waveform mode toggles: Stack | Norm | Step
                RowLayout {
                    visible: backend.plotter.viewMode === "waveform"
                    spacing: 4
                    Repeater {
                        model: [
                            { key: "stack", label: "Lanes", tip: "Split each channel into its own independent oscilloscope lane" },
                            { key: "norm",  label: "Norm",  tip: "Normalize all overlaid channels to 0-100% scale" },
                            { key: "step",  label: "Logic", tip: "Render crisp square-wave step edges (digital/PWM logic mode)" }
                        ]
                        delegate: Rectangle {
                            readonly property bool on: modelData.key === "stack" ? backend.plotter.stackedLanes
                                                       : (modelData.key === "norm" ? backend.plotter.normalizeY : backend.plotter.stepMode)
                            implicitWidth: wtTxt.implicitWidth + 10
                            implicitHeight: 20
                            radius: Math.min(4, theme.radius)
                            color: on ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.18) : bgInput
                            border.color: on ? theme.accent : borderCol
                            border.width: 1
                            Text {
                                id: wtTxt
                                anchors.centerIn: parent
                                text: modelData.label
                                color: on ? theme.accent : textMuted
                                font.pixelSize: 10
                                font.bold: on
                            }
                            HoverHandler { id: wtHover }
                            ToolTip.visible: wtHover.hovered
                            ToolTip.text: modelData.tip
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (modelData.key === "stack") backend.plotter.stackedLanes = !backend.plotter.stackedLanes
                                    else if (modelData.key === "norm") backend.plotter.normalizeY = !backend.plotter.normalizeY
                                    else backend.plotter.stepMode = !backend.plotter.stepMode
                                }
                            }
                        }
                    }
                }

                // 2D XY / 3D XYZ channel binder pills
                RowLayout {
                    visible: backend.plotter.viewMode !== "waveform"
                    spacing: 4
                    Rectangle {
                        implicitWidth: xBindTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: bgInput
                        border.color: "#ff5c7c"
                        Text {
                            id: xBindTxt
                            anchors.centerIn: parent
                            text: "X: " + plotPane.channelLabelAt(backend.plotter.xChannel)
                            color: "#ff5c7c"
                            font.family: "monospace"
                            font.pixelSize: 10
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: plotPane.cycleAxisChannel("x")
                        }
                    }
                    Rectangle {
                        implicitWidth: yBindTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: bgInput
                        border.color: "#34d399"
                        Text {
                            id: yBindTxt
                            anchors.centerIn: parent
                            text: "Y: " + plotPane.channelLabelAt(backend.plotter.yChannel)
                            color: "#34d399"
                            font.family: "monospace"
                            font.pixelSize: 10
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: plotPane.cycleAxisChannel("y")
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.viewMode === "xyz"
                        implicitWidth: zBindTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: bgInput
                        border.color: "#60a5fa"
                        Text {
                            id: zBindTxt
                            anchors.centerIn: parent
                            text: "Z: " + plotPane.channelLabelAt(backend.plotter.zChannel)
                            color: "#60a5fa"
                            font.family: "monospace"
                            font.pixelSize: 10
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: plotPane.cycleAxisChannel("z")
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.viewMode === "xyz"
                        implicitWidth: brdModeTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: backend.plotter.xyzBoardMode ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.18) : bgInput
                        border.color: backend.plotter.xyzBoardMode ? theme.accent : borderCol
                        Text {
                            id: brdModeTxt
                            anchors.centerIn: parent
                            text: backend.plotter.xyzBoardMode ? qsTr("3D Board") : qsTr("3D Trail")
                            color: backend.plotter.xyzBoardMode ? theme.accent : textSecondary
                            font.pixelSize: 10
                            font.bold: backend.plotter.xyzBoardMode
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.plotter.xyzBoardMode = !backend.plotter.xyzBoardMode
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.viewMode === "xyz" && backend.plotter.xyzBoardMode
                        implicitWidth: zeroBtnTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: bgInput
                        border.color: borderCol
                        Text {
                            id: zeroBtnTxt
                            anchors.centerIn: parent
                            text: qsTr("Zero")
                            color: textSecondary
                            font.pixelSize: 10
                            font.bold: true
                        }
                        HoverHandler { id: zeroHover }
                        ToolTip.visible: zeroHover.hovered
                        ToolTip.text: qsTr("Capture stationary gyro bias & zero current board orientation")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.plotter.zeroOrientation()
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.viewMode === "xyz" && backend.plotter.xyzBoardMode
                        implicitWidth: scaleBtnTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: backend.plotter.gyroScaleMode !== "auto" ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.16) : bgInput
                        border.color: backend.plotter.gyroScaleMode !== "auto" ? theme.accent : borderCol
                        Text {
                            id: scaleBtnTxt
                            anchors.centerIn: parent
                            text: backend.plotter.gyroScaleLabel
                            color: backend.plotter.gyroScaleMode !== "auto" ? theme.accent : textSecondary
                            font.family: "monospace"
                            font.pixelSize: 10
                        }
                        HoverHandler { id: scaleHover }
                        ToolTip.visible: scaleHover.hovered
                        ToolTip.text: qsTr("Cycle gyro scale (Auto / Raw ±512 dps / deg/s / rad/s / Raw ±250 / Raw ±2000)")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.plotter.cycleGyroScaleMode()
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.viewMode === "xyz" && backend.plotter.xyzBoardMode
                        implicitWidth: axisBtnTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: backend.plotter.imuAxisPreset !== 0 ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.16) : bgInput
                        border.color: backend.plotter.imuAxisPreset !== 0 ? theme.accent : borderCol
                        Text {
                            id: axisBtnTxt
                            anchors.centerIn: parent
                            text: backend.plotter.imuAxisLabel
                            color: backend.plotter.imuAxisPreset !== 0 ? theme.accent : textSecondary
                            font.family: "monospace"
                            font.pixelSize: 10
                        }
                        HoverHandler { id: axisHover }
                        ToolTip.visible: axisHover.hovered
                        ToolTip.text: qsTr("Cycle PCB IMU chip mounting orientation preset")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.plotter.cycleImuAxisPreset()
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.viewMode === "xyz" && !backend.plotter.xyzBoardMode
                        implicitWidth: uniBtnTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: backend.plotter.uniformTrailScale ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.16) : bgInput
                        border.color: backend.plotter.uniformTrailScale ? theme.accent : borderCol
                        Text {
                            id: uniBtnTxt
                            anchors.centerIn: parent
                            text: backend.plotter.uniformTrailScale ? qsTr("Uniform") : qsTr("Fit Cube")
                            color: backend.plotter.uniformTrailScale ? theme.accent : textSecondary
                            font.pixelSize: 10
                        }
                        HoverHandler { id: uniHover }
                        ToolTip.visible: uniHover.hovered
                        ToolTip.text: qsTr("Toggle aspect-preserving Uniform scale vs Fit Cube per-axis normalization")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.plotter.uniformTrailScale = !backend.plotter.uniformTrailScale
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.viewMode === "xyz"
                        implicitWidth: frontCamTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: bgInput
                        border.color: borderCol
                        Text {
                            id: frontCamTxt
                            anchors.centerIn: parent
                            text: qsTr("Front")
                            color: textSecondary
                            font.pixelSize: 10
                        }
                        HoverHandler { id: frontHover }
                        ToolTip.visible: frontHover.hovered
                        ToolTip.text: qsTr("Align 3D camera straight-on (Yaw 0°, Pitch 0°)")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: plotterView.setCameraFront()
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.viewMode === "xyz"
                        implicitWidth: topCamTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: bgInput
                        border.color: borderCol
                        Text {
                            id: topCamTxt
                            anchors.centerIn: parent
                            text: qsTr("Top")
                            color: textSecondary
                            font.pixelSize: 10
                        }
                        HoverHandler { id: topHover }
                        ToolTip.visible: topHover.hovered
                        ToolTip.text: qsTr("Top-down camera view (ideal for verifying Yaw rotation)")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: plotterView.setCameraTop()
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.viewMode === "xyz"
                        implicitWidth: orbitCamTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: bgInput
                        border.color: borderCol
                        Text {
                            id: orbitCamTxt
                            anchors.centerIn: parent
                            text: qsTr("3D Cam")
                            color: textSecondary
                            font.pixelSize: 10
                        }
                        HoverHandler { id: orbitHover }
                        ToolTip.visible: orbitHover.hovered
                        ToolTip.text: qsTr("Reset 3D camera to default perspective orbit")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: plotterView.resetCamera()
                        }
                    }
                }

                Rectangle { width: 1; height: 14; color: borderCol }

                // Zoom X window & Y Step size controls
                RowLayout {
                    spacing: 3
                    Rectangle {
                        implicitWidth: 20; implicitHeight: 20; radius: Math.min(4, theme.radius)
                        color: bgInput; border.color: borderCol
                        Text { anchors.centerIn: parent; text: "−"; color: textSecondary; font.pixelSize: 12; font.bold: true }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: backend.plotter.zoomX(1.5) }
                    }
                    Text {
                        text: backend.plotter.windowSize + " pts"
                        color: textMuted
                        font.family: "monospace"
                        font.pixelSize: 10
                    }
                    Rectangle {
                        implicitWidth: 20; implicitHeight: 20; radius: Math.min(4, theme.radius)
                        color: bgInput; border.color: borderCol
                        Text { anchors.centerIn: parent; text: "+"; color: textSecondary; font.pixelSize: 12; font.bold: true }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: backend.plotter.zoomX(0.67) }
                    }
                    Rectangle {
                        visible: backend.plotter.viewMode === "waveform" && !backend.plotter.stackedLanes && !backend.plotter.normalizeY
                        implicitWidth: yStepTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: backend.plotter.yStep > 0 ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.16) : bgInput
                        border.color: backend.plotter.yStep > 0 ? theme.accent : borderCol
                        Text {
                            id: yStepTxt
                            anchors.centerIn: parent
                            text: backend.plotter.yStep > 0 ? ("Y step: " + backend.plotter.yStep) : qsTr("Y: Auto")
                            color: backend.plotter.yStep > 0 ? theme.accent : textMuted
                            font.family: "monospace"
                            font.pixelSize: 10
                        }
                        HoverHandler { id: yStepHover }
                        ToolTip.visible: yStepHover.hovered
                        ToolTip.text: qsTr("Click to cycle Y-axis grid step size (or Shift+Scroll on chart)")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: plotPane.cycleYStep()
                        }
                    }
                }

                Item { Layout.fillWidth: true }

                Text {
                    visible: backend.plotter.sampleRateHz > 0.2
                    text: Math.round(backend.plotter.sampleRateHz) + " Hz"
                    color: okColor
                    font.family: "monospace"
                    font.pixelSize: 10
                    font.bold: true
                }

                // Demo signal toggle
                Rectangle {
                    implicitWidth: demoTxt.implicitWidth + 10
                    implicitHeight: 20
                    radius: Math.min(4, theme.radius)
                    color: backend.plotter.demoRunning ? Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.20) : bgInput
                    border.color: backend.plotter.demoRunning ? warnColor : borderCol
                    Text {
                        id: demoTxt
                        anchors.centerIn: parent
                        text: backend.plotter.demoRunning ? qsTr("■ Demo") : qsTr("Demo")
                        color: backend.plotter.demoRunning ? warnColor : textSecondary
                        font.pixelSize: 10
                        font.bold: backend.plotter.demoRunning
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: backend.plotter.toggleDemo()
                    }
                }

                // Pause / Live toggle
                Rectangle {
                    implicitWidth: pauseTxt.implicitWidth + 10
                    implicitHeight: 20
                    radius: Math.min(4, theme.radius)
                    color: backend.plotter.paused ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.20) : bgInput
                    border.color: backend.plotter.paused ? theme.accent : borderCol
                    Text {
                        id: pauseTxt
                        anchors.centerIn: parent
                        text: backend.plotter.paused ? qsTr("▶ Live") : qsTr("❚❚ Pause")
                        color: backend.plotter.paused ? theme.accent : textSecondary
                        font.pixelSize: 10
                        font.bold: backend.plotter.paused
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: backend.plotter.paused = !backend.plotter.paused
                    }
                }

                // Export CSV
                Rectangle {
                    visible: backend.plotter.channelCount > 0
                    implicitWidth: csvTxt.implicitWidth + 10
                    implicitHeight: 20
                    radius: Math.min(4, theme.radius)
                    color: bgInput
                    border.color: borderCol
                    Text {
                        id: csvTxt
                        anchors.centerIn: parent
                        text: qsTr("CSV")
                        color: textSecondary
                        font.pixelSize: 10
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: backend.exportPlotCsv()
                    }
                }

                // Clear
                Rectangle {
                    visible: backend.plotter.channelCount > 0
                    implicitWidth: clrPlotTxt.implicitWidth + 10
                    implicitHeight: 20
                    radius: Math.min(4, theme.radius)
                    color: bgInput
                    border.color: borderCol
                    Text {
                        id: clrPlotTxt
                        anchors.centerIn: parent
                        text: qsTr("Clear")
                        color: textSecondary
                        font.pixelSize: 10
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: backend.plotter.clear()
                    }
                }
                }
            }
        }

        // Universal 3D Axis Calibration & Debug Strip
        Rectangle {
            visible: backend.plotter.viewMode === "xyz" && backend.plotter.xyzBoardMode
            Layout.fillWidth: true
            Layout.preferredHeight: 28
            color: backend.plotter.calibrationStage > 0
                   ? Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.14)
                   : bgChrome
            clip: true
            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                color: backend.plotter.calibrationStage > 0 ? warnColor : borderCol
            }

            Flickable {
                anchors.fill: parent
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                contentWidth: calBarRow.implicitWidth
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                clip: true

                RowLayout {
                    id: calBarRow
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6

                    // Start / Active Calibration button
                    Rectangle {
                        implicitWidth: calStartTxt.implicitWidth + 12
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: backend.plotter.calibrationStage > 0
                               ? Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.28)
                               : (backend.plotter.hasCustomCalibration
                                  ? Qt.rgba(okColor.r, okColor.g, okColor.b, 0.18)
                                  : Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.18))
                        border.color: backend.plotter.calibrationStage > 0
                                      ? warnColor
                                      : (backend.plotter.hasCustomCalibration ? okColor : theme.accent)
                        Text {
                            id: calStartTxt
                            anchors.centerIn: parent
                            text: backend.plotter.calibrationStage > 0
                                  ? qsTr("Calibrating %1/2").arg(backend.plotter.calibrationStage)
                                  : (backend.plotter.hasCustomCalibration ? qsTr("Recalibrate") : qsTr("Calibrate 3D"))
                            color: backend.plotter.calibrationStage > 0
                                   ? warnColor
                                   : (backend.plotter.hasCustomCalibration ? okColor : theme.accent)
                            font.pixelSize: 10
                            font.bold: true
                        }
                        HoverHandler { id: calStartHover }
                        ToolTip.visible: calStartHover.hovered
                        ToolTip.text: qsTr("Universal 2-gesture calibration (Hold Level -> Tilt Front Up) for any IMU orientation")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.plotter.startCalibration()
                        }
                    }

                    // Active calibration prompt + Capture / Cancel controls
                    Text {
                        visible: backend.plotter.calibrationStage > 0
                        text: backend.plotter.calibrationHint
                        color: textPrimary
                        font.pixelSize: 10
                        font.bold: true
                    }
                    Rectangle {
                        visible: backend.plotter.calibrationStage > 0
                        implicitWidth: capBtnTxt.implicitWidth + 12
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: theme.accent
                        Text {
                            id: capBtnTxt
                            anchors.centerIn: parent
                            text: backend.plotter.calibrationStage === 1 ? qsTr("Capture Level") : qsTr("Capture Tilt")
                            color: "#0b0e14"
                            font.pixelSize: 10
                            font.bold: true
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.plotter.captureCalibrationStep()
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.calibrationStage > 0
                        implicitWidth: cancelCalTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: bgInput
                        border.color: borderCol
                        Text {
                            id: cancelCalTxt
                            anchors.centerIn: parent
                            text: qsTr("Cancel")
                            color: textSecondary
                            font.pixelSize: 10
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.plotter.cancelCalibration()
                        }
                    }

                    // Raw vs Calibrated toggle + detected mapping readout
                    Rectangle {
                        visible: backend.plotter.calibrationStage === 0 && (backend.plotter.hasCustomCalibration || backend.plotter.invertRoll || backend.plotter.invertPitch || backend.plotter.invertYaw)
                        implicitWidth: rawToggleTxt.implicitWidth + 10
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: backend.plotter.showRawOrientation
                               ? Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.22)
                               : Qt.rgba(okColor.r, okColor.g, okColor.b, 0.16)
                        border.color: backend.plotter.showRawOrientation ? warnColor : okColor
                        Text {
                            id: rawToggleTxt
                            anchors.centerIn: parent
                            text: backend.plotter.showRawOrientation
                                  ? qsTr("Raw (Bypass)")
                                  : (backend.plotter.calMappingSummary.length > 0
                                     ? ("Cal: " + backend.plotter.calMappingSummary)
                                     : qsTr("Calibrated"))
                            color: backend.plotter.showRawOrientation ? warnColor : okColor
                            font.family: "monospace"
                            font.pixelSize: 10
                        }
                        HoverHandler { id: rawToggleHover }
                        ToolTip.visible: rawToggleHover.hovered
                        ToolTip.text: qsTr("Toggle Raw firmware axes vs Calibrated orientation to debug software axis/sign bugs")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.plotter.showRawOrientation = !backend.plotter.showRawOrientation
                        }
                    }
                    Rectangle {
                        visible: backend.plotter.calibrationStage === 0 && backend.plotter.hasCustomCalibration
                        implicitWidth: 20
                        implicitHeight: 20
                        radius: Math.min(4, theme.radius)
                        color: bgInput
                        border.color: borderCol
                        Text { anchors.centerIn: parent; text: "✕"; color: textMuted; font.pixelSize: 10 }
                        HoverHandler { id: clearCalHover }
                        ToolTip.visible: clearCalHover.hovered
                        ToolTip.text: qsTr("Clear custom 3D calibration")
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.plotter.clearCustomCalibration()
                        }
                    }

                    Rectangle { visible: backend.plotter.calibrationStage === 0; width: 1; height: 14; color: borderCol }

                    // Clickable Roll / Pitch / Yaw Solo + Invert Debug Pills
                    Repeater {
                        model: [
                            { idx: 0, label: "Roll",  color: "#ff5c7c" },
                            { idx: 1, label: "Pitch", color: "#34d399" },
                            { idx: 2, label: "Yaw",   color: "#60a5fa" }
                        ]
                        delegate: Row {
                            visible: backend.plotter.calibrationStage === 0
                            spacing: 2
                            property bool isSolo: backend.plotter.soloAxis === modelData.idx
                            property bool isLockedOut: backend.plotter.soloAxis >= 0 && !isSolo
                            property bool isInv: modelData.idx === 0 ? backend.plotter.invertRoll
                                               : (modelData.idx === 1 ? backend.plotter.invertPitch : backend.plotter.invertYaw)
                            property double degVal: modelData.idx === 0 ? backend.plotter.rollDeg
                                                  : (modelData.idx === 1 ? backend.plotter.pitchDeg : backend.plotter.yawDeg)

                            Rectangle {
                                implicitWidth: axisPillTxt.implicitWidth + 10
                                implicitHeight: 20
                                radius: Math.min(4, theme.radius)
                                color: isSolo ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.22) : bgInput
                                border.color: isSolo ? modelData.color : borderCol
                                opacity: isLockedOut ? 0.45 : 1.0
                                Text {
                                    id: axisPillTxt
                                    anchors.centerIn: parent
                                    text: (isSolo ? "SOLO " : "") + modelData.label + " " + (degVal >= 0 ? "+" : "") + degVal.toFixed(1) + "°"
                                    color: isSolo ? modelData.color : textSecondary
                                    font.family: "monospace"
                                    font.pixelSize: 10
                                    font.bold: isSolo
                                }
                                HoverHandler { id: soloHover }
                                ToolTip.visible: soloHover.hovered
                                ToolTip.text: qsTr("Click to Solo %1 (locks the other 2 axes to 0° so you can verify one axis at a time)").arg(modelData.label)
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: backend.plotter.toggleSoloAxis(modelData.idx)
                                }
                            }
                            Rectangle {
                                implicitWidth: 20
                                implicitHeight: 20
                                radius: Math.min(4, theme.radius)
                                color: isInv ? Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.22) : bgInput
                                border.color: isInv ? warnColor : borderCol
                                Text {
                                    anchors.centerIn: parent
                                    text: isInv ? "−" : "+"
                                    color: isInv ? warnColor : textMuted
                                    font.family: "monospace"
                                    font.pixelSize: 11
                                    font.bold: true
                                }
                                HoverHandler { id: invHover }
                                ToolTip.visible: invHover.hovered
                                ToolTip.text: qsTr("Invert %1 direction (±)").arg(modelData.label)
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (modelData.idx === 0) backend.plotter.invertRoll = !backend.plotter.invertRoll
                                        else if (modelData.idx === 1) backend.plotter.invertPitch = !backend.plotter.invertPitch
                                        else backend.plotter.invertYaw = !backend.plotter.invertYaw
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Native C++ GPU-accelerated Oscilloscope / XY / 3D XYZ Plotter Canvas
        SerialPlotter {
            id: plotterView
            Layout.fillWidth: true
            Layout.fillHeight: true
            engine: backend.plotter
            bgColor: bgInput
            gridColor: borderCol
            textColor: textPrimary
            mutedColor: textMuted
            accentColor: theme.accent
        }

        // Per-Channel Interactive Legend & Live Min/Max/Cur Telemetry Strip
        Rectangle {
            visible: backend.plotter.channelCount > 0
            Layout.fillWidth: true
            Layout.preferredHeight: 30
            color: bgChrome
            clip: true
            Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: borderCol }

            Flickable {
                anchors.fill: parent
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                contentWidth: legendRow.implicitWidth
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                clip: true

                Row {
                    id: legendRow
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6
                    Repeater {
                        model: backend.plotter.channels
                        delegate: Rectangle {
                            height: 20
                            width: chChipRow.implicitWidth + 12
                            radius: Math.min(4, theme.radius)
                            color: modelData.visible ? bgInput : "transparent"
                            border.color: modelData.visible ? modelData.color : borderCol
                            border.width: 1
                            opacity: modelData.visible ? 1.0 : 0.45

                            Row {
                                id: chChipRow
                                anchors.centerIn: parent
                                spacing: 5
                                Rectangle {
                                    width: 7; height: 7; radius: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: modelData.color
                                }
                                Text {
                                    text: modelData.name
                                    color: textPrimary
                                    font.family: "monospace"
                                    font.pixelSize: 10
                                    font.bold: true
                                }
                                Text {
                                    text: modelData.current
                                    color: modelData.color
                                    font.family: "monospace"
                                    font.pixelSize: 10
                                    font.bold: true
                                }
                                Text {
                                    text: "(" + modelData.min + ".." + modelData.max + ")"
                                    color: textMuted
                                    font.family: "monospace"
                                    font.pixelSize: 9
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: backend.plotter.toggleChannel(modelData.index)
                            }
                        }
                    }
                }
            }
        }
    }

    function triggerCompletion(manual) {
        if (!backend.projectLoaded || backend.activeFile.endsWith(".sdl") || backend.activeFile.endsWith(".json")) {
            completionItems = []
            return
        }
        var items = backend.requestCompletions(codeArea.text, codeArea.cursorPosition, manual)
        completionItems = items
        completionIndex = 0
    }

    function memColor(pct, busyMode) {
        if (busyMode) return theme.accentForeground
        if (pct < 0) return textMuted
        if (pct >= 90) return errColor
        if (pct >= 75) return warnColor
        return okColor
    }

    function fmtBytes(n) {
        if (n < 0) return "?"
        return n.toString().replace(/\B(?=(\d{3})+(?!\d))/g, ",")
    }

    function memTooltip() {
        if (backend.flashPercent < 0 && backend.ramPercent < 0) {
            return qsTr("No build resource metrics yet. Click Build (Ctrl+Shift+B) or Flash (F5).")
        }
        var lines = []
        if (backend.flashPercent >= 0) {
            var fStr = backend.flashBytes >= 0
                ? (backend.flashMax > 0
                    ? fmtBytes(backend.flashBytes) + " / " + fmtBytes(backend.flashMax) + " bytes (" + backend.flashPercent + "%)"
                    : fmtBytes(backend.flashBytes) + " bytes (" + backend.flashPercent + "%)")
                : (backend.flashPercent + "%")
            lines.push("Flash: " + fStr)
        }
        if (backend.ramPercent >= 0) {
            var rStr = backend.ramBytes >= 0
                ? (backend.ramMax > 0
                    ? fmtBytes(backend.ramBytes) + " / " + fmtBytes(backend.ramMax) + " bytes (" + backend.ramPercent + "%)"
                    : fmtBytes(backend.ramBytes) + " bytes (" + backend.ramPercent + "%)")
                : (backend.ramPercent + "%")
            lines.push("RAM:   " + rStr)
        }
        return lines.join("\n")
    }

    function safetyTag() {
        if (!backend.locked) return qsTr("UNLOCKED")
        if (backend.boardMismatch) return qsTr("MISMATCH")
        return qsTr("LOCKED")
    }

    function safetyColor(busyMode) {
        if (busyMode) return theme.accentForeground
        if (!backend.locked) return warnColor
        if (backend.boardMismatch) return errColor
        if (backend.connected) return okColor
        return errColor
    }

    function safetyDetail() {
        if (!backend.locked) {
            return backend.connected
                ? ((backend.connectedPort.length > 0 ? backend.connectedPort + " · " : "") + "any board")
                : "any board"
        }
        if (backend.boardMismatch) {
            return backend.hardwareId + " ≠ " + backend.detectedHardwareId
        }
        if (backend.connected) {
            return (backend.connectedPort.length > 0 ? backend.connectedPort + " · " : "") + backend.hardwareId
        }
        return backend.hardwareId + " · disconnected"
    }

    function safetyTooltip() {
        if (!backend.locked) {
            return qsTr("Hardware lock disabled (hardware_id = any).\nFlash will target the first detected board.\nClick Lock to bind this project to the connected board.")
        }
        if (backend.boardMismatch) {
            return qsTr("BOARD MISMATCH (Hardware Lock Active)\nExpected ID: %1\nDetected ID: %2\nFlashing will abort until the expected board is connected.")
                .arg(backend.hardwareId).arg(backend.detectedHardwareId)
        }
        if (backend.connected) {
            return qsTr("Locked & Matched (Hardware Lock Active)\nTarget ID: %1\nPort: %2%3")
                .arg(backend.hardwareId)
                .arg(backend.connectedPort)
                .arg(backend.mac.length > 0 ? ("\nMAC: " + backend.mac) : "")
        }
        return qsTr("Locked Target Disconnected\nExpected ID: %1\nPlug in the locked board or click Unlock.")
            .arg(backend.hardwareId)
    }

    function acceptCompletion(idx) {
        if (idx < 0 || idx >= completionItems.length) return
        var item = completionItems[idx]
        var pos = codeArea.cursorPosition
        var start = Math.max(0, pos - item.prefixLen)
        suppressNextCompletion = true
        completionItems = []
        codeArea.remove(start, pos)
        codeArea.insert(start, item.insertText)
        codeArea.cursorPosition = start + item.insertText.length + item.cursorOffset
        codeArea.forceActiveFocus()
        Qt.callLater(function() { suppressNextCompletion = false })
    }

    readonly property color accentCol: theme.accent
    readonly property color bgBase: theme.bgBase
    readonly property color bgChrome: theme.bgChrome
    readonly property color bgSide: theme.bgSide
    readonly property color bgHover: theme.bgHover
    readonly property color bgInput: theme.bgInput
    readonly property color bgSelection: theme.bgSelection
    readonly property color bgSubheader: theme.bgSubheader
    readonly property color borderCol: theme.borderCol
    readonly property color textPrimary: theme.textPrimary
    readonly property color textSecondary: theme.textSecondary
    readonly property color textMuted: theme.textMuted
    readonly property color gutterText: theme.gutterText
    readonly property color okColor: theme.okColor
    readonly property color warnColor: theme.warnColor
    readonly property color errColor: theme.errColor

    function updateCursorCoords() {
        var txt = codeArea.text || ""
        var pos = Math.min(codeArea.cursorPosition, txt.length)
        var line = 1
        var lastNl = -1
        for (var i = 0; i < pos; ++i) {
            if (txt.charCodeAt(i) === 10) {
                line++
                lastNl = i
            }
        }
        cursorLine = line
        cursorCol = pos - lastNl
        if (backend.projectLoaded && !showingLibCard && backend.activeFile.endsWith(".d")) {
            activeSymbolInfo = backend.symbolInfoAt(txt, pos)
        } else {
            activeSymbolInfo = ({})
        }
    }

    function jumpToLineCol(lineNum, colNum) {
        var txt = codeArea.text || ""
        var targetLine = Math.max(1, lineNum)
        var targetCol = Math.max(1, colNum || 1)
        var curLine = 1
        var idx = 0
        while (idx < txt.length && curLine < targetLine) {
            if (txt.charCodeAt(idx) === 10) curLine++
            idx++
        }
        var lineEnd = txt.indexOf("\n", idx)
        if (lineEnd < 0) lineEnd = txt.length
        var finalPos = Math.min(lineEnd, idx + targetCol - 1)
        codeArea.forceActiveFocus()
        codeArea.cursorPosition = finalPos
        errorHighlightLine = targetLine
        Qt.callLater(function() {
            var flick = editorScroll.contentItem
            if (flick) {
                var targetY = Math.max(0, codeArea.cursorRectangle.y - flick.height * 0.35)
                flick.contentY = Math.min(targetY, Math.max(0, flick.contentHeight - flick.height))
            }
        })
    }

    function jumpToLocation(relPath, lineNum, colNum) {
        if (!relPath || relPath.length === 0) return
        backend.closeLibraryCard()
        if (backend.activeFile !== relPath) {
            backend.openFile(relPath)
            Qt.callLater(function() { jumpToLineCol(lineNum, colNum) })
        } else {
            jumpToLineCol(lineNum, colNum)
        }
    }

    function recomputeFindMatches(jumpNearest) {
        var q = findQuery
        var txt = codeArea.text || ""
        if (!q || q.length === 0) {
            findMatches = []
            findMatchIdx = -1
            return
        }
        var lowTxt = txt.toLowerCase()
        var lowQ = q.toLowerCase()
        var matches = []
        var from = 0
        while (from < lowTxt.length) {
            var idx = lowTxt.indexOf(lowQ, from)
            if (idx < 0) break
            matches.push(idx)
            from = idx + Math.max(1, lowQ.length)
            if (matches.length >= 2000) break
        }
        findMatches = matches
        if (matches.length === 0) {
            findMatchIdx = -1
            return
        }
        if (jumpNearest) {
            var curPos = codeArea.cursorPosition
            var pick = 0
            for (var i = 0; i < matches.length; ++i) {
                if (matches[i] >= curPos) { pick = i; break }
            }
            findMatchIdx = pick
            selectFindMatch(pick)
        } else if (findMatchIdx >= matches.length) {
            findMatchIdx = 0
        }
    }

    function selectFindMatch(idx) {
        if (idx < 0 || idx >= findMatches.length) return
        var pos = findMatches[idx]
        codeArea.select(pos, pos + findQuery.length)
        Qt.callLater(function() {
            var flick = editorScroll.contentItem
            if (flick) {
                var targetY = Math.max(0, codeArea.cursorRectangle.y - flick.height * 0.35)
                flick.contentY = Math.min(targetY, Math.max(0, flick.contentHeight - flick.height))
            }
        })
    }

    function findNext(delta) {
        if (findMatches.length === 0) {
            recomputeFindMatches(true)
            return
        }
        findMatchIdx = (findMatchIdx + delta + findMatches.length) % findMatches.length
        selectFindMatch(findMatchIdx)
    }

    function replaceCurrentMatch() {
        if (findMatchIdx < 0 || findMatchIdx >= findMatches.length || findQuery.length === 0) return
        var pos = findMatches[findMatchIdx]
        codeArea.remove(pos, pos + findQuery.length)
        codeArea.insert(pos, replaceQuery)
        codeArea.cursorPosition = pos + replaceQuery.length
        recomputeFindMatches(true)
    }

    function replaceAllMatches() {
        if (findMatches.length === 0 || findQuery.length === 0) return
        var txt = codeArea.text
        var lowTxt = txt.toLowerCase()
        var lowQ = findQuery.toLowerCase()
        var out = ""
        var last = 0
        var idx = lowTxt.indexOf(lowQ, 0)
        while (idx >= 0) {
            out += txt.slice(last, idx) + replaceQuery
            last = idx + findQuery.length
            idx = lowTxt.indexOf(lowQ, last)
        }
        out += txt.slice(last)
        codeArea.text = out
        recomputeFindMatches(false)
    }

    function openFindBar(withReplace) {
        if (!backend.projectLoaded || showingLibCard) return
        showFindBar = true
        showReplaceRow = !!withReplace
        if (codeArea.selectedText.length > 0 && codeArea.selectedText.indexOf("\n") < 0) {
            findQuery = codeArea.selectedText
        }
        recomputeFindMatches(true)
        Qt.callLater(function() {
            findInput.forceActiveFocus()
            findInput.selectAll()
        })
    }

    // Keyboard shortcuts matching VS Code muscle memory
    Shortcut { sequence: "Ctrl+S"; context: Qt.ApplicationShortcut; onActivated: backend.saveActiveFile() }
    Shortcut { sequence: "Ctrl+F"; context: Qt.ApplicationShortcut; onActivated: openFindBar(false) }
    Shortcut { sequence: "Ctrl+H"; context: Qt.ApplicationShortcut; onActivated: openFindBar(true) }
    Shortcut { sequence: "Ctrl+/"; context: Qt.ApplicationShortcut; onActivated: toggleLineComment() }
    Shortcut { sequence: "Ctrl+="; context: Qt.ApplicationShortcut; onActivated: editorFontSize = Math.min(24, editorFontSize + 1) }
    Shortcut { sequence: "Ctrl++"; context: Qt.ApplicationShortcut; onActivated: editorFontSize = Math.min(24, editorFontSize + 1) }
    Shortcut { sequence: "Ctrl+-"; context: Qt.ApplicationShortcut; onActivated: editorFontSize = Math.max(9, editorFontSize - 1) }
    Shortcut { sequence: "Ctrl+0"; context: Qt.ApplicationShortcut; onActivated: editorFontSize = 13 }
    Shortcut {
        sequence: "F1"
        context: Qt.ApplicationShortcut
        onActivated: {
            if (backend.projectLoaded && !showingLibCard) {
                var info = backend.symbolInfoAt(codeArea.text, codeArea.cursorPosition)
                backend.openDocs(info && info.anchor ? info.anchor : "api-reference")
            } else {
                backend.openDocs("")
            }
        }
    }
    Shortcut { sequence: "F12"; context: Qt.ApplicationShortcut; onActivated: jumpToDefinitionAtCursor() }
    Shortcut { sequence: "Ctrl+Shift+P"; context: Qt.ApplicationShortcut; onActivated: { commandPaletteQuery = ""; showCommandPalette = true } }
    Shortcut { sequence: "Ctrl+P"; context: Qt.ApplicationShortcut; onActivated: { commandPaletteQuery = ""; showCommandPalette = true } }
    Shortcut { sequence: "Ctrl+Shift+I"; context: Qt.ApplicationShortcut; onActivated: backend.formatActiveFile() }
    Shortcut { sequence: "Ctrl+W"; context: Qt.ApplicationShortcut; onActivated: if (backend.activeFile.length > 0) backend.closeTab(backend.activeFile) }
    Shortcut { sequence: "Ctrl+Shift+N"; context: Qt.ApplicationShortcut; onActivated: openNewProjectModal() }
    Shortcut { sequence: "Ctrl+Shift+T"; context: Qt.ApplicationShortcut; onActivated: { bottomPanelVisible = true; activeBottomTab = 0; backend.runHostTests() } }
    Shortcut { sequence: "Ctrl+Shift+B"; context: Qt.ApplicationShortcut; onActivated: { bottomPanelVisible = true; activeBottomTab = 0; backend.buildProject() } }
    Shortcut { sequence: "F5"; context: Qt.ApplicationShortcut; onActivated: { bottomPanelVisible = true; activeBottomTab = 0; backend.requestFlash() } }
    Shortcut { sequence: "Ctrl+B"; context: Qt.ApplicationShortcut; onActivated: sideBarVisible = !sideBarVisible }
    Shortcut { sequence: "Ctrl+`"; context: Qt.ApplicationShortcut; onActivated: bottomPanelVisible = !bottomPanelVisible }
    Shortcut { sequence: "Ctrl+K, Ctrl+T"; context: Qt.ApplicationShortcut; onActivated: showThemePicker = !showThemePicker }
    Shortcut { sequence: "Ctrl+Q"; context: Qt.ApplicationShortcut; onActivated: Qt.quit() }
    Shortcut {
        sequence: "Escape"
        context: Qt.ApplicationShortcut
        enabled: showCommandPalette || showProjectPicker || showThemePicker || showFindBar || showNewFileInput || completionItems.length > 0
        onActivated: {
            if (completionItems.length > 0) completionItems = []
            else if (showCommandPalette) showCommandPalette = false
            else if (showFindBar) { showFindBar = false; codeArea.forceActiveFocus() }
            else if (showNewFileInput) showNewFileInput = false
            else if (showThemePicker) showThemePicker = false
            else if (showProjectPicker) showProjectPicker = false
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // ------------------------------------------------------------------
        // 1. TOP COMMAND & HARDWARE BAR (Pro Studio Title Bar)
        // ------------------------------------------------------------------
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 44
            color: bgChrome

            Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: borderCol }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 14
                anchors.rightMargin: 12
                spacing: 10

                // Brand lockup: v10 Dlang silicon chip + PCB traces spelling "uino"
                Row {
                    Layout.alignment: Qt.AlignVCenter
                    spacing: -1

                    Image {
                        width: 30
                        height: 30
                        source: "qrc:/assets/duino-icon.png"
                        fillMode: Image.PreserveAspectFit
                        smooth: true
                        mipmap: true
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Canvas {
                        id: uinoTracesCanvas
                        visible: win.width >= 560
                        width: 72
                        height: 28
                        anchors.verticalCenter: parent.verticalCenter
                        antialiasing: true
                        property color traceCol: textPrimary
                        property color tealCol: "#00B4B8"
                        property color padFill: bgChrome
                        onTraceColChanged: requestPaint()
                        onPadFillChanged: requestPaint()
                        onPaint: {
                            var ctx = getContext("2d")
                            ctx.reset()
                            ctx.clearRect(0, 0, width, height)
                            ctx.lineCap = "round"
                            ctx.lineJoin = "round"

                            // Subtle top PCB feeder trace emerging from chip pin into "i" via dot
                            ctx.strokeStyle = Qt.rgba(0.0, 0.706, 0.722, 0.55)
                            ctx.lineWidth = 1.25
                            ctx.beginPath()
                            ctx.moveTo(0, 8.5)
                            ctx.lineTo(25.5, 8.5)
                            ctx.lineTo(28.5, 5.8)
                            ctx.stroke()

                            // Bottom PCB feeder trace emerging from chip pin into "u"
                            ctx.strokeStyle = traceCol
                            ctx.lineWidth = 2.1

                            // Feeder stub into 'u'
                            ctx.beginPath()
                            ctx.moveTo(0, 12.5)
                            ctx.lineTo(7, 12.5)
                            ctx.lineTo(7, 19.5)
                            ctx.lineTo(9.5, 22)
                            ctx.lineTo(17.5, 22)
                            ctx.lineTo(20, 19.5)
                            ctx.lineTo(20, 12.5)
                            ctx.stroke()

                            // 'i' stem (connects cleanly from 'u' rail via subtle bottom jog)
                            ctx.beginPath()
                            ctx.moveTo(28.5, 12.5)
                            ctx.lineTo(28.5, 22)
                            ctx.stroke()

                            // 'n' with 45-degree PCB chamfer
                            ctx.beginPath()
                            ctx.moveTo(36.5, 22)
                            ctx.lineTo(36.5, 12.5)
                            ctx.lineTo(46.5, 12.5)
                            ctx.lineTo(49, 15)
                            ctx.lineTo(49, 22)
                            ctx.stroke()

                            // 'o' octagonal PCB trace loop
                            ctx.beginPath()
                            ctx.moveTo(58.5, 12.5)
                            ctx.lineTo(65.5, 12.5)
                            ctx.lineTo(68, 15)
                            ctx.lineTo(68, 19.5)
                            ctx.lineTo(65.5, 22)
                            ctx.lineTo(58.5, 22)
                            ctx.lineTo(56, 19.5)
                            ctx.lineTo(56, 15)
                            ctx.closePath()
                            ctx.stroke()

                            // Tiny PCB solder-pad vias at trace endpoints
                            function drawVia(x, y, col, r) {
                                ctx.beginPath()
                                ctx.arc(x, y, r, 0, Math.PI * 2)
                                ctx.fillStyle = col
                                ctx.fill()
                                ctx.beginPath()
                                ctx.arc(x, y, r * 0.42, 0, Math.PI * 2)
                                ctx.fillStyle = padFill
                                ctx.fill()
                            }

                            // Glowing Arduino-teal via pad as the dot of the 'i' (matches chip LED!)
                            ctx.beginPath()
                            ctx.arc(28.5, 5.8, 3.6, 0, Math.PI * 2)
                            ctx.fillStyle = Qt.rgba(0.0, 0.706, 0.722, 0.28)
                            ctx.fill()
                            drawVia(28.5, 5.8, tealCol, 2.2)

                            // Subtle terminal solder pads on 'u' and 'n'
                            drawVia(20, 12.5, traceCol, 1.8)
                            drawVia(49, 22, traceCol, 1.8)
                        }
                    }
                }

                // Active project selector pill
                Rectangle {
                    id: projPill
                    Layout.preferredHeight: 28
                    Layout.maximumWidth: Math.max(110, win.width * 0.34)
                    implicitWidth: Math.min(Layout.maximumWidth, projRow.implicitWidth + 18)
                    radius: 5
                    clip: true
                    color: projMouse.containsMouse ? bgHover : bgInput
                    border.color: projMouse.containsMouse ? textMuted : borderCol
                    border.width: 1

                    RowLayout {
                        id: projRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: 9
                        anchors.rightMargin: 9
                        spacing: 6
                        Text {
                            Layout.fillWidth: true
                            Layout.maximumWidth: implicitWidth
                            text: backend.projectLoaded ? backend.projectName : qsTr("Open Project...")
                            color: textPrimary
                            font.pixelSize: 12
                            font.bold: true
                            elide: Text.ElideRight
                        }
                        Text {
                            Layout.maximumWidth: 150
                            text: backend.projectLoaded ? ("· " + backend.boardName) : ""
                            color: textMuted
                            font.pixelSize: 11
                            elide: Text.ElideRight
                            visible: backend.projectLoaded && win.width >= 760
                        }
                        Text { text: "▾"; color: textMuted; font.pixelSize: 10 }
                    }

                    MouseArea {
                        id: projMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            backend.scanAvailableProjects()
                            showProjectPicker = !showProjectPicker
                        }
                    }
                }

                Rectangle {
                    Layout.preferredHeight: 28
                    implicitWidth: newProjTxt.implicitWidth + 16
                    radius: 5
                    color: newProjHover.hovered ? bgHover : "transparent"
                    border.color: newProjHover.hovered ? borderCol : "transparent"
                    border.width: 1
                    opacity: backend.busy ? 0.45 : 1.0
                    Text {
                        id: newProjTxt
                        anchors.centerIn: parent
                        text: qsTr("+ New")
                        color: newProjHover.hovered ? textPrimary : textSecondary
                        font.pixelSize: 12
                        font.weight: Font.Medium
                    }
                    HoverHandler { id: newProjHover }
                    MouseArea {
                        anchors.fill: parent
                        enabled: !backend.busy
                        cursorShape: Qt.PointingHandCursor
                        onClicked: openNewProjectModal()
                    }
                }

                // Calm, Compact Hardware Safety Pill (bright red reserved strictly for board mismatch!)
                Rectangle {
                    id: safetyBadge
                    Layout.preferredHeight: 28
                    implicitWidth: hwRow.implicitWidth + 14
                    radius: 5
                    color: backend.boardMismatch
                           ? Qt.rgba(errColor.r, errColor.g, errColor.b, 0.13)
                           : (backend.locked && backend.connected
                              ? Qt.rgba(okColor.r, okColor.g, okColor.b, 0.09)
                              : bgInput)
                    border.color: backend.boardMismatch
                                  ? errColor
                                  : (backend.locked && backend.connected
                                     ? Qt.rgba(okColor.r, okColor.g, okColor.b, 0.42)
                                     : borderCol)
                    border.width: 1
                    visible: backend.projectLoaded

                    HoverHandler { id: safetyHover }
                    ToolTip.visible: safetyHover.hovered
                    ToolTip.text: safetyTooltip()
                    ToolTip.delay: 300

                    RowLayout {
                        id: hwRow
                        anchors.centerIn: parent
                        spacing: 6

                        Rectangle {
                            width: 7; height: 7; radius: 4
                            color: backend.boardMismatch ? errColor
                                   : (backend.connected ? okColor
                                      : (backend.locked ? textMuted : warnColor))
                        }

                        RailIcon {
                            width: 13; height: 13
                            iconName: backend.locked ? "lock" : "unlock"
                            iconColor: backend.boardMismatch ? errColor
                                       : (backend.locked && backend.connected ? okColor
                                          : (backend.locked ? textSecondary : warnColor))
                        }

                        Text {
                            text: backend.boardMismatch
                                  ? qsTr("Wrong board (%1)").arg(backend.detectedHardwareId)
                                  : (backend.connected
                                     ? (backend.connectedPort.length > 0 ? backend.connectedPort : backend.hardwareId)
                                     : (backend.locked ? qsTr("Offline") : qsTr("Unlocked · Offline")))
                            color: backend.boardMismatch ? errColor
                                   : (backend.connected ? textPrimary : textSecondary)
                            font.pixelSize: 11
                            font.family: backend.connected ? "monospace" : ""
                            font.weight: backend.boardMismatch ? Font.DemiBold : Font.Normal
                            elide: Text.ElideMiddle
                            Layout.maximumWidth: win.width < 760 ? 110 : 210
                        }

                        Rectangle {
                            visible: backend.locked || backend.connected
                            width: 1; height: 12; color: borderCol
                        }

                        Rectangle {
                            visible: backend.locked || backend.connected
                            implicitWidth: lockActTxt.implicitWidth + 10
                            implicitHeight: 20
                            radius: 3
                            color: lockActHover.hovered ? bgHover : "transparent"
                            opacity: backend.busy ? 0.45 : 1.0
                            Text {
                                id: lockActTxt
                                anchors.centerIn: parent
                                text: backend.locked ? qsTr("Unlock") : qsTr("Lock")
                                color: lockActHover.hovered ? textPrimary : textMuted
                                font.pixelSize: 10
                                font.weight: Font.Medium
                            }
                            HoverHandler { id: lockActHover }
                            MouseArea {
                                anchors.fill: parent
                                enabled: !backend.busy
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (backend.locked) backend.unlockBoard()
                                    else backend.lockBoard(backend.connectedPort)
                                }
                            }
                        }
                    }
                }

                Item { Layout.fillWidth: true }

                // Cancel button when an operation is in progress
                Rectangle {
                    visible: backend.busy
                    Layout.preferredHeight: 28
                    implicitWidth: cancelBtnTxt.implicitWidth + 18
                    radius: 5
                    color: cancelBtnHover.hovered ? Qt.rgba(errColor.r, errColor.g, errColor.b, 0.22) : Qt.rgba(errColor.r, errColor.g, errColor.b, 0.13)
                    border.color: errColor
                    border.width: 1
                    Text {
                        id: cancelBtnTxt
                        anchors.centerIn: parent
                        text: qsTr("✕ Cancel")
                        color: errColor
                        font.pixelSize: 12
                        font.bold: true
                    }
                    HoverHandler { id: cancelBtnHover }
                    ToolTip.visible: cancelBtnHover.hovered
                    ToolTip.text: qsTr("Abort running build / flash operation")
                    ToolTip.delay: 200
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: backend.cancelOperation()
                    }
                }

                // Host Unit Test button (duino test)
                Rectangle {
                    visible: win.width >= 680
                    Layout.preferredHeight: 28
                    implicitWidth: testBtnTxt.implicitWidth + 18
                    radius: 5
                    color: testBtnHover.hovered ? bgHover : bgInput
                    border.color: testBtnHover.hovered ? textMuted : borderCol
                    border.width: 1
                    opacity: (!backend.busy && backend.projectLoaded) ? 1.0 : 0.45
                    Text {
                        id: testBtnTxt
                        anchors.centerIn: parent
                        text: qsTr("Test")
                        color: textPrimary
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                    }
                    HoverHandler { id: testBtnHover }
                    ToolTip.visible: testBtnHover.hovered
                    ToolTip.text: qsTr("Run Dlang unittest blocks & setup/loop smoke test on host (Ctrl+Shift+T)")
                    ToolTip.delay: 300
                    MouseArea {
                        anchors.fill: parent
                        enabled: !backend.busy && backend.projectLoaded
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            bottomPanelVisible = true
                            activeBottomTab = 0
                            backend.runHostTests()
                        }
                    }
                }

                // Unified Crisp Primary Actions: Build & Flash (consistent 5px studio radius)
                Rectangle {
                    Layout.preferredHeight: 28
                    implicitWidth: buildBtnRow.implicitWidth + 20
                    radius: 5
                    color: buildBtnHover.hovered ? bgHover : bgInput
                    border.color: buildBtnHover.hovered ? textMuted : borderCol
                    border.width: 1
                    opacity: (!backend.busy && backend.projectLoaded) ? 1.0 : 0.45

                    RowLayout {
                        id: buildBtnRow
                        anchors.centerIn: parent
                        spacing: 5
                        RailIcon {
                            width: 14; height: 14
                            iconName: "build"
                            iconColor: textPrimary
                        }
                        Text {
                            text: qsTr("Build")
                            color: textPrimary
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                        }
                    }
                    HoverHandler { id: buildBtnHover }
                    ToolTip.visible: buildBtnHover.hovered
                    ToolTip.text: qsTr("Compile firmware (Ctrl+Shift+B)")
                    ToolTip.delay: 350
                    MouseArea {
                        anchors.fill: parent
                        enabled: !backend.busy && backend.projectLoaded
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            bottomPanelVisible = true
                            activeBottomTab = 0
                            backend.buildProject()
                        }
                    }
                }

                Rectangle {
                    Layout.preferredHeight: 28
                    implicitWidth: flashBtnRow.implicitWidth + 22
                    radius: 5
                    color: flashBtnHover.hovered
                           ? Qt.lighter(accentCol, 1.12)
                           : accentCol
                    border.color: Qt.lighter(accentCol, 1.2)
                    border.width: 1
                    opacity: (!backend.busy && backend.projectLoaded) ? 1.0 : 0.45

                    RowLayout {
                        id: flashBtnRow
                        anchors.centerIn: parent
                        spacing: 5
                        RailIcon {
                            width: 14; height: 14
                            iconName: "flash"
                            iconColor: theme.accentForeground
                        }
                        Text {
                            text: qsTr("Flash")
                            color: theme.accentForeground
                            font.pixelSize: 12
                            font.bold: true
                        }
                    }
                    HoverHandler { id: flashBtnHover }
                    ToolTip.visible: flashBtnHover.hovered
                    ToolTip.text: backend.boardMismatch
                                  ? qsTr("Target board mismatch — Flash will abort")
                                  : qsTr("Compile & upload to board (F5)")
                    ToolTip.delay: 250
                    MouseArea {
                        anchors.fill: parent
                        enabled: !backend.busy && backend.projectLoaded
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            bottomPanelVisible = true
                            activeBottomTab = 0
                            backend.requestFlash()
                        }
                    }
                }
            }
        }

        // ------------------------------------------------------------------
        // 2. MAIN WORKSPACE (Activity Bar + Split SideBar + Editor + Panel)
        // ------------------------------------------------------------------
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Far-left Activity Bar (Crisp Vector Icon Rail)
            Rectangle {
                Layout.fillHeight: true
                Layout.preferredWidth: 46
                color: bgChrome

                Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: borderCol }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.topMargin: 8
                    anchors.bottomMargin: 8
                    spacing: 6

                    Repeater {
                        model: [
                            { icon: "files",  label: "Explorer (Ctrl+B)" },
                            { icon: "boards", label: "Connected Boards" },
                            { icon: "libs",   label: "Hardware Libraries" },
                            { icon: "docs",   label: "Documentation" }
                        ]
                        delegate: Item {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 38
                            readonly property bool isActive: sideBarVisible && activeSideTab === index

                            Rectangle {
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                                width: 2
                                height: 22
                                radius: 1
                                color: theme.accent
                                visible: isActive
                            }

                            Rectangle {
                                anchors.centerIn: parent
                                width: 34; height: 34
                                radius: 6
                                color: isActive
                                       ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.14)
                                       : (actHover.hovered ? bgHover : "transparent")

                                RailIcon {
                                    anchors.centerIn: parent
                                    width: 18; height: 18
                                    iconName: modelData.icon
                                    iconColor: isActive ? theme.accent : (actHover.hovered ? textPrimary : textMuted)
                                }
                            }

                            HoverHandler { id: actHover }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (sideBarVisible && activeSideTab === index) {
                                        sideBarVisible = false
                                    } else {
                                        activeSideTab = index
                                        sideBarVisible = true
                                        if (index === 1 && !backend.busy) {
                                            backend.detectBoards(true)
                                        } else if (index === 2) {
                                            ensureLibraryCatalogLoaded()
                                        }
                                    }
                                    if (index !== 2) {
                                        hoveredLibItem = null
                                    }
                                }
                            }
                            ToolTip.visible: actHover.hovered
                            ToolTip.text: modelData.label
                            ToolTip.delay: 300
                        }
                    }

                    Item { Layout.fillHeight: true }

                    // Bottom panel toggle icon
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        Rectangle {
                            anchors.centerIn: parent
                            width: 34; height: 34
                            radius: 6
                            color: panelToggleHover.hovered ? bgHover : "transparent"
                            RailIcon {
                                anchors.centerIn: parent
                                width: 18; height: 18
                                iconName: "panel"
                                iconColor: bottomPanelVisible ? theme.accent : (panelToggleHover.hovered ? textPrimary : textMuted)
                            }
                        }
                        HoverHandler { id: panelToggleHover }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bottomPanelVisible = !bottomPanelVisible
                        }
                        ToolTip.visible: panelToggleHover.hovered
                        ToolTip.text: qsTr("Toggle Bottom Panel (Ctrl+`)")
                        ToolTip.delay: 300
                    }

                    // Theme Settings icon (Ctrl+K Ctrl+T)
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        Rectangle {
                            anchors.centerIn: parent
                            width: 34; height: 34
                            radius: 6
                            color: showThemePicker
                                   ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.14)
                                   : (themeBtnHover.hovered ? bgHover : "transparent")
                            RailIcon {
                                anchors.centerIn: parent
                                width: 18; height: 18
                                iconName: "theme"
                                iconColor: showThemePicker ? theme.accent : (themeBtnHover.hovered ? textPrimary : textMuted)
                            }
                        }
                        HoverHandler { id: themeBtnHover }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: showThemePicker = !showThemePicker
                        }
                        ToolTip.visible: themeBtnHover.hovered
                        ToolTip.text: qsTr("Color Theme: %1 (Ctrl+K Ctrl+T)").arg(theme.currentThemeName)
                        ToolTip.delay: 300
                    }
                }
            }

            // Horizontal SplitView: SideBar | Center Column
            SplitView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                orientation: Qt.Horizontal

                handle: Item {
                    implicitWidth: 7
                    implicitHeight: 7
                    Rectangle {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: (SplitHandle.hovered || SplitHandle.pressed) ? 3 : 1
                        color: (SplitHandle.hovered || SplitHandle.pressed) ? theme.accent : borderCol
                        Behavior on color { ColorAnimation { duration: 100 } }
                        Behavior on width { NumberAnimation { duration: 80 } }
                    }
                }

                // ----------------------------------------------------------
                // 2A. SIDE BAR (Explorer / Boards / Libraries / Docs)
                // ----------------------------------------------------------
                Rectangle {
                    id: sideBar
                    visible: sideBarVisible
                    SplitView.preferredWidth: 245
                    SplitView.minimumWidth: 180
                    SplitView.maximumWidth: 420
                    color: bgSide

                    ColumnLayout {
                        anchors.fill: parent
                        spacing: 0

                        // Side Bar Header
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 34
                            color: bgSide
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left
                                anchors.leftMargin: 12
                                anchors.right: boardsRefreshBtn.visible ? boardsRefreshBtn.left : parent.right
                                anchors.rightMargin: 8
                                text: activeSideTab === 0 ? qsTr("EXPLORER")
                                    : activeSideTab === 1 ? qsTr("CONNECTED BOARDS")
                                    : activeSideTab === 2 ? qsTr("LIBRARIES")
                                    : qsTr("DOCUMENTATION")
                                color: textMuted
                                font.pixelSize: 11
                                font.bold: true
                                font.letterSpacing: 0.8
                                elide: Text.ElideRight
                            }
                            Rectangle {
                                id: boardsRefreshBtn
                                visible: activeSideTab === 1
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.right: parent.right
                                anchors.rightMargin: 8
                                width: 24; height: 24
                                radius: Math.min(4, theme.radius)
                                color: boardsRefHover.hovered ? bgHover : "transparent"
                                opacity: backend.busy ? 0.45 : 1.0
                                Text {
                                    anchors.centerIn: parent
                                    text: "↻"
                                    color: textSecondary
                                    font.pixelSize: 13
                                }
                                HoverHandler { id: boardsRefHover }
                                MouseArea {
                                    anchors.fill: parent
                                    enabled: !backend.busy
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: backend.detectBoards(true)
                                }
                                ToolTip.visible: boardsRefHover.hovered
                                ToolTip.text: qsTr("Quick refresh connected USB ports")
                                ToolTip.delay: 300
                            }
                            Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: borderCol }
                        }

                        // TAB 0: EXPLORER
                        ColumnLayout {
                            visible: activeSideTab === 0
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 0

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 28
                                color: bgSubheader
                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12
                                    anchors.rightMargin: 6
                                    spacing: 4
                                    Text {
                                        Layout.fillWidth: true
                                        text: backend.projectLoaded ? backend.projectName.toUpperCase() : qsTr("NO PROJECT")
                                        color: textPrimary
                                        font.pixelSize: 11
                                        font.bold: true
                                        elide: Text.ElideRight
                                    }
                                    Rectangle {
                                        visible: backend.projectLoaded
                                        width: 22; height: 22; radius: 4
                                        color: newFileBtnHover.hovered ? bgHover : "transparent"
                                        Text {
                                            anchors.centerIn: parent
                                            text: "+"
                                            color: newFileBtnHover.hovered ? textPrimary : textSecondary
                                            font.pixelSize: 14
                                            font.bold: true
                                        }
                                        HoverHandler { id: newFileBtnHover }
                                        ToolTip.visible: newFileBtnHover.hovered
                                        ToolTip.text: qsTr("New file in source/ (e.g. sensors.d)")
                                        ToolTip.delay: 300
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                showNewFileInput = !showNewFileInput
                                                if (showNewFileInput) {
                                                    newFileField.text = ""
                                                    Qt.callLater(function() { newFileField.forceActiveFocus() })
                                                }
                                            }
                                        }
                                    }
                                    Button {
                                        text: "↻"
                                        flat: true
                                        visible: backend.projectLoaded
                                        Layout.preferredWidth: 24
                                        Layout.preferredHeight: 22
                                        topInset: 0; bottomInset: 0; leftInset: 0; rightInset: 0
                                        padding: 0
                                        font.pixelSize: 13
                                        onClicked: backend.refreshProjectFiles(true)
                                        ToolTip.visible: hovered
                                        ToolTip.text: qsTr("Reload project files from disk")
                                        ToolTip.delay: 400
                                    }
                                }
                            }

                            // Inline New File Input inside Explorer
                            Rectangle {
                                visible: showNewFileInput && backend.projectLoaded
                                Layout.fillWidth: true
                                Layout.preferredHeight: 32
                                color: bgInput
                                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: theme.accent }
                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 6
                                    spacing: 4
                                    Text { text: "D"; color: theme.accent; font.pixelSize: 11; font.bold: true }
                                    TextField {
                                        id: newFileField
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        verticalAlignment: TextInput.AlignVCenter
                                        placeholderText: qsTr("sensors.d (Enter)")
                                        color: textPrimary
                                        placeholderTextColor: textMuted
                                        font.family: "monospace"
                                        font.pixelSize: 11
                                        leftPadding: 2; rightPadding: 2; topPadding: 0; bottomPadding: 0
                                        topInset: 0; bottomInset: 0
                                        background: Item {}
                                        onAccepted: {
                                            if (text.trim().length > 0 && backend.createProjectFile(text)) {
                                                showNewFileInput = false
                                                text = ""
                                            }
                                        }
                                        Keys.onEscapePressed: showNewFileInput = false
                                    }
                                }
                            }

                            ScrollView {
                                id: explorerScroll
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                                Column {
                                    width: explorerScroll.availableWidth
                                    spacing: 0

                                    // Primary user project files (sketch.d, duino.sdl, etc.)
                                    Repeater {
                                        model: backend.userProjectFiles
                                        delegate: Rectangle {
                                            width: parent.width
                                            height: 28
                                            color: (!showingLibCard && backend.activeFile === modelData) ? bgSelection : (fileHover.hovered ? bgHover : "transparent")

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 14
                                                anchors.rightMargin: 10
                                                spacing: 8
                                                Text {
                                                    text: modelData.endsWith(".d") ? "D" : "⚙"
                                                    color: modelData.endsWith(".d") ? theme.accent : textMuted
                                                    font.pixelSize: 11
                                                    font.bold: true
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData
                                                    color: (!showingLibCard && backend.activeFile === modelData) ? textPrimary : textSecondary
                                                    font.pixelSize: 12
                                                    elide: Text.ElideMiddle
                                                }
                                            }

                                            HoverHandler { id: fileHover }
                                            MouseArea {
                                                anchors.fill: parent
                                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: function(mouse) {
                                                    if (mouse.button === Qt.RightButton) {
                                                        fileItemMenu.popup(mouse.x, mouse.y)
                                                    } else {
                                                        switchEditorFile(modelData)
                                                    }
                                                }
                                            }
                                            Menu {
                                                id: fileItemMenu
                                                MenuItem {
                                                    text: qsTr("Open File")
                                                    onTriggered: {
                                                        backend.closeLibraryCard()
                                                        backend.openFile(modelData)
                                                    }
                                                }
                                                MenuItem {
                                                    text: qsTr("Delete %1").arg(modelData)
                                                    enabled: modelData !== "duino.sdl" && modelData !== "duino.json" && modelData !== "source/sketch.d"
                                                    onTriggered: backend.deleteProjectFile(modelData)
                                                }
                                            }
                                        }
                                    }

                                    // Collapsible Generated Library Bridge Files section
                                    Rectangle {
                                        visible: backend.libraryBridgeFiles.length > 0
                                        width: parent.width
                                        height: 28
                                        color: libSecHover.hovered ? bgHover : bgSubheader

                                        Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: borderCol }

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 10
                                            spacing: 6
                                            Text {
                                                text: showLibraryFiles ? "▾" : "▸"
                                                color: textMuted
                                                font.pixelSize: 11
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: qsTr("LIBRARIES (%1)").arg(backend.libraryBridgeFiles.length)
                                                color: textMuted
                                                font.pixelSize: 10
                                                font.bold: true
                                                font.letterSpacing: 0.6
                                            }
                                        }

                                        HoverHandler { id: libSecHover }
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: showLibraryFiles = !showLibraryFiles
                                        }
                                    }

                                    Repeater {
                                        model: showLibraryFiles ? backend.libraryBridgeFiles : []
                                        delegate: Rectangle {
                                            width: parent.width
                                            height: 26
                                            color: (!showingLibCard && backend.activeFile === modelData) ? bgSelection : (libFileHover.hovered ? bgHover : "transparent")

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 22
                                                anchors.rightMargin: 10
                                                spacing: 7
                                                Text {
                                                    text: modelData.endsWith(".d") ? "D" : "C++"
                                                    color: modelData.endsWith(".d") ? theme.syntaxType : textMuted
                                                    font.pixelSize: 9
                                                    font.bold: true
                                                    font.family: "monospace"
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData.replace(/^source\//, "")
                                                    color: (!showingLibCard && backend.activeFile === modelData) ? textPrimary : textMuted
                                                    font.pixelSize: 11
                                                    font.family: "monospace"
                                                    elide: Text.ElideMiddle
                                                }
                                            }

                                            HoverHandler { id: libFileHover }
                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    switchEditorFile(modelData)
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Target summary card at bottom of explorer
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 84
                                color: bgInput
                                visible: backend.projectLoaded
                                Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: borderCol }

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 10
                                    spacing: 3
                                    Text { text: qsTr("TARGET HARDWARE"); color: textMuted; font.pixelSize: 10; font.bold: true }
                                    Text { text: backend.boardName; color: textPrimary; font.pixelSize: 11; elide: Text.ElideRight; Layout.fillWidth: true }
                                    Text { text: backend.fqbn; color: textMuted; font.pixelSize: 10; font.family: "monospace"; elide: Text.ElideRight; Layout.fillWidth: true }
                                    Text { text: "ID: " + backend.hardwareId; color: theme.accent; font.pixelSize: 10; font.family: "monospace"; elide: Text.ElideMiddle; Layout.fillWidth: true }
                                }
                            }
                        }

                        // TAB 1: BOARDS
                        ColumnLayout {
                            visible: activeSideTab === 1
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.margins: 10
                            spacing: 8

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 28
                                radius: Math.min(4, theme.radius)
                                color: probeHover.hovered && !backend.busy ? bgHover : bgInput
                                border.color: probeHover.hovered && !backend.busy ? theme.accent : borderCol
                                border.width: 1
                                opacity: backend.busy ? 0.5 : 1.0
                                Text {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 10
                                    text: qsTr("Probe Chips")
                                    color: textPrimary
                                    font.pixelSize: 11
                                    font.bold: true
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    elide: Text.ElideRight
                                }
                                HoverHandler { id: probeHover }
                                MouseArea {
                                    anchors.fill: parent
                                    enabled: !backend.busy
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: backend.detectBoards(false)
                                }
                                ToolTip.visible: probeHover.hovered
                                ToolTip.text: qsTr("Deep silicon probe via esptool / serial (MAC, chip model, MicroPython)")
                                ToolTip.delay: 300
                            }

                            ListView {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                spacing: 8
                                model: backend.detectedBoards

                                delegate: Rectangle {
                                    width: ListView.view.width
                                    height: cardCol.implicitHeight + 16
                                    radius: Math.min(4, theme.radius)
                                    color: bgInput
                                    border.color: borderCol
                                    border.width: 1

                                    ColumnLayout {
                                        id: cardCol
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        anchors.margins: 8
                                        spacing: 3
                                        Text {
                                            text: modelData.chip || modelData.model || "USB Board"
                                            color: textPrimary
                                            font.pixelSize: 12
                                            font.bold: true
                                            elide: Text.ElideRight
                                            Layout.fillWidth: true
                                        }
                                        Text {
                                            text: modelData.port + " · " + (modelData.runtime || "unknown")
                                            color: theme.accent
                                            font.pixelSize: 11
                                            font.family: "monospace"
                                            elide: Text.ElideRight
                                            Layout.fillWidth: true
                                        }
                                        Text {
                                            text: "ID: " + (modelData.hardware_id || modelData.mac || modelData.serial || "n/a")
                                            color: textMuted
                                            font.pixelSize: 10
                                            font.family: "monospace"
                                            elide: Text.ElideMiddle
                                            Layout.fillWidth: true
                                        }
                                    }
                                }
                            }

                            Text {
                                visible: backend.detectedBoards.length === 0
                                Layout.fillWidth: true
                                wrapMode: Text.WordWrap
                                color: textMuted
                                font.pixelSize: 12
                                text: qsTr("No USB boards found.\n\nTip: If using a fresh Pico or native-USB board, unplug it, hold BOOTSEL / BOOT while plugging back in, and click ↻ or Probe Chips (also check your USB cable/port).")
                            }
                        }

                        // TAB 2: VISUAL HARDWARE LIBRARY MANAGER
                        ColumnLayout {
                            visible: activeSideTab === 2
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.margins: 8
                            spacing: 8

                            onVisibleChanged: {
                                if (visible) ensureLibraryCatalogLoaded()
                                else hoveredLibItem = null
                            }

                            // Search input
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4
                                TextField {
                                    id: libSearchInput
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 32
                                    placeholderText: qsTr("Search hardware or library...")
                                    font.pixelSize: 12
                                    text: libSearchQuery
                                    topPadding: 4
                                    bottomPadding: 4
                                    onTextEdited: {
                                        libSearchQuery = text
                                        if (libCategoryFilter === "Installed") {
                                            libCategoryFilter = "All"
                                        }
                                        libSearchDebounce.restart()
                                    }
                                    onAccepted: {
                                        libSearchDebounce.stop()
                                        runLibrarySearch()
                                    }
                                }
                                Button {
                                    visible: libSearchQuery.length > 0
                                    text: "✕"
                                    flat: true
                                    Layout.preferredWidth: 26
                                    Layout.preferredHeight: 30
                                    topInset: 0; bottomInset: 0; leftInset: 0; rightInset: 0
                                    padding: 0
                                    font.pixelSize: 11
                                    onClicked: {
                                        libSearchQuery = ""
                                        libSearchInput.text = ""
                                        runLibrarySearch()
                                    }
                                }
                            }

                            // Category Filter Pills (4 hardware categories + All + Installed)
                            Flow {
                                Layout.fillWidth: true
                                spacing: 5

                                Repeater {
                                    model: [
                                        { id: "All",             label: qsTr("All") },
                                        { id: "Sensors",         label: qsTr("Sensors") },
                                        { id: "Physical Output", label: qsTr("Output") },
                                        { id: "Display",         label: qsTr("Display") },
                                        { id: "Communication",   label: qsTr("Comms") },
                                        { id: "Installed",       label: qsTr("Installed (%1)").arg(backend.installedLibraries.length) }
                                    ]
                                    delegate: Rectangle {
                                        property bool active: libCategoryFilter === modelData.id
                                        height: 22
                                        width: pillTxt.implicitWidth + 14
                                        radius: Math.min(11, theme.radius + 5)
                                        color: active ? theme.accent : (catHover.hovered ? bgHover : bgInput)
                                        border.color: active ? theme.accent : borderCol
                                        border.width: 1

                                        Text {
                                            id: pillTxt
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: active ? theme.accentForeground : textSecondary
                                            font.pixelSize: 10
                                            font.bold: active
                                        }

                                        HoverHandler { id: catHover }
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                libCategoryFilter = modelData.id
                                                hoveredLibItem = null
                                                runLibrarySearch()
                                            }
                                        }
                                    }
                                }
                            }

                            // Status / count strip
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6
                                Text {
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    text: backend.libraryLoading
                                          ? qsTr("Searching catalog...")
                                          : (libCategoryFilter === "Installed"
                                             ? qsTr("%1 installed in project").arg(backend.installedLibraries.length)
                                             : (showModulePhotos
                                                ? qsTr("%1 libraries · hover for photo").arg(backend.libraryResults.length)
                                                : qsTr("%1 libraries").arg(backend.libraryResults.length)))
                                    color: textMuted
                                    font.pixelSize: 10
                                }
                                Button {
                                    text: "↻"
                                    flat: true
                                    Layout.preferredWidth: 22
                                    Layout.preferredHeight: 20
                                    topInset: 0; bottomInset: 0; leftInset: 0; rightInset: 0
                                    padding: 0
                                    font.pixelSize: 12
                                    onClicked: runLibrarySearch()
                                    ToolTip.visible: hovered
                                    ToolTip.text: qsTr("Refresh library list")
                                    ToolTip.delay: 350
                                }
                            }

                            // Compact Library Rows with Mouseover Photo Preview & Quick [+]
                            ListView {
                                id: libListView
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                spacing: 4
                                model: libCategoryFilter === "Installed" ? backend.installedLibraries : backend.libraryResults

                                onMovingChanged: {
                                    if (moving) hoveredLibItem = null
                                }

                                delegate: Rectangle {
                                    id: libRow
                                    property bool isCardOpen: showingLibCard && (
                                        backend.selectedLibraryCard.slug === modelData.slug ||
                                        backend.selectedLibraryCard.name === modelData.name
                                    )
                                    property bool isInstalled: modelData.installed === true || libCategoryFilter === "Installed"

                                    width: ListView.view.width
                                    height: 48
                                    radius: Math.min(4, theme.radius)
                                    color: isCardOpen ? bgSelection : (rowHover.hovered ? bgHover : bgInput)
                                    border.color: isCardOpen ? theme.accent : borderCol
                                    border.width: 1

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: 8
                                        anchors.rightMargin: 6
                                        spacing: 6

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 2

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 4
                                                Text {
                                                    visible: modelData.curated === true
                                                    text: "★"
                                                    color: theme.accent
                                                    font.pixelSize: 10
                                                }
                                                Rectangle {
                                                    visible: modelData.curated === false
                                                    width: 14; height: 14; radius: 7
                                                    color: Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.18)
                                                    border.color: Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.65)
                                                    border.width: 1
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "i"
                                                        color: warnColor
                                                        font.pixelSize: 9
                                                        font.bold: true
                                                    }
                                                    HoverHandler { id: rowGenWarnHover }
                                                    ToolTip.visible: rowGenWarnHover.hovered
                                                    ToolTip.text: autoGenLibWarning
                                                    ToolTip.delay: 150
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData.clean_name || modelData.name || ""
                                                    color: textPrimary
                                                    font.pixelSize: 11
                                                    font.bold: true
                                                    elide: Text.ElideRight
                                                }
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                text: (modelData.protocol || "Arduino C++") + " · " + (modelData.voltage || "Verify 3.3V/5V")
                                                color: textMuted
                                                font.pixelSize: 10
                                                font.family: "monospace"
                                                elide: Text.ElideRight
                                            }
                                        }

                                        // Quick [+] Add or [✓] Installed/Remove button
                                        Rectangle {
                                            id: quickBtn
                                            width: 24
                                            height: 24
                                            radius: Math.min(4, theme.radius)
                                            color: isInstalled
                                                   ? (quickHover.hovered ? Qt.rgba(errColor.r, errColor.g, errColor.b, 0.22) : Qt.rgba(okColor.r, okColor.g, okColor.b, 0.16))
                                                   : (quickHover.hovered ? theme.accent : bgChrome)
                                            border.color: isInstalled
                                                   ? (quickHover.hovered ? errColor : okColor)
                                                   : (quickHover.hovered ? theme.accent : borderCol)
                                            border.width: 1
                                            opacity: (!backend.projectLoaded || backend.busy) ? 0.45 : 1.0

                                            Text {
                                                anchors.centerIn: parent
                                                text: isInstalled ? (quickHover.hovered ? "✕" : "✓") : "+"
                                                color: isInstalled
                                                       ? (quickHover.hovered ? errColor : okColor)
                                                       : (quickHover.hovered ? theme.accentForeground : textPrimary)
                                                font.pixelSize: 12
                                                font.bold: true
                                            }

                                            HoverHandler { id: quickHover }
                                            MouseArea {
                                                anchors.fill: parent
                                                enabled: backend.projectLoaded && !backend.busy
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    hoveredLibItem = null
                                                    var key = modelData.slug || modelData.name
                                                    if (isInstalled) backend.removeLibrary(key)
                                                    else backend.addLibrary(key, false, false)
                                                }
                                            }
                                            ToolTip.visible: quickHover.hovered
                                            ToolTip.text: !backend.projectLoaded
                                                          ? qsTr("Open a project first to manage libraries")
                                                          : (isInstalled ? qsTr("Remove from project") : qsTr("Add to project"))
                                            ToolTip.delay: 300
                                        }
                                    }

                                    HoverHandler {
                                        id: rowHover
                                        onHoveredChanged: {
                                            if (hovered) {
                                                hoveredLibItem = modelData
                                                var pt = libRow.mapToItem(win.contentItem, 0, 0)
                                                hoveredLibY = pt.y
                                            } else if (hoveredLibItem === modelData) {
                                                hoveredLibItem = null
                                            }
                                        }
                                    }

                                    MouseArea {
                                        anchors.left: parent.left
                                        anchors.top: parent.top
                                        anchors.bottom: parent.bottom
                                        anchors.right: parent.right
                                        anchors.rightMargin: 34
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            hoveredLibItem = null
                                            backend.openLibraryCard(modelData.slug || modelData.name)
                                        }
                                    }
                                }
                            }

                            Text {
                                visible: !backend.libraryLoading && libListView.count === 0
                                Layout.fillWidth: true
                                wrapMode: Text.WordWrap
                                color: textMuted
                                font.pixelSize: 11
                                text: libCategoryFilter === "Installed"
                                      ? qsTr("No libraries added to this project yet. Switch to 'All' to browse curated hardware modules.")
                                      : qsTr("No matching libraries found.")
                            }
                        }

                        // TAB 3: DOCS & LEARNING HUB LAUNCHER
                        ColumnLayout {
                            visible: activeSideTab === 3
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.margins: 10
                            spacing: 8

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 32
                                radius: 5
                                color: openDocsHover.hovered ? Qt.lighter(accentCol, 1.12) : accentCol
                                border.color: Qt.lighter(accentCol, 1.2)
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: qsTr("Open HTML Docs Hub (F1)")
                                    color: theme.accentForeground
                                    font.pixelSize: 11
                                    font.bold: true
                                    elide: Text.ElideRight
                                }
                                HoverHandler { id: openDocsHover }
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: backend.openDocs("")
                                }
                                ToolTip.visible: openDocsHover.hovered
                                ToolTip.text: qsTr("Open offline searchable HTML documentation & microcontroller guide (or press F1 on any symbol in editor)")
                                ToolTip.delay: 250
                            }

                            Text {
                                Layout.fillWidth: true
                                text: qsTr("QUICK JUMP GUIDES")
                                color: textMuted
                                font.pixelSize: 10
                                font.bold: true
                                font.letterSpacing: 0.7
                            }

                            Repeater {
                                model: [
                                    { anchor: "safety-voltage-power", title: "⚡ Voltage & Power Safety", sub: "3.3V vs 5V · External Power · Common GND", warn: true },
                                    { anchor: "fundamentals-pins",    title: "Pin Types & PWM Waveforms", sub: "GPIO · Pull-Up · ADC · PWM · Interrupts", warn: false },
                                    { anchor: "fundamentals-protocols",title: "Protocols (I2C / SPI / UART)", sub: "i2c.begin.scan · scope(exit) · ESP-NOW", warn: false },
                                    { anchor: "lesson-0",             title: "Step-by-Step Tutorial", sub: "Lessons 0–7 + Beginner Gotchas", warn: false },
                                    { anchor: "dlang-showcase",       title: "Dlang (-betterC) Reference", sub: "UFCS · CTFE · .tupleof · static assert", warn: false },
                                    { anchor: "api-reference",        title: "UFCS Runtime Dictionary", sub: "All Pin, PWM, ADC, I2C, SPI & Wi-Fi APIs", warn: false }
                                ]
                                delegate: Rectangle {
                                    Layout.fillWidth: true
                                    height: docJumpCol.implicitHeight + 12
                                    radius: Math.min(4, theme.radius)
                                    color: docJumpHover.hovered ? bgHover : bgInput
                                    border.color: modelData.warn
                                                  ? Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.55)
                                                  : (docJumpHover.hovered ? theme.accent : borderCol)
                                    border.width: 1

                                    ColumnLayout {
                                        id: docJumpCol
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        anchors.margins: 6
                                        spacing: 2
                                        Text {
                                            Layout.fillWidth: true
                                            text: modelData.title
                                            color: modelData.warn ? warnColor : textPrimary
                                            font.pixelSize: 11
                                            font.bold: true
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: modelData.sub
                                            color: textMuted
                                            font.pixelSize: 10
                                            elide: Text.ElideRight
                                        }
                                    }
                                    HoverHandler { id: docJumpHover }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: backend.openDocs(modelData.anchor)
                                    }
                                }
                            }

                            Item { Layout.fillHeight: true }
                        }
                    }
                }

                // ----------------------------------------------------------
                // 2B. CENTER VERTICAL SPLIT: EDITOR + BOTTOM PANEL
                // ----------------------------------------------------------
                SplitView {
                    SplitView.fillWidth: true
                    SplitView.fillHeight: true
                    orientation: Qt.Vertical

                    handle: Item {
                        implicitWidth: 7
                        implicitHeight: 7
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.right: parent.right
                            height: (SplitHandle.hovered || SplitHandle.pressed) ? 3 : 1
                            color: (SplitHandle.hovered || SplitHandle.pressed) ? theme.accent : borderCol
                            Behavior on color { ColorAnimation { duration: 100 } }
                            Behavior on height { NumberAnimation { duration: 80 } }
                        }
                    }

                    // EDITOR AREA
                    Rectangle {
                        SplitView.fillWidth: true
                        SplitView.fillHeight: true
                        SplitView.minimumHeight: 180
                        color: bgBase

                        ColumnLayout {
                            anchors.fill: parent
                            spacing: 0

                            // Editor Tab Bar
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 34
                                color: bgChrome
                                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: borderCol }

                                RowLayout {
                                    anchors.fill: parent
                                    spacing: 0

                                    // Multi-File Open Tabs Strip
                                    Flickable {
                                        id: tabsFlick
                                        Layout.fillHeight: true
                                        Layout.fillWidth: true
                                        contentWidth: openTabsRow.implicitWidth
                                        contentHeight: height
                                        flickableDirection: Flickable.HorizontalFlick
                                        boundsBehavior: Flickable.StopAtBounds
                                        clip: true

                                        Row {
                                            id: openTabsRow
                                            height: parent.height
                                            spacing: 0

                                            Repeater {
                                                model: backend.openFiles
                                                delegate: Rectangle {
                                                    readonly property bool isActiveTab: !showingLibCard && backend.activeFile === modelData
                                                    height: parent.height
                                                    width: Math.min(220, Math.max(96, tabItemRow.implicitWidth + 20))
                                                    clip: true
                                                    color: isActiveTab ? bgBase : (tabItemHover.hovered ? bgHover : bgChrome)

                                                    Rectangle { anchors.top: parent.top; width: parent.width; height: 2; color: theme.accent; visible: isActiveTab }
                                                    Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: borderCol }
                                                    // Hide header bottom border under active tab so it merges seamlessly into the code canvas
                                                    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: bgBase; visible: isActiveTab; z: 3 }

                                                    RowLayout {
                                                        id: tabItemRow
                                                        anchors.left: parent.left
                                                        anchors.right: parent.right
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        anchors.leftMargin: 10
                                                        anchors.rightMargin: 8
                                                        spacing: 6
                                                        Text {
                                                            text: modelData.endsWith(".d") ? "D" : "⚙"
                                                            color: modelData.endsWith(".d") ? theme.accent : textMuted
                                                            font.pixelSize: 10
                                                            font.bold: true
                                                        }
                                                        Text {
                                                            Layout.fillWidth: true
                                                            text: modelData
                                                            color: isActiveTab ? textPrimary : textMuted
                                                            font.pixelSize: 12
                                                            font.family: "monospace"
                                                            elide: Text.ElideMiddle
                                                        }
                                                        Text {
                                                            text: "●"
                                                            color: theme.accent
                                                            font.pixelSize: 9
                                                            visible: (isActiveTab && backend.editorDirty) || backend.isFileDirty(modelData)
                                                        }
                                                        Rectangle {
                                                            width: 16; height: 16; radius: 3
                                                            visible: isActiveTab || tabItemHover.hovered
                                                            color: closeTabHover.hovered ? bgHover : "transparent"
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: "✕"
                                                                color: closeTabHover.hovered ? textPrimary : textMuted
                                                                font.pixelSize: 9
                                                            }
                                                            HoverHandler { id: closeTabHover }
                                                            MouseArea {
                                                                anchors.fill: parent
                                                                cursorShape: Qt.PointingHandCursor
                                                                onClicked: backend.closeTab(modelData)
                                                            }
                                                        }
                                                    }

                                                    HoverHandler { id: tabItemHover }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        anchors.rightMargin: 22
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: {
                                                            switchEditorFile(modelData)
                                                        }
                                                    }
                                                }
                                            }

                                            // Hardware Library Card Tab
                                            Rectangle {
                                                height: parent.height
                                                width: Math.min(Math.max(150, tabsFlick.width), Math.min(300, libTabRow.implicitWidth + 20))
                                                clip: true
                                                color: bgBase
                                                visible: showingLibCard

                                                Rectangle { anchors.top: parent.top; width: parent.width; height: 2; color: theme.accent }
                                                Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: borderCol }
                                                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: bgBase; z: 3 }

                                                RowLayout {
                                                    id: libTabRow
                                                    anchors.left: parent.left
                                                    anchors.right: parent.right
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    anchors.leftMargin: 10
                                                    anchors.rightMargin: 8
                                                    spacing: 6
                                                    Text {
                                                        text: "★"
                                                        color: theme.accent
                                                        font.pixelSize: 11
                                                        visible: backend.selectedLibraryCard.curated === true
                                                    }
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: backend.selectedLibraryCard.clean_name || backend.selectedLibraryCard.name || qsTr("Hardware Card")
                                                        color: textPrimary
                                                        font.pixelSize: 12
                                                        font.bold: true
                                                        elide: Text.ElideRight
                                                    }
                                                    Rectangle {
                                                        width: 18; height: 18; radius: 3
                                                        color: closeCardHover.hovered ? bgHover : "transparent"
                                                        Text {
                                                            anchors.centerIn: parent
                                                            text: "✕"
                                                            color: textMuted
                                                            font.pixelSize: 10
                                                        }
                                                        HoverHandler { id: closeCardHover }
                                                        MouseArea {
                                                            anchors.fill: parent
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: backend.closeLibraryCard()
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    Button {
                                        id: outlineBtn
                                        text: qsTr("Outline ▾")
                                        flat: true
                                        visible: !showingLibCard && backend.projectLoaded && backend.activeFile.endsWith(".d") && win.width >= 780
                                        font.pixelSize: 11
                                        leftPadding: 8; rightPadding: 8
                                        Layout.preferredHeight: 28
                                        ToolTip.visible: hovered
                                        ToolTip.text: qsTr("Jump to symbol in file (or press F12 on any symbol to Go to Definition)")
                                        ToolTip.delay: 300
                                        onClicked: {
                                            outlineItems = backend.documentOutline(codeArea.text)
                                            outlineMenu.popup(0, outlineBtn.height)
                                        }
                                        Menu {
                                            id: outlineMenu
                                            Repeater {
                                                model: outlineItems
                                                MenuItem {
                                                    text: "[" + modelData.kind + "] " + modelData.name + "  (Ln " + modelData.line + ")"
                                                    onTriggered: jumpToLineCol(modelData.line, 1)
                                                }
                                            }
                                        }
                                    }

                                    Button {
                                        text: qsTr("Fmt")
                                        flat: true
                                        visible: !showingLibCard && backend.projectLoaded && backend.activeFile.endsWith(".d") && win.width >= 840
                                        enabled: !backend.busy
                                        font.pixelSize: 11
                                        leftPadding: 8; rightPadding: 8
                                        Layout.preferredHeight: 28
                                        ToolTip.visible: hovered
                                        ToolTip.text: qsTr("Format Dlang source file (Ctrl+Shift+I / duino fmt)")
                                        ToolTip.delay: 300
                                        onClicked: backend.formatActiveFile()
                                    }

                                    Button {
                                        text: qsTr("Size")
                                        flat: true
                                        visible: !showingLibCard && backend.projectLoaded && win.width >= 820
                                        enabled: !backend.busy
                                        font.pixelSize: 11
                                        leftPadding: 8; rightPadding: 8
                                        Layout.preferredHeight: 28
                                        ToolTip.visible: hovered
                                        ToolTip.text: qsTr("Run ELF symbol Flash/RAM size breakdown (duino size)")
                                        ToolTip.delay: 300
                                        onClicked: {
                                            bottomPanelVisible = true
                                            activeBottomTab = 0
                                            backend.runSizeAnalysis()
                                        }
                                    }

                                    Button {
                                        text: qsTr("ASM/C")
                                        flat: true
                                        visible: !showingLibCard && backend.projectLoaded && win.width >= 760
                                        font.pixelSize: 11
                                        leftPadding: 8; rightPadding: 8
                                        Layout.preferredHeight: 28
                                        ToolTip.visible: hovered
                                        ToolTip.text: backend.hasGeneratedCode
                                                      ? qsTr("Inspect zero-overhead assembly / C99 generated by Dlang (-betterC)")
                                                      : qsTr("Build project first (Ctrl+Shift+B) to inspect generated assembly / C99")
                                        ToolTip.delay: 300
                                        onClicked: backend.openGeneratedCode()
                                    }

                                    Button {
                                        text: qsTr("Find")
                                        flat: true
                                        visible: !showingLibCard && backend.activeFile.length > 0 && win.width >= 600
                                        font.pixelSize: 11
                                        leftPadding: 8; rightPadding: 8
                                        Layout.preferredHeight: 28
                                        onClicked: openFindBar(false)
                                    }

                                    Button {
                                        text: qsTr("Reload")
                                        flat: true
                                        visible: !showingLibCard && win.width >= 700
                                        enabled: backend.projectLoaded && backend.activeFile.length > 0
                                        font.pixelSize: 11
                                        leftPadding: 8; rightPadding: 8
                                        Layout.preferredHeight: 28
                                        onClicked: backend.reloadActiveFile(true)
                                    }

                                    Button {
                                        text: qsTr("Save")
                                        flat: true
                                        visible: !showingLibCard
                                        enabled: backend.editorDirty
                                        font.pixelSize: 11
                                        leftPadding: 8; rightPadding: 8
                                        Layout.preferredHeight: 28
                                        onClicked: backend.saveActiveFile()
                                    }

                                    Button {
                                        text: win.width < 860 ? qsTr("Ext.") : qsTr("Open in Editor")
                                        flat: true
                                        visible: !showingLibCard
                                        enabled: backend.projectLoaded
                                        font.pixelSize: 11
                                        leftPadding: 8; rightPadding: 8
                                        Layout.preferredHeight: 28
                                        Layout.rightMargin: 6
                                        ToolTip.visible: hovered
                                        ToolTip.text: qsTr("Open project in external editor")
                                        ToolTip.delay: 300
                                        onClicked: backend.openInExternalEditor()
                                    }
                                }
                            }

                            // Empty State when no project is open
                            Item {
                                visible: !backend.projectLoaded && !showingLibCard
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true

                                ColumnLayout {
                                    anchors.centerIn: parent
                                    spacing: 12
                                    width: Math.min(400, Math.max(180, parent.width - 36))

                                    Text {
                                        Layout.fillWidth: true
                                        horizontalAlignment: Text.AlignHCenter
                                        wrapMode: Text.WordWrap
                                        text: qsTr("No Active Duino Project")
                                        color: textPrimary
                                        font.pixelSize: 18
                                        font.bold: true
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        horizontalAlignment: Text.AlignHCenter
                                        wrapMode: Text.WordWrap
                                        color: textMuted
                                        font.pixelSize: 13
                                        text: qsTr("Create a new microcontroller project, open an existing folder, or run 'duino init' in a terminal.")
                                    }
                                    Flow {
                                        Layout.alignment: Qt.AlignHCenter
                                        Layout.topMargin: 4
                                        spacing: 8

                                        Rectangle {
                                            width: empNewTxt.implicitWidth + 24
                                            height: 32
                                            radius: 5
                                            color: empNewHover.hovered ? Qt.lighter(accentCol, 1.12) : accentCol
                                            border.color: Qt.lighter(accentCol, 1.2)
                                            border.width: 1
                                            Text {
                                                id: empNewTxt
                                                anchors.centerIn: parent
                                                text: qsTr("+ New Project")
                                                color: theme.accentForeground
                                                font.pixelSize: 12
                                                font.bold: true
                                            }
                                            HoverHandler { id: empNewHover }
                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: openNewProjectModal()
                                            }
                                        }

                                        Rectangle {
                                            width: empOpenTxt.implicitWidth + 22
                                            height: 32
                                            radius: 5
                                            color: empOpenHover.hovered ? bgHover : bgInput
                                            border.color: empOpenHover.hovered ? textMuted : borderCol
                                            border.width: 1
                                            Text {
                                                id: empOpenTxt
                                                anchors.centerIn: parent
                                                text: qsTr("Open Project")
                                                color: textPrimary
                                                font.pixelSize: 12
                                                font.weight: Font.Medium
                                            }
                                            HoverHandler { id: empOpenHover }
                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    backend.scanAvailableProjects()
                                                    showProjectPicker = true
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Visual Hardware Library Card View
                            ScrollView {
                                id: hardwareCardScroll
                                visible: showingLibCard
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                                contentWidth: availableWidth
                                contentHeight: hwCardCol.implicitHeight

                                Column {
                                    id: hwCardCol
                                    width: hardwareCardScroll.availableWidth
                                    topPadding: 16
                                    bottomPadding: 24
                                    leftPadding: 16
                                    rightPadding: 16
                                    spacing: 16

                                    readonly property real cardInnerWidth: Math.max(160, width - leftPadding - rightPadding)

                                    // Hero Hardware Card Header
                                    Rectangle {
                                        width: hwCardCol.cardInnerWidth
                                        height: heroRow.implicitHeight + 28
                                        radius: Math.min(8, theme.radius + 2)
                                        color: bgSide
                                        border.color: borderCol
                                        border.width: 1
                                        clip: true

                                        RowLayout {
                                            id: heroRow
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.top: parent.top
                                            anchors.margins: 14
                                            spacing: 18

                                            // Framed real hardware module photo (disabled while reworking media/docs flow)
                                            Rectangle {
                                                visible: showModulePhotos
                                                Layout.preferredWidth: 232
                                                Layout.preferredHeight: 174
                                                Layout.alignment: Qt.AlignTop
                                                radius: Math.min(6, theme.radius + 1)
                                                color: bgInput
                                                border.color: borderCol
                                                border.width: 1
                                                clip: true

                                                Image {
                                                    anchors.fill: parent
                                                    anchors.margins: 1
                                                    source: backend.selectedLibraryCard.image || "qrc:/assets/modules/generic.jpg"
                                                    fillMode: Image.PreserveAspectCrop
                                                    smooth: true
                                                    asynchronous: true
                                                }
                                            }

                                            // Specs & Actions column
                                            ColumnLayout {
                                                Layout.fillWidth: true
                                                Layout.preferredWidth: 0
                                                Layout.alignment: Qt.AlignTop
                                                spacing: 8

                                                // Category + Curated + Installed pills
                                                Flow {
                                                    Layout.fillWidth: true
                                                    spacing: 6

                                                    Rectangle {
                                                        height: 20
                                                        width: Math.min(parent.width, catBadgeTxt.implicitWidth + 12)
                                                        radius: 10
                                                        color: bgInput
                                                        border.color: borderCol
                                                        clip: true
                                                        Text {
                                                            id: catBadgeTxt
                                                            anchors.left: parent.left
                                                            anchors.right: parent.right
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            anchors.leftMargin: 6
                                                            anchors.rightMargin: 6
                                                            horizontalAlignment: Text.AlignHCenter
                                                            elide: Text.ElideRight
                                                            text: backend.selectedLibraryCard.category || "Library"
                                                            color: textSecondary
                                                            font.pixelSize: 10
                                                            font.bold: true
                                                        }
                                                    }

                                                    Rectangle {
                                                        visible: backend.selectedLibraryCard.curated === true
                                                        height: 20
                                                        width: Math.min(parent.width, curBadgeTxt.implicitWidth + 12)
                                                        radius: 10
                                                        color: Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.16)
                                                        border.color: theme.accent
                                                        clip: true
                                                        Text {
                                                            id: curBadgeTxt
                                                            anchors.left: parent.left
                                                            anchors.right: parent.right
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            anchors.leftMargin: 6
                                                            anchors.rightMargin: 6
                                                            horizontalAlignment: Text.AlignHCenter
                                                            elide: Text.ElideRight
                                                            text: qsTr("★ Curated UFCS Wrapper")
                                                            color: theme.accent
                                                            font.pixelSize: 10
                                                            font.bold: true
                                                        }
                                                    }

                                                    Rectangle {
                                                        visible: backend.selectedLibraryCard.curated === false
                                                        height: 20
                                                        width: Math.min(parent.width, genBadgeRow.implicitWidth + 12)
                                                        radius: 10
                                                        color: bgInput
                                                        border.color: Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.50)
                                                        clip: true
                                                        RowLayout {
                                                            id: genBadgeRow
                                                            anchors.left: parent.left
                                                            anchors.right: parent.right
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            anchors.leftMargin: 6
                                                            anchors.rightMargin: 6
                                                            spacing: 5
                                                            Rectangle {
                                                                width: 13; height: 13; radius: 7
                                                                color: Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.22)
                                                                Text {
                                                                    anchors.centerIn: parent
                                                                    text: "i"
                                                                    color: warnColor
                                                                    font.pixelSize: 9
                                                                    font.bold: true
                                                                }
                                                            }
                                                            Text {
                                                                Layout.fillWidth: true
                                                                elide: Text.ElideRight
                                                                text: qsTr("Auto-Generated Bridge")
                                                                color: textSecondary
                                                                font.pixelSize: 10
                                                                font.bold: true
                                                            }
                                                        }
                                                        HoverHandler { id: cardGenWarnHover }
                                                        ToolTip.visible: cardGenWarnHover.hovered
                                                        ToolTip.text: autoGenLibWarning
                                                        ToolTip.delay: 150
                                                    }

                                                    Rectangle {
                                                        visible: backend.selectedLibraryCard.installed === true
                                                        height: 20
                                                        width: Math.min(parent.width, instBadgeTxt.implicitWidth + 12)
                                                        radius: 10
                                                        color: Qt.rgba(okColor.r, okColor.g, okColor.b, 0.16)
                                                        border.color: okColor
                                                        clip: true
                                                        Text {
                                                            id: instBadgeTxt
                                                            anchors.left: parent.left
                                                            anchors.right: parent.right
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            anchors.leftMargin: 6
                                                            anchors.rightMargin: 6
                                                            horizontalAlignment: Text.AlignHCenter
                                                            elide: Text.ElideRight
                                                            text: qsTr("✓ Installed in Project")
                                                            color: okColor
                                                            font.pixelSize: 10
                                                            font.bold: true
                                                        }
                                                    }
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    Layout.preferredWidth: 0
                                                    text: backend.selectedLibraryCard.clean_name || backend.selectedLibraryCard.name || ""
                                                    color: textPrimary
                                                    font.pixelSize: 19
                                                    font.bold: true
                                                    wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    Layout.preferredWidth: 0
                                                    text: (backend.selectedLibraryCard.name || "")
                                                          + (backend.selectedLibraryCard.latest_version ? (" @ v" + backend.selectedLibraryCard.latest_version) : "")
                                                          + " · import " + (backend.selectedLibraryCard.import_module || ("lib_" + (backend.selectedLibraryCard.slug || ""))) + ";"
                                                    color: textMuted
                                                    font.pixelSize: 11
                                                    font.family: "monospace"
                                                    wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    Layout.preferredWidth: 0
                                                    text: backend.selectedLibraryCard.description || ""
                                                    color: textSecondary
                                                    font.pixelSize: 12
                                                    wrapMode: Text.WordWrap
                                                }

                                                // Voltage & Protocol badges (NO board-specific static wiring pinout tables)
                                                Flow {
                                                    Layout.fillWidth: true
                                                    spacing: 8

                                                    Rectangle {
                                                        id: voltBadge
                                                        property string voltStr: backend.selectedLibraryCard.voltage || "Check 3.3V vs 5V"
                                                        property bool is3v3Only: voltStr.indexOf("ONLY") >= 0
                                                        height: 26
                                                        width: Math.min(parent.width, voltRow.implicitWidth + 16)
                                                        radius: Math.min(4, theme.radius)
                                                        clip: true
                                                        color: is3v3Only
                                                               ? Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.11)
                                                               : bgInput
                                                        border.color: is3v3Only
                                                                      ? Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.55)
                                                                      : borderCol
                                                        RowLayout {
                                                            id: voltRow
                                                            anchors.left: parent.left
                                                            anchors.right: parent.right
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            anchors.leftMargin: 8
                                                            anchors.rightMargin: 8
                                                            spacing: 5
                                                            Text { text: qsTr("Voltage:"); color: textMuted; font.pixelSize: 10 }
                                                            Text {
                                                                Layout.fillWidth: true
                                                                elide: Text.ElideRight
                                                                text: voltBadge.voltStr
                                                                color: voltBadge.is3v3Only ? warnColor : textPrimary
                                                                font.pixelSize: 11
                                                                font.bold: true
                                                                font.family: "monospace"
                                                            }
                                                        }
                                                        HoverHandler { id: voltBadgeHover }
                                                        MouseArea {
                                                            anchors.fill: parent
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: backend.openDocs("safety-voltage-power")
                                                        }
                                                        ToolTip.visible: voltBadgeHover.hovered
                                                        ToolTip.text: qsTr("Click to open the Voltage & External Power Safety Guide in Duino Docs")
                                                        ToolTip.delay: 200
                                                    }

                                                    Rectangle {
                                                        height: 26
                                                        width: Math.min(parent.width, protoRow.implicitWidth + 16)
                                                        radius: Math.min(4, theme.radius)
                                                        clip: true
                                                        color: bgInput
                                                        border.color: borderCol
                                                        RowLayout {
                                                            id: protoRow
                                                            anchors.left: parent.left
                                                            anchors.right: parent.right
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            anchors.leftMargin: 8
                                                            anchors.rightMargin: 8
                                                            spacing: 5
                                                            Text { text: qsTr("Protocol:"); color: textMuted; font.pixelSize: 10 }
                                                            Text {
                                                                Layout.fillWidth: true
                                                                elide: Text.ElideRight
                                                                text: backend.selectedLibraryCard.protocol || "Arduino C++"
                                                                color: theme.accent
                                                                font.pixelSize: 11
                                                                font.bold: true
                                                                font.family: "monospace"
                                                            }
                                                        }
                                                    }
                                                }

                                                // Calm, friendly heads-up callout for non-curated libraries
                                                Rectangle {
                                                    visible: backend.selectedLibraryCard.curated === false
                                                    Layout.fillWidth: true
                                                    implicitHeight: headsUpRow.implicitHeight + 16
                                                    radius: Math.min(4, theme.radius)
                                                    color: bgInput
                                                    border.color: borderCol
                                                    border.width: 1
                                                    clip: true

                                                    // Soft amber left accent bar (noticeable, not alarming)
                                                    Rectangle {
                                                        anchors.left: parent.left
                                                        anchors.top: parent.top
                                                        anchors.bottom: parent.bottom
                                                        width: 3
                                                        color: Qt.rgba(warnColor.r, warnColor.g, warnColor.b, 0.78)
                                                    }

                                                    RowLayout {
                                                        id: headsUpRow
                                                        anchors.left: parent.left
                                                        anchors.right: parent.right
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        anchors.leftMargin: 12
                                                        anchors.rightMargin: 10
                                                        spacing: 8

                                                        Text {
                                                            text: "⚡"
                                                            color: warnColor
                                                            font.pixelSize: 13
                                                            Layout.alignment: Qt.AlignTop
                                                        }

                                                        Text {
                                                            Layout.fillWidth: true
                                                            Layout.preferredWidth: 0
                                                            text: qsTr("<b>Wiring heads-up:</b> Double-check whether your module expects 3.3V or 5V (and if it needs external power) before plugging it in — mismatched voltage can damage a board or sensor. <u>Click to open Voltage &amp; External Power Safety Guide</u>.")
                                                            textFormat: Text.StyledText
                                                            color: textSecondary
                                                            font.pixelSize: 11
                                                            wrapMode: Text.WordWrap
                                                        }
                                                    }

                                                    HoverHandler { id: unverifiedVoltHover }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: backend.openDocs("safety-voltage-power")
                                                    }
                                                    ToolTip.visible: unverifiedVoltHover.hovered
                                                    ToolTip.text: qsTr("Click to open the Voltage & External Power Safety Guide in Duino Docs")
                                                    ToolTip.delay: 200
                                                }

                                                // Primary Actions (wrapping Flow with crisp 5px studio buttons)
                                                Flow {
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 4
                                                    spacing: 8

                                                    Rectangle {
                                                        visible: backend.selectedLibraryCard.installed !== true
                                                        height: 30
                                                        width: Math.min(parent.width, addProjBtnTxt.implicitWidth + 24)
                                                        radius: 5
                                                        color: addProjBtnHover.hovered ? Qt.lighter(accentCol, 1.12) : accentCol
                                                        border.color: Qt.lighter(accentCol, 1.2)
                                                        border.width: 1
                                                        opacity: (backend.projectLoaded && !backend.busy) ? 1.0 : 0.45
                                                        Text {
                                                            id: addProjBtnTxt
                                                            anchors.centerIn: parent
                                                            text: backend.busy ? qsTr("Installing...") : qsTr("+ Add to Project")
                                                            color: theme.accentForeground
                                                            font.pixelSize: 12
                                                            font.bold: true
                                                        }
                                                        HoverHandler { id: addProjBtnHover }
                                                        MouseArea {
                                                            anchors.fill: parent
                                                            enabled: backend.projectLoaded && !backend.busy
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: backend.addLibrary(backend.selectedLibraryCard.slug || backend.selectedLibraryCard.name, false, false)
                                                        }
                                                    }

                                                    Rectangle {
                                                        visible: backend.selectedLibraryCard.installed === true
                                                        height: 30
                                                        width: Math.min(parent.width, remProjBtnTxt.implicitWidth + 22)
                                                        radius: 5
                                                        color: remProjBtnHover.hovered ? Qt.rgba(errColor.r, errColor.g, errColor.b, 0.14) : bgInput
                                                        border.color: remProjBtnHover.hovered ? errColor : borderCol
                                                        border.width: 1
                                                        opacity: (backend.projectLoaded && !backend.busy) ? 1.0 : 0.45
                                                        Text {
                                                            id: remProjBtnTxt
                                                            anchors.centerIn: parent
                                                            text: backend.busy ? qsTr("Updating...") : qsTr("Remove from Project")
                                                            color: remProjBtnHover.hovered ? errColor : textPrimary
                                                            font.pixelSize: 12
                                                            font.weight: Font.Medium
                                                        }
                                                        HoverHandler { id: remProjBtnHover }
                                                        MouseArea {
                                                            anchors.fill: parent
                                                            enabled: backend.projectLoaded && !backend.busy
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: backend.removeLibrary(backend.selectedLibraryCard.slug || backend.selectedLibraryCard.name)
                                                        }
                                                    }

                                                    Rectangle {
                                                        height: 30
                                                        width: Math.min(parent.width, trySketchBtnTxt.implicitWidth + 22)
                                                        radius: 5
                                                        color: trySketchHover.hovered ? bgHover : bgInput
                                                        border.color: trySketchHover.hovered ? textMuted : borderCol
                                                        border.width: 1
                                                        opacity: (backend.projectLoaded && !backend.busy) ? 1.0 : 0.45
                                                        Text {
                                                            id: trySketchBtnTxt
                                                            anchors.centerIn: parent
                                                            text: qsTr("Try in Current Sketch")
                                                            color: textPrimary
                                                            font.pixelSize: 12
                                                            font.weight: Font.Medium
                                                        }
                                                        HoverHandler { id: trySketchHover }
                                                        ToolTip.visible: trySketchHover.hovered
                                                        ToolTip.text: qsTr("Add library and load this example directly into your project's sketch.d")
                                                        ToolTip.delay: 300
                                                        MouseArea {
                                                            anchors.fill: parent
                                                            enabled: backend.projectLoaded && !backend.busy
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: backend.addLibrary(backend.selectedLibraryCard.slug || backend.selectedLibraryCard.name, true, libCardTldrMode)
                                                        }
                                                    }

                                                    Text {
                                                        visible: !backend.projectLoaded
                                                        width: Math.min(implicitWidth, parent.width)
                                                        height: 30
                                                        verticalAlignment: Text.AlignVCenter
                                                        wrapMode: Text.WordWrap
                                                        text: qsTr("Open a project to install")
                                                        color: textMuted
                                                        font.pixelSize: 11
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // Dual-Mode Example Code Panel ([Tutorial | TL;DR])
                                    Rectangle {
                                        width: hwCardCol.cardInnerWidth
                                        height: exampleCol.implicitHeight
                                        radius: Math.min(8, theme.radius + 2)
                                        color: bgSide
                                        border.color: borderCol
                                        border.width: 1
                                        clip: true

                                        ColumnLayout {
                                            id: exampleCol
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            spacing: 0

                                            // Code Header Toolbar
                                            Rectangle {
                                                id: exampleToolbar
                                                Layout.fillWidth: true
                                                Layout.preferredHeight: 40
                                                color: bgSubheader
                                                clip: true
                                                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: borderCol }

                                                RowLayout {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 12
                                                    anchors.rightMargin: 10
                                                    spacing: 8

                                                    Text {
                                                        text: exampleToolbar.width < 360 ? qsTr("Example") : qsTr("Dlang UFCS Example")
                                                        color: textPrimary
                                                        font.pixelSize: 12
                                                        font.bold: true
                                                        elide: Text.ElideRight
                                                        Layout.maximumWidth: exampleToolbar.width < 420 ? 115 : 180
                                                    }

                                                    // Segmented [ Tutorial | TL;DR ] Toggle Pill
                                                    Rectangle {
                                                        height: 26
                                                        width: modeToggleRow.implicitWidth + 4
                                                        radius: Math.min(5, theme.radius)
                                                        color: bgInput
                                                        border.color: borderCol
                                                        border.width: 1

                                                        Row {
                                                            id: modeToggleRow
                                                            anchors.centerIn: parent
                                                            spacing: 2

                                                            Rectangle {
                                                                height: 22
                                                                width: tutLbl.implicitWidth + 14
                                                                radius: Math.min(4, theme.radius)
                                                                color: !libCardTldrMode ? theme.accent : "transparent"
                                                                Text {
                                                                    id: tutLbl
                                                                    anchors.centerIn: parent
                                                                    text: qsTr("Tutorial")
                                                                    color: !libCardTldrMode ? theme.accentForeground : textMuted
                                                                    font.pixelSize: 11
                                                                    font.bold: !libCardTldrMode
                                                                }
                                                                MouseArea {
                                                                    anchors.fill: parent
                                                                    cursorShape: Qt.PointingHandCursor
                                                                    onClicked: libCardTldrMode = false
                                                                }
                                                            }

                                                            Rectangle {
                                                                height: 22
                                                                width: tldrLbl.implicitWidth + 14
                                                                radius: Math.min(4, theme.radius)
                                                                color: libCardTldrMode ? theme.accent : "transparent"
                                                                Text {
                                                                    id: tldrLbl
                                                                    anchors.centerIn: parent
                                                                    text: qsTr("TL;DR")
                                                                    color: libCardTldrMode ? theme.accentForeground : textMuted
                                                                    font.pixelSize: 11
                                                                    font.bold: libCardTldrMode
                                                                }
                                                                MouseArea {
                                                                    anchors.fill: parent
                                                                    cursorShape: Qt.PointingHandCursor
                                                                    onClicked: libCardTldrMode = true
                                                                }
                                                            }
                                                        }
                                                    }

                                                    Text {
                                                        visible: exampleToolbar.width >= 520
                                                        Layout.fillWidth: true
                                                        elide: Text.ElideRight
                                                        text: libCardTldrMode ? qsTr("Clean production code") : qsTr("Annotated step-by-step guide")
                                                        color: textMuted
                                                        font.pixelSize: 11
                                                    }

                                                    Item {
                                                        visible: exampleToolbar.width < 520
                                                        Layout.fillWidth: true
                                                    }

                                                    Rectangle {
                                                        implicitWidth: copyCodeBtnTxt.implicitWidth + 16
                                                        implicitHeight: 26
                                                        radius: 5
                                                        color: copyCodeBtnHover.hovered ? bgHover : bgInput
                                                        border.color: copyCodeBtnHover.hovered ? textMuted : borderCol
                                                        border.width: 1
                                                        Text {
                                                            id: copyCodeBtnTxt
                                                            anchors.centerIn: parent
                                                            text: exampleToolbar.width < 430 ? qsTr("Copy") : qsTr("Copy Code")
                                                            color: textPrimary
                                                            font.pixelSize: 11
                                                            font.weight: Font.Medium
                                                        }
                                                        HoverHandler { id: copyCodeBtnHover }
                                                        MouseArea {
                                                            anchors.fill: parent
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: backend.copyToClipboard(exampleCodeArea.text)
                                                        }
                                                    }
                                                }
                                            }

                                            // Syntax-highlighted read-only Dlang code preview (dedicated horizontal scroll so long lines never widen the card)
                                            Flickable {
                                                id: exampleCodeFlick
                                                Layout.fillWidth: true
                                                Layout.preferredHeight: Math.max(120, exampleCodeArea.contentHeight + exampleCodeArea.topPadding + exampleCodeArea.bottomPadding)
                                                contentWidth: Math.max(width, exampleCodeArea.contentWidth + exampleCodeArea.leftPadding + exampleCodeArea.rightPadding)
                                                contentHeight: Math.max(height, exampleCodeArea.contentHeight + exampleCodeArea.topPadding + exampleCodeArea.bottomPadding)
                                                flickableDirection: Flickable.HorizontalFlick
                                                boundsBehavior: Flickable.StopAtBounds
                                                clip: true
                                                ScrollBar.horizontal: ScrollBar { policy: ScrollBar.AsNeeded }

                                                TextArea {
                                                    id: exampleCodeArea
                                                    width: exampleCodeFlick.contentWidth
                                                    height: exampleCodeFlick.contentHeight
                                                    readOnly: true
                                                    selectByMouse: true
                                                    wrapMode: TextEdit.NoWrap
                                                    textFormat: TextEdit.PlainText
                                                    text: {
                                                        var c = backend.selectedLibraryCard
                                                        if (!c) return ""
                                                        if (libCardTldrMode) {
                                                            return c.tldr_code || c.example_code || qsTr("// Loading example...")
                                                        }
                                                        return c.tutorial_code || c.example_code || qsTr("// Loading example...")
                                                    }
                                                    color: textPrimary
                                                    font.family: "monospace"
                                                    font.pixelSize: 12
                                                    padding: 14
                                                    topPadding: 14
                                                    bottomPadding: 16
                                                    leftPadding: 14
                                                    rightPadding: 14
                                                    topInset: 0; bottomInset: 0; leftInset: 0; rightInset: 0
                                                    background: Rectangle { color: bgBase }
                                                    Component.onCompleted: backend.attachExampleHighlighter(textDocument)
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Code Editor with Line Number Gutter, Active-Line Highlight, Smart Indent, & Floating Find/Replace
                            Item {
                                visible: backend.projectLoaded && !showingLibCard
                                Layout.fillWidth: true
                                Layout.fillHeight: true

                                ScrollView {
                                    id: editorScroll
                                    anchors.fill: parent
                                    clip: true
                                    Component.onCompleted: {
                                        if (contentItem && contentItem.boundsBehavior !== undefined)
                                            contentItem.boundsBehavior = Flickable.StopAtBounds
                                    }

                                    Row {
                                        width: Math.max(editorScroll.width, 50 + codeArea.contentWidth + 24)
                                        height: Math.max(editorScroll.height, codeArea.contentHeight + 32)

                                        // Line numbers gutter with crisp 1px divider & active-line highlight
                                        Rectangle {
                                            width: 50
                                            height: parent.height
                                            color: bgBase

                                            Rectangle {
                                                anchors.right: parent.right
                                                width: 1
                                                height: parent.height
                                                color: borderCol
                                                opacity: 0.6
                                            }

                                            Column {
                                                anchors.top: parent.top
                                                anchors.topMargin: 10
                                                anchors.right: parent.right
                                                anchors.rightMargin: 10
                                                Repeater {
                                                    model: Math.max(1, codeArea.lineCount)
                                                    delegate: Item {
                                                        readonly property bool isCurLine: (index + 1) === cursorLine
                                                        readonly property bool isErrLine: (index + 1) === errorHighlightLine
                                                        readonly property string diagMsg: backend.diagnosticMessageForLine(index + 1)
                                                        readonly property bool hasDiag: diagMsg.length > 0
                                                        width: 40
                                                        height: codeArea.lineCount > 0
                                                                ? Math.max(15, (codeArea.contentHeight / codeArea.lineCount))
                                                                : 16
                                                        Rectangle {
                                                            visible: hasDiag
                                                            width: 5; height: 5; radius: 3
                                                            anchors.left: parent.left
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            color: errColor
                                                        }
                                                        Text {
                                                            anchors.right: parent.right
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            text: (index + 1).toString()
                                                            color: (isErrLine || hasDiag) ? errColor : (isCurLine ? textPrimary : gutterText)
                                                            font.family: "monospace"
                                                            font.pixelSize: editorFontSize
                                                            font.bold: isCurLine || isErrLine || hasDiag
                                                        }
                                                        HoverHandler { id: gutterDiagHover; enabled: hasDiag }
                                                        ToolTip.visible: hasDiag && gutterDiagHover.hovered
                                                        ToolTip.text: diagMsg
                                                        ToolTip.delay: 150
                                                    }
                                                }
                                            }
                                        }

                                        TextArea {
                                            id: codeArea
                                            width: Math.max(editorScroll.width - 50, codeArea.contentWidth + 24)
                                            height: parent.height
                                            text: backend.editorText
                                            textFormat: TextEdit.PlainText
                                            color: textPrimary
                                            font.family: "monospace"
                                            font.pixelSize: editorFontSize
                                            selectByMouse: true
                                            wrapMode: TextEdit.NoWrap
                                            topPadding: 10
                                            bottomPadding: 20
                                            leftPadding: 10
                                            rightPadding: 12
                                            topInset: 0
                                            bottomInset: 0
                                            leftInset: 0
                                            rightInset: 0
                                            background: Rectangle {
                                                color: bgBase
                                                // Active-line subtle highlight band
                                                Rectangle {
                                                    visible: codeArea.activeFocus && codeArea.cursorRectangle.height > 0
                                                    x: 0
                                                    y: codeArea.cursorRectangle.y
                                                    width: parent.width
                                                    height: codeArea.cursorRectangle.height
                                                    color: Qt.rgba(textPrimary.r, textPrimary.g, textPrimary.b, 0.045)
                                                }
                                                // Live background ldc2 diagnostic highlight bands across editor lines
                                                Repeater {
                                                    model: backend.editorDiagnostics
                                                    delegate: Rectangle {
                                                        readonly property real lineH: codeArea.lineCount > 0 ? (codeArea.contentHeight / codeArea.lineCount) : 18
                                                        x: 0
                                                        y: codeArea.topPadding + (Math.max(1, modelData.line) - 1) * lineH
                                                        width: codeArea.width
                                                        height: lineH
                                                        color: Qt.rgba(errColor.r, errColor.g, errColor.b, 0.09)
                                                        Rectangle {
                                                            anchors.bottom: parent.bottom
                                                            width: parent.width
                                                            height: 1
                                                            color: Qt.rgba(errColor.r, errColor.g, errColor.b, 0.45)
                                                        }
                                                    }
                                                }
                                                // Error-line subtle crimson highlight band (from clicking OUTPUT errors)
                                                Rectangle {
                                                    visible: errorHighlightLine > 0 && codeArea.lineCount > 0
                                                    readonly property real lineH: codeArea.lineCount > 0 ? (codeArea.contentHeight / codeArea.lineCount) : 18
                                                    x: 0
                                                    y: codeArea.topPadding + (errorHighlightLine - 1) * lineH
                                                    width: parent.width
                                                    height: lineH
                                                    color: Qt.rgba(errColor.r, errColor.g, errColor.b, 0.14)
                                                    Rectangle {
                                                        anchors.left: parent.left
                                                        width: 3
                                                        height: parent.height
                                                        color: errColor
                                                    }
                                                }
                                            }
                                            Component.onCompleted: {
                                                backend.attachHighlighter(textDocument)
                                                updateCursorCoords()
                                            }
                                            onPressed: completionItems = []
                                            onCursorPositionChanged: updateCursorCoords()
                                            onActiveFocusChanged: if (!activeFocus) completionItems = []
                                            onTextChanged: {
                                                updateCursorCoords()
                                                if (text !== backend.editorText) {
                                                    errorHighlightLine = -1
                                                    backend.setEditorText(text)
                                                    if (showFindBar && findQuery.length > 0) {
                                                        recomputeFindMatches(false)
                                                    }
                                                    if (activeFocus && !suppressNextCompletion) {
                                                        Qt.callLater(function() {
                                                            if (!suppressNextCompletion) triggerCompletion(false)
                                                        })
                                                    }
                                                } else {
                                                    completionItems = []
                                                }
                                            }
                                            Keys.onPressed: function(event) {
                                                if (completionItems.length > 0) {
                                                    if (event.key === Qt.Key_Down) {
                                                        completionIndex = (completionIndex + 1) % completionItems.length
                                                        event.accepted = true
                                                        return
                                                    } else if (event.key === Qt.Key_Up) {
                                                        completionIndex = (completionIndex - 1 + completionItems.length) % completionItems.length
                                                        event.accepted = true
                                                        return
                                                    } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                                        acceptCompletion(completionIndex)
                                                        event.accepted = true
                                                        return
                                                    } else if (event.key === Qt.Key_Escape) {
                                                        completionItems = []
                                                        event.accepted = true
                                                        return
                                                    } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right ||
                                                               event.key === Qt.Key_Home || event.key === Qt.Key_End ||
                                                               event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown) {
                                                        completionItems = []
                                                    }
                                                }

                                                if (event.key === Qt.Key_Space && (event.modifiers & Qt.ControlModifier)) {
                                                    triggerCompletion(true)
                                                    event.accepted = true
                                                    return
                                                }

                                                // Smart Enter: preserve indent, +4 after `{`, expand `{|}` cleanly
                                                if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) &&
                                                    !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier))) {
                                                    var txt = text
                                                    var pos = selectionStart !== selectionEnd ? Math.min(selectionStart, selectionEnd) : cursorPosition
                                                    if (selectionStart !== selectionEnd) {
                                                        remove(Math.min(selectionStart, selectionEnd), Math.max(selectionStart, selectionEnd))
                                                        txt = text
                                                    }
                                                    var lineStart = txt.lastIndexOf("\n", pos - 1) + 1
                                                    var beforeCursor = txt.slice(lineStart, pos)
                                                    var indentMatch = beforeCursor.match(/^([ \t]*)/)
                                                    var baseIndent = indentMatch ? indentMatch[1] : ""
                                                    var trimmedBefore = beforeCursor.replace(/\s+$/, "")
                                                    var nextChar = pos < txt.length ? txt.charAt(pos) : ""

                                                    if (trimmedBefore.endsWith("{") && nextChar === "}") {
                                                        var innerIndent = baseIndent + "    "
                                                        insert(pos, "\n" + innerIndent + "\n" + baseIndent)
                                                        cursorPosition = pos + 1 + innerIndent.length
                                                    } else if (trimmedBefore.endsWith("{")) {
                                                        var deeper = baseIndent + "    "
                                                        insert(pos, "\n" + deeper)
                                                        cursorPosition = pos + 1 + deeper.length
                                                    } else {
                                                        insert(pos, "\n" + baseIndent)
                                                        cursorPosition = pos + 1 + baseIndent.length
                                                    }
                                                    event.accepted = true
                                                    return
                                                }

                                                // Smart closing `}` auto-dedent when line currently has only indentation
                                                if (event.text === "}" && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier))) {
                                                    var posR = cursorPosition
                                                    var lsR = text.lastIndexOf("\n", posR - 1) + 1
                                                    var beforeR = text.slice(lsR, posR)
                                                    if (/^[ ]{4,}$/.test(beforeR)) {
                                                        remove(posR - 4, posR)
                                                        insert(posR - 4, "}")
                                                        event.accepted = true
                                                        return
                                                    }
                                                }

                                                // Shift+Tab: unindent current line or selected lines by up to 4 spaces
                                                if (event.key === Qt.Key_Backtab || (event.key === Qt.Key_Tab && (event.modifiers & Qt.ShiftModifier))) {
                                                    var s0 = Math.min(selectionStart, selectionEnd)
                                                    var s1 = Math.max(selectionStart, selectionEnd)
                                                    var blockStart = text.lastIndexOf("\n", s0 - 1) + 1
                                                    var blockEnd = text.indexOf("\n", s1)
                                                    if (blockEnd < 0) blockEnd = text.length
                                                    var block = text.slice(blockStart, blockEnd)
                                                    var lines = block.split("\n")
                                                    var changed = false
                                                    for (var li = 0; li < lines.length; ++li) {
                                                        if (lines[li].startsWith("    ")) { lines[li] = lines[li].slice(4); changed = true }
                                                        else if (lines[li].startsWith("\t")) { lines[li] = lines[li].slice(1); changed = true }
                                                        else if (/^ +/.test(lines[li])) { lines[li] = lines[li].replace(/^ {1,4}/, ""); changed = true }
                                                    }
                                                    if (changed) {
                                                        var replaced = lines.join("\n")
                                                        remove(blockStart, blockEnd)
                                                        insert(blockStart, replaced)
                                                        if (s0 !== s1) select(blockStart, blockStart + replaced.length)
                                                        else cursorPosition = Math.max(blockStart, s0 - 4)
                                                    }
                                                    event.accepted = true
                                                    return
                                                }

                                                // Tab: indent selected block or insert 4 spaces
                                                if (event.key === Qt.Key_Tab && !(event.modifiers & Qt.ControlModifier)) {
                                                    if (selectionStart !== selectionEnd && selectedText.indexOf("\n") >= 0) {
                                                        var t0 = Math.min(selectionStart, selectionEnd)
                                                        var t1 = Math.max(selectionStart, selectionEnd)
                                                        var bStart = text.lastIndexOf("\n", t0 - 1) + 1
                                                        var bEnd = text.indexOf("\n", t1)
                                                        if (bEnd < 0) bEnd = text.length
                                                        var indented = text.slice(bStart, bEnd).split("\n").map(function(l) { return "    " + l }).join("\n")
                                                        remove(bStart, bEnd)
                                                        insert(bStart, indented)
                                                        select(bStart, bStart + indented.length)
                                                    } else {
                                                        insert(cursorPosition, "    ")
                                                    }
                                                    event.accepted = true
                                                }
                                            }

                                            // VS Code-style Inline Autocomplete Dropdown
                                            Rectangle {
                                                id: completionBox
                                                visible: completionItems.length > 0 && codeArea.activeFocus
                                                z: 50
                                                x: Math.min(Math.max(8, codeArea.width - width - 16), Math.max(8, codeArea.cursorRectangle.x))
                                                y: codeArea.cursorRectangle.y + codeArea.cursorRectangle.height + 2
                                                width: 380
                                                height: Math.min(220, completionItems.length * 26 + 8)
                                                color: bgSide
                                                border.color: borderCol
                                                border.width: 1
                                                radius: Math.min(4, theme.radius)

                                                ListView {
                                                    id: completionList
                                                    anchors.fill: parent
                                                    anchors.margins: 4
                                                    clip: true
                                                    model: completionItems
                                                    currentIndex: completionIndex

                                                    delegate: Rectangle {
                                                        width: ListView.view.width
                                                        height: 26
                                                        radius: Math.min(3, theme.radius)
                                                        color: index === completionIndex ? bgSelection : (compHover.hovered ? bgHover : "transparent")

                                                        RowLayout {
                                                            anchors.fill: parent
                                                            anchors.leftMargin: 8
                                                            anchors.rightMargin: 8
                                                            spacing: 8

                                                            Text {
                                                                text: modelData.kind === "ufcs" ? "UFCS"
                                                                    : modelData.kind === "fn"   ? "fn"
                                                                    : modelData.kind === "type" ? "type"
                                                                    : modelData.kind === "var"  ? "var"
                                                                    : modelData.kind === "kw"   ? "kw"
                                                                    : modelData.kind
                                                                color: modelData.kind === "ufcs" ? theme.accent
                                                                     : modelData.kind === "type" ? theme.syntaxType
                                                                     : modelData.kind === "fn"   ? theme.syntaxFunc
                                                                     : theme.syntaxKwDecl
                                                                font.pixelSize: 10
                                                                font.bold: true
                                                                font.family: "monospace"
                                                                Layout.preferredWidth: 32
                                                            }
                                                            Text {
                                                                text: modelData.label
                                                                color: textPrimary
                                                                font.pixelSize: 12
                                                                font.family: "monospace"
                                                                font.bold: index === completionIndex
                                                            }
                                                            Text {
                                                                Layout.fillWidth: true
                                                                text: modelData.detail
                                                                color: textMuted
                                                                font.pixelSize: 11
                                                                font.family: "monospace"
                                                                elide: Text.ElideRight
                                                                horizontalAlignment: Text.AlignRight
                                                            }
                                                        }

                                                        HoverHandler { id: compHover }
                                                        MouseArea {
                                                            anchors.fill: parent
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: acceptCompletion(index)
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                // Right-edge scrollbar minimap diagnostic error ticks
                                Item {
                                    visible: backend.editorDiagnostics.length > 0 && codeArea.lineCount > 0
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    anchors.right: parent.right
                                    width: 6
                                    z: 55
                                    Repeater {
                                        model: backend.editorDiagnostics
                                        delegate: Rectangle {
                                            width: 6
                                            height: 4
                                            radius: 1
                                            y: Math.min(parent.height - 6, Math.max(2, ((Math.max(1, modelData.line) - 1) / Math.max(1, codeArea.lineCount)) * parent.height))
                                            color: errColor
                                        }
                                    }
                                }

                                // Floating Zed-style Find & Replace Overlay (`Ctrl+F` / `Ctrl+H`)
                                Rectangle {
                                    id: findBarOverlay
                                    visible: showFindBar
                                    z: 60
                                    anchors.top: parent.top
                                    anchors.right: parent.right
                                    anchors.topMargin: 8
                                    anchors.rightMargin: 16
                                    width: Math.min(390, Math.max(200, parent.width - 28))
                                    height: findBarCol.implicitHeight + 14
                                    radius: 6
                                    clip: true
                                    color: bgSide
                                    border.color: borderCol
                                    border.width: 1

                                    ColumnLayout {
                                        id: findBarCol
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        anchors.margins: 7
                                        spacing: 6

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 5

                                            Rectangle {
                                                width: 20; height: 22; radius: 3
                                                color: repToggleHover.hovered ? bgHover : "transparent"
                                                Text {
                                                    anchors.centerIn: parent
                                                    text: showReplaceRow ? "▾" : "▸"
                                                    color: textMuted
                                                    font.pixelSize: 11
                                                }
                                                HoverHandler { id: repToggleHover }
                                                MouseArea {
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: showReplaceRow = !showReplaceRow
                                                }
                                            }

                                            Rectangle {
                                                Layout.fillWidth: true
                                                Layout.preferredHeight: 24
                                                radius: 4
                                                color: bgInput
                                                border.color: findInput.activeFocus ? theme.accent : borderCol
                                                TextField {
                                                    id: findInput
                                                    anchors.fill: parent
                                                    verticalAlignment: TextInput.AlignVCenter
                                                    text: findQuery
                                                    placeholderText: qsTr("Find in file...")
                                                    color: textPrimary
                                                    placeholderTextColor: textMuted
                                                    font.family: "monospace"
                                                    font.pixelSize: 11
                                                    leftPadding: 6; rightPadding: 6; topPadding: 0; bottomPadding: 0
                                                    topInset: 0; bottomInset: 0
                                                    background: Item {}
                                                    onTextChanged: {
                                                        if (text !== findQuery) {
                                                            findQuery = text
                                                            recomputeFindMatches(true)
                                                        }
                                                    }
                                                    Keys.onPressed: function(event) {
                                                        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                                            findNext((event.modifiers & Qt.ShiftModifier) ? -1 : 1)
                                                            event.accepted = true
                                                        } else if (event.key === Qt.Key_Escape) {
                                                            showFindBar = false
                                                            codeArea.forceActiveFocus()
                                                            event.accepted = true
                                                        }
                                                    }
                                                }
                                            }

                                            Text {
                                                text: findQuery.length === 0 ? "" : (findMatches.length > 0 ? ((findMatchIdx + 1) + "/" + findMatches.length) : "0/0")
                                                color: findMatches.length === 0 && findQuery.length > 0 ? errColor : textMuted
                                                font.family: "monospace"
                                                font.pixelSize: 10
                                                Layout.minimumWidth: 32
                                                horizontalAlignment: Text.AlignRight
                                            }

                                            Rectangle {
                                                width: 22; height: 22; radius: 4
                                                color: findPrevHover.hovered ? bgHover : bgInput
                                                border.color: borderCol
                                                Text { anchors.centerIn: parent; text: "↑"; color: textSecondary; font.pixelSize: 11 }
                                                HoverHandler { id: findPrevHover }
                                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: findNext(-1) }
                                            }
                                            Rectangle {
                                                width: 22; height: 22; radius: 4
                                                color: findNextHover.hovered ? bgHover : bgInput
                                                border.color: borderCol
                                                Text { anchors.centerIn: parent; text: "↓"; color: textSecondary; font.pixelSize: 11 }
                                                HoverHandler { id: findNextHover }
                                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: findNext(1) }
                                            }
                                            Rectangle {
                                                width: 22; height: 22; radius: 4
                                                color: findCloseHover.hovered ? bgHover : "transparent"
                                                Text { anchors.centerIn: parent; text: "✕"; color: textMuted; font.pixelSize: 10 }
                                                HoverHandler { id: findCloseHover }
                                                MouseArea {
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: { showFindBar = false; codeArea.forceActiveFocus() }
                                                }
                                            }
                                        }

                                        RowLayout {
                                            visible: showReplaceRow
                                            Layout.fillWidth: true
                                            Layout.leftMargin: 25
                                            spacing: 5

                                            Rectangle {
                                                Layout.fillWidth: true
                                                Layout.preferredHeight: 24
                                                radius: 4
                                                color: bgInput
                                                border.color: repInput.activeFocus ? theme.accent : borderCol
                                                TextField {
                                                    id: repInput
                                                    anchors.fill: parent
                                                    verticalAlignment: TextInput.AlignVCenter
                                                    text: replaceQuery
                                                    placeholderText: qsTr("Replace with...")
                                                    color: textPrimary
                                                    placeholderTextColor: textMuted
                                                    font.family: "monospace"
                                                    font.pixelSize: 11
                                                    leftPadding: 6; rightPadding: 6; topPadding: 0; bottomPadding: 0
                                                    topInset: 0; bottomInset: 0
                                                    background: Item {}
                                                    onTextChanged: replaceQuery = text
                                                    onAccepted: replaceCurrentMatch()
                                                    Keys.onEscapePressed: { showFindBar = false; codeArea.forceActiveFocus() }
                                                }
                                            }

                                            Rectangle {
                                                implicitWidth: repOneTxt.implicitWidth + 12
                                                implicitHeight: 24; radius: 4
                                                color: repOneHover.hovered ? bgHover : bgInput
                                                border.color: borderCol
                                                Text { id: repOneTxt; anchors.centerIn: parent; text: qsTr("Replace"); color: textPrimary; font.pixelSize: 10 }
                                                HoverHandler { id: repOneHover }
                                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: replaceCurrentMatch() }
                                            }
                                            Rectangle {
                                                implicitWidth: repAllTxt.implicitWidth + 12
                                                implicitHeight: 24; radius: 4
                                                color: repAllHover.hovered ? bgHover : bgInput
                                                border.color: borderCol
                                                Text { id: repAllTxt; anchors.centerIn: parent; text: qsTr("All"); color: textPrimary; font.pixelSize: 10 }
                                                HoverHandler { id: repAllHover }
                                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: replaceAllMatches() }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ------------------------------------------------------
                    // BOTTOM PANEL (Build Output / Serial Monitor / Plotter)
                    // ------------------------------------------------------
                    Rectangle {
                        visible: bottomPanelVisible
                        SplitView.preferredHeight: 220
                        SplitView.minimumHeight: 120
                        color: bgChrome

                        ColumnLayout {
                            anchors.fill: parent
                            spacing: 0

                            // Panel Tab Header
                            Rectangle {
                                id: bottomHeader
                                Layout.fillWidth: true
                                Layout.preferredHeight: 34
                                Layout.minimumHeight: 34
                                Layout.maximumHeight: 34
                                clip: true
                                color: bgChrome
                                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: borderCol; z: 2 }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 6
                                    spacing: bottomHeader.width < 460 ? 6 : 12

                                    Repeater {
                                        model: bottomHeader.width < 460
                                               ? [qsTr("OUTPUT"), qsTr("SERIAL"), qsTr("PLOTTER")]
                                               : [qsTr("OUTPUT"), qsTr("SERIAL MONITOR"), qsTr("PLOTTER")]
                                        delegate: Item {
                                            Layout.fillHeight: true
                                            implicitWidth: pTabTxt.implicitWidth + 6
                                            Text {
                                                id: pTabTxt
                                                anchors.centerIn: parent
                                                text: modelData
                                                color: activeBottomTab === index ? textPrimary : textMuted
                                                font.pixelSize: 11
                                                font.weight: Font.DemiBold
                                            }
                                            Rectangle {
                                                anchors.bottom: parent.bottom
                                                width: parent.width
                                                height: 2
                                                color: theme.accent
                                                visible: activeBottomTab === index
                                            }
                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    activeBottomTab = index
                                                    if ((index === 1 || (index === 2 && !backend.plotter.demoRunning)) &&
                                                        backend.projectLoaded && backend.connected && !backend.busy && !backend.monitorRunning) {
                                                        backend.toggleMonitor()
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // Horizontally scrollable right-side controls so narrow tiles never clip buttons or push ✕ off-screen
                                    Flickable {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        contentWidth: Math.max(width, bottomActionsRow.implicitWidth)
                                        contentHeight: height
                                        flickableDirection: Flickable.HorizontalFlick
                                        boundsBehavior: Flickable.StopAtBounds
                                        clip: true

                                        RowLayout {
                                            id: bottomActionsRow
                                            width: Math.max(parent.width, implicitWidth)
                                            height: parent.height
                                            spacing: 4

                                            Item { Layout.fillWidth: true }

                                            // Serial controls
                                            RowLayout {
                                                visible: activeBottomTab === 1
                                                Layout.alignment: Qt.AlignVCenter
                                                spacing: 4
                                                Rectangle {
                                                    implicitWidth: monToggleTxt.implicitWidth + 12
                                                    implicitHeight: 24
                                                    radius: Math.min(4, theme.radius)
                                                    color: backend.monitorRunning
                                                           ? (monToggleHover.hovered ? Qt.rgba(errColor.r, errColor.g, errColor.b, 0.24) : Qt.rgba(errColor.r, errColor.g, errColor.b, 0.14))
                                                           : (monToggleHover.hovered ? theme.accent : Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.18))
                                                    border.color: backend.monitorRunning ? errColor : theme.accent
                                                    border.width: 1
                                                    opacity: backend.projectLoaded ? 1.0 : 0.45
                                                    Layout.alignment: Qt.AlignVCenter
                                                    Text {
                                                        id: monToggleTxt
                                                        anchors.centerIn: parent
                                                        text: backend.monitorRunning ? qsTr("■ Stop") : qsTr("▶ Start")
                                                        color: backend.monitorRunning
                                                               ? errColor
                                                               : (monToggleHover.hovered ? theme.accentForeground : theme.accent)
                                                        font.pixelSize: 11
                                                        font.bold: true
                                                    }
                                                    HoverHandler { id: monToggleHover }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        enabled: backend.projectLoaded
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: backend.toggleMonitor()
                                                    }
                                                }
                                                CheckBox {
                                                    text: qsTr("Auto-scroll")
                                                    checked: autoScrollSerial
                                                    font.pixelSize: 11
                                                    topPadding: 0
                                                    bottomPadding: 0
                                                    implicitHeight: 26
                                                    Layout.preferredHeight: 26
                                                    Layout.alignment: Qt.AlignVCenter
                                                    onToggled: autoScrollSerial = checked
                                                }
                                                CheckBox {
                                                    text: qsTr("Time")
                                                    checked: backend.serialTimestamps
                                                    font.pixelSize: 11
                                                    topPadding: 0
                                                    bottomPadding: 0
                                                    implicitHeight: 26
                                                    Layout.preferredHeight: 26
                                                    Layout.alignment: Qt.AlignVCenter
                                                    onToggled: backend.serialTimestamps = checked
                                                    ToolTip.visible: hovered
                                                    ToolTip.text: qsTr("Prepend [HH:MM:SS.mmm] timestamps to incoming Serial lines")
                                                    ToolTip.delay: 300
                                                }
                                                CheckBox {
                                                    text: qsTr("HEX")
                                                    checked: serialHexMode
                                                    font.pixelSize: 11
                                                    topPadding: 0
                                                    bottomPadding: 0
                                                    implicitHeight: 26
                                                    Layout.preferredHeight: 26
                                                    Layout.alignment: Qt.AlignVCenter
                                                    onToggled: serialHexMode = checked
                                                    ToolTip.visible: hovered
                                                    ToolTip.text: qsTr("Display incoming Serial bytes in hexadecimal (00..FF)")
                                                    ToolTip.delay: 300
                                                }
                                                Button {
                                                    text: qsTr("Save Log")
                                                    flat: true
                                                    font.pixelSize: 11
                                                    topPadding: 0; bottomPadding: 0; leftPadding: 6; rightPadding: 6
                                                    Layout.preferredHeight: 26
                                                    Layout.alignment: Qt.AlignVCenter
                                                    onClicked: backend.saveSerialLogToFile()
                                                }
                                                Button {
                                                    text: serialPoppedOut ? qsTr("Dock") : qsTr("Pop Out")
                                                    flat: true
                                                    font.pixelSize: 11
                                                    topPadding: 0; bottomPadding: 0; leftPadding: 6; rightPadding: 6
                                                    Layout.preferredHeight: 26
                                                    Layout.alignment: Qt.AlignVCenter
                                                    onClicked: serialPoppedOut = !serialPoppedOut
                                                }
                                                Button {
                                                    text: qsTr("Clear")
                                                    flat: true
                                                    font.pixelSize: 11
                                                    topPadding: 0; bottomPadding: 0; leftPadding: 6; rightPadding: 6
                                                    Layout.preferredHeight: 26
                                                    Layout.alignment: Qt.AlignVCenter
                                                    onClicked: backend.clearSerialLog()
                                                }
                                            }

                                            // Plotter header controls
                                            RowLayout {
                                                visible: activeBottomTab === 2
                                                Layout.alignment: Qt.AlignVCenter
                                                spacing: 4
                                                Rectangle {
                                                    implicitWidth: plotMonTxt.implicitWidth + 12
                                                    implicitHeight: 24
                                                    radius: Math.min(4, theme.radius)
                                                    color: backend.monitorRunning
                                                           ? (plotMonHover.hovered ? Qt.rgba(errColor.r, errColor.g, errColor.b, 0.24) : Qt.rgba(errColor.r, errColor.g, errColor.b, 0.14))
                                                           : (plotMonHover.hovered ? theme.accent : Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.18))
                                                    border.color: backend.monitorRunning ? errColor : theme.accent
                                                    border.width: 1
                                                    opacity: backend.projectLoaded ? 1.0 : 0.45
                                                    Layout.alignment: Qt.AlignVCenter
                                                    Text {
                                                        id: plotMonTxt
                                                        anchors.centerIn: parent
                                                        text: backend.monitorRunning ? qsTr("■ Stop") : qsTr("▶ Start")
                                                        color: backend.monitorRunning
                                                               ? errColor
                                                               : (plotMonHover.hovered ? theme.accentForeground : theme.accent)
                                                        font.pixelSize: 11
                                                        font.bold: true
                                                    }
                                                    HoverHandler { id: plotMonHover }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        enabled: backend.projectLoaded
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: backend.toggleMonitor()
                                                    }
                                                }
                                                Button {
                                                    text: plotterPoppedOut ? qsTr("Dock") : qsTr("Pop Out")
                                                    flat: true
                                                    font.pixelSize: 11
                                                    topPadding: 0; bottomPadding: 0; leftPadding: 6; rightPadding: 6
                                                    Layout.preferredHeight: 26
                                                    Layout.alignment: Qt.AlignVCenter
                                                    onClicked: plotterPoppedOut = !plotterPoppedOut
                                                }
                                            }

                                            Button {
                                                id: copyOutputBtn
                                                visible: activeBottomTab === 0 && backend.buildOutput.length > 0
                                                property bool justCopied: false
                                                text: justCopied ? qsTr("Copied!") : qsTr("Copy")
                                                flat: true
                                                font.pixelSize: 11
                                                topPadding: 0; bottomPadding: 0; leftPadding: 6; rightPadding: 6
                                                Layout.preferredHeight: 26
                                                Layout.alignment: Qt.AlignVCenter
                                                onClicked: {
                                                    if (outputArea.selectedText.length > 0) {
                                                        outputArea.copy()
                                                    } else {
                                                        outputArea.selectAll()
                                                        outputArea.copy()
                                                        outputArea.deselect()
                                                    }
                                                    justCopied = true
                                                    copyOutputResetTimer.restart()
                                                }
                                                Timer {
                                                    id: copyOutputResetTimer
                                                    interval: 1200
                                                    onTriggered: copyOutputBtn.justCopied = false
                                                }
                                            }

                                            Button {
                                                visible: activeBottomTab === 0
                                                text: qsTr("Clear")
                                                flat: true
                                                font.pixelSize: 11
                                                topPadding: 0; bottomPadding: 0; leftPadding: 6; rightPadding: 6
                                                Layout.preferredHeight: 26
                                                Layout.alignment: Qt.AlignVCenter
                                                onClicked: backend.clearBuildOutput()
                                            }
                                        }
                                    }

                                    Rectangle {
                                        implicitWidth: 24
                                        implicitHeight: 24
                                        radius: 4
                                        Layout.alignment: Qt.AlignVCenter
                                        color: closeBottomHover.hovered ? bgHover : "transparent"
                                        Text {
                                            anchors.centerIn: parent
                                            text: "✕"
                                            color: closeBottomHover.hovered ? textPrimary : textMuted
                                            font.pixelSize: 11
                                        }
                                        HoverHandler { id: closeBottomHover }
                                        ToolTip.visible: closeBottomHover.hovered
                                        ToolTip.text: qsTr("Hide panel (Ctrl+`)")
                                        ToolTip.delay: 350
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: bottomPanelVisible = false
                                        }
                                    }
                                }
                            }

                            // Animated progress bar while building / flashing / probing
                            Rectangle {
                                id: busyBarTrack
                                visible: backend.busy
                                Layout.fillWidth: true
                                Layout.preferredHeight: 4
                                color: "#2a2a32"
                                clip: true

                                // Indeterminate sweep (during Dlang/arduino-cli compile)
                                Rectangle {
                                    id: busySweep
                                    visible: backend.progressPercent < 0
                                    width: Math.max(90, busyBarTrack.width * 0.28)
                                    height: busyBarTrack.height
                                    color: theme.accent
                                    NumberAnimation on x {
                                        running: backend.busy && bottomPanelVisible && backend.progressPercent < 0
                                        loops: Animation.Infinite
                                        from: -busySweep.width
                                        to: busyBarTrack.width
                                        duration: 1050
                                        easing.type: Easing.InOutQuad
                                    }
                                }

                                // Determinate percentage bar (during esptool / avrdude upload)
                                Rectangle {
                                    visible: backend.progressPercent >= 0
                                    x: 0
                                    height: busyBarTrack.height
                                    width: busyBarTrack.width * (Math.max(0, Math.min(100, backend.progressPercent)) / 100.0)
                                    color: theme.accent
                                    Behavior on width {
                                        NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
                                    }
                                }
                            }

                            // Active build/flash banner inside Output panel
                            Rectangle {
                                visible: activeBottomTab === 0 && backend.busy
                                Layout.fillWidth: true
                                Layout.preferredHeight: 28
                                color: "#202028"
                                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: borderCol }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 10
                                    spacing: 8

                                    Rectangle {
                                        width: 8; height: 8; radius: 4
                                        color: theme.accent
                                        SequentialAnimation on opacity {
                                            running: activeBottomTab === 0 && backend.busy && bottomPanelVisible
                                            loops: Animation.Infinite
                                            NumberAnimation { from: 1.0; to: 0.25; duration: 500 }
                                            NumberAnimation { from: 0.25; to: 1.0; duration: 500 }
                                        }
                                    }

                                    Text {
                                        text: backend.progressPercent >= 0
                                              ? qsTr("%1 — %2%").arg(backend.statusText).arg(backend.progressPercent)
                                              : backend.statusText
                                        color: textPrimary
                                        font.family: "monospace"
                                        font.pixelSize: 11
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }
                                }
                            }

                            // 1-Click Compiler Error Jump Bar inside Output panel
                            Rectangle {
                                visible: activeBottomTab === 0 && !backend.busy && backend.buildErrorLinks.length > 0
                                Layout.fillWidth: true
                                Layout.preferredHeight: 28
                                color: bgSubheader
                                clip: true
                                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: borderCol }

                                Flickable {
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    contentWidth: errJumpRow.implicitWidth
                                    contentHeight: height
                                    flickableDirection: Flickable.HorizontalFlick
                                    clip: true

                                    Row {
                                        id: errJumpRow
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 6
                                        Repeater {
                                            model: backend.buildErrorLinks
                                            delegate: Rectangle {
                                                height: 20
                                                width: errChipRow.implicitWidth + 12
                                                radius: 4
                                                color: errChipHover.hovered ? Qt.rgba(errColor.r, errColor.g, errColor.b, 0.25) : Qt.rgba(errColor.r, errColor.g, errColor.b, 0.14)
                                                border.color: errColor
                                                border.width: 1
                                                Row {
                                                    id: errChipRow
                                                    anchors.centerIn: parent
                                                    spacing: 5
                                                    Text {
                                                        text: "↳ " + modelData.label
                                                        color: errColor
                                                        font.family: "monospace"
                                                        font.pixelSize: 10
                                                        font.bold: true
                                                    }
                                                    Text {
                                                        text: modelData.summary
                                                        color: textPrimary
                                                        font.family: "monospace"
                                                        font.pixelSize: 10
                                                    }
                                                }
                                                HoverHandler { id: errChipHover }
                                                MouseArea {
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: jumpToLocation(modelData.relPath, modelData.line, modelData.col)
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Panel 0: Build Output
                            ScrollView {
                                id: outputScroll
                                visible: activeBottomTab === 0
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                background: Rectangle { color: bgInput }

                                Connections {
                                    target: backend
                                    function onBuildOutputChanged() {
                                        if (backend.busy && activeBottomTab === 0) {
                                            Qt.callLater(function() {
                                                var flick = outputScroll.contentItem
                                                if (flick) {
                                                    flick.contentY = Math.max(0, flick.contentHeight - flick.height)
                                                }
                                            })
                                        }
                                    }
                                }

                                TextArea {
                                    id: outputArea
                                    readOnly: true
                                    selectByMouse: true
                                    selectByKeyboard: true
                                    persistentSelection: true
                                    activeFocusOnPress: true
                                    wrapMode: TextEdit.Wrap
                                    text: backend.buildOutput.length > 0
                                          ? backend.buildOutput
                                          : qsTr("Click Build (Ctrl+Shift+B) or Flash (F5) to compile.")
                                    color: backend.buildOutput.length > 0 ? textPrimary : textMuted
                                    font.family: "monospace"
                                    font.pixelSize: 12
                                    padding: 10
                                    topPadding: 10
                                    bottomPadding: 10
                                    leftPadding: 10
                                    rightPadding: 10
                                    topInset: 0
                                    bottomInset: 0
                                    leftInset: 0
                                    rightInset: 0
                                    background: Rectangle { color: bgInput }
                                    Keys.onPressed: function(event) {
                                        if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_C) {
                                            if (selectedText.length > 0) copy()
                                            else { selectAll(); copy(); deselect() }
                                            event.accepted = true
                                        } else if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_A) {
                                            selectAll()
                                            event.accepted = true
                                        }
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        acceptedButtons: Qt.RightButton | Qt.LeftButton
                                        propagateComposedEvents: true
                                        onDoubleClicked: function(mouse) {
                                            var pos = outputArea.positionAt(mouse.x, mouse.y)
                                            var t = outputArea.text
                                            var ls = t.lastIndexOf("\n", pos - 1) + 1
                                            var le = t.indexOf("\n", pos)
                                            if (le < 0) le = t.length
                                            var loc = backend.parseCompilerErrorLine(t.slice(ls, le))
                                            if (loc && loc.relPath) {
                                                jumpToLocation(loc.relPath, loc.line, loc.col)
                                                mouse.accepted = true
                                                return
                                            }
                                            mouse.accepted = false
                                        }
                                        onClicked: function(mouse) {
                                            if (mouse.button === Qt.RightButton) {
                                                outputContextMenu.popup(mouse.x, mouse.y)
                                            } else {
                                                mouse.accepted = false
                                            }
                                        }
                                        onPressed: function(mouse) {
                                            if (mouse.button !== Qt.RightButton) mouse.accepted = false
                                        }
                                    }
                                    Menu {
                                        id: outputContextMenu
                                        MenuItem {
                                            text: qsTr("Jump to Error at Cursor")
                                            onTriggered: {
                                                var pos = outputArea.cursorPosition
                                                var t = outputArea.text
                                                var ls = t.lastIndexOf("\n", pos - 1) + 1
                                                var le = t.indexOf("\n", pos)
                                                if (le < 0) le = t.length
                                                var loc = backend.parseCompilerErrorLine(t.slice(ls, le))
                                                if (loc && loc.relPath) {
                                                    jumpToLocation(loc.relPath, loc.line, loc.col)
                                                }
                                            }
                                        }
                                        MenuItem {
                                            text: outputArea.selectedText.length > 0 ? qsTr("Copy Selection") : qsTr("Copy All Output")
                                            onTriggered: {
                                                if (outputArea.selectedText.length > 0) outputArea.copy()
                                                else { outputArea.selectAll(); outputArea.copy(); outputArea.deselect() }
                                            }
                                        }
                                        MenuItem {
                                            text: qsTr("Select All")
                                            onTriggered: outputArea.selectAll()
                                        }
                                    }
                                }
                            }

                            // Panel 1: Embedded Serial Monitor
                            SerialLogPane {
                                id: serialScroll
                                visible: activeBottomTab === 1 && !serialPoppedOut
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                autoScroll: autoScrollSerial
                                placeholderText: backend.monitorRunning
                                                 ? qsTr("Listening at %1 baud...").arg(backend.baud)
                                                 : qsTr("Serial Monitor stopped. Click ▶ Start to connect.")
                            }

                            Rectangle {
                                visible: activeBottomTab === 1 && serialPoppedOut
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                color: bgInput
                                Text {
                                    anchors.centerIn: parent
                                    width: Math.max(120, parent.width - 32)
                                    horizontalAlignment: Text.AlignHCenter
                                    wrapMode: Text.WordWrap
                                    text: qsTr("Serial Monitor is open in a separate window.")
                                    color: textMuted
                                    font.pixelSize: 12
                                }
                            }

                            // Panel 2: Native C++ Multi-Channel / 2D XY / 3D XYZ Serial Plotter
                            SerialPlotterPane {
                                visible: activeBottomTab === 2 && !plotterPoppedOut
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                            }

                            Rectangle {
                                visible: activeBottomTab === 2 && plotterPoppedOut
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                color: bgInput
                                Text {
                                    anchors.centerIn: parent
                                    width: Math.max(120, parent.width - 32)
                                    horizontalAlignment: Text.AlignHCenter
                                    wrapMode: Text.WordWrap
                                    text: qsTr("Serial Plotter is open in a separate window.")
                                    color: textMuted
                                    font.pixelSize: 12
                                }
                            }
                        }
                    }
                }
            }
        }

        // ------------------------------------------------------------------
        // 3. BOTTOM STATUS BAR (Interactive Pro Studio Footer Strip)
        // ------------------------------------------------------------------
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 26
            color: backend.busy ? theme.accent : bgChrome

            Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: borderCol }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                spacing: 14

                Rectangle {
                    visible: backend.busy
                    width: 64
                    height: 6
                    radius: 3
                    color: "#22000000"
                    clip: true
                    Rectangle {
                        id: statusSweep
                        visible: backend.progressPercent < 0
                        width: 22
                        height: 6
                        radius: 3
                        color: theme.accentForeground
                        NumberAnimation on x {
                            running: backend.busy && backend.progressPercent < 0
                            loops: Animation.Infinite
                            from: -statusSweep.width
                            to: 64
                            duration: 850
                            easing.type: Easing.InOutSine
                        }
                    }
                    Rectangle {
                        visible: backend.progressPercent >= 0
                        x: 0
                        height: 6
                        radius: 3
                        width: 64 * (Math.max(0, Math.min(100, backend.progressPercent)) / 100.0)
                        color: theme.accentForeground
                        Behavior on width {
                            NumberAnimation { duration: 140 }
                        }
                    }
                }

                Text {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 30
                    text: backend.busy && backend.progressPercent >= 0
                          ? qsTr("%1 (%2%)").arg(backend.statusText).arg(backend.progressPercent)
                          : backend.statusText
                    color: backend.busy ? theme.accentForeground : textSecondary
                    font.pixelSize: 11
                    elide: Text.ElideRight
                }

                // Live Dlang (-betterC) Background Semantic Diagnostics Indicator
                Rectangle {
                    visible: backend.projectLoaded && backend.diagnosticCount > 0 && win.width >= 580
                    implicitWidth: diagStatusTxt.implicitWidth + 12
                    implicitHeight: 19
                    radius: 3
                    color: backend.busy ? "#22000000" : Qt.rgba(errColor.r, errColor.g, errColor.b, 0.16)
                    border.color: backend.busy ? theme.accentForeground : errColor
                    border.width: 1
                    Text {
                        id: diagStatusTxt
                        anchors.centerIn: parent
                        text: qsTr("● %1 Issue(s)").arg(backend.diagnosticCount)
                        color: backend.busy ? theme.accentForeground : errColor
                        font.family: "monospace"
                        font.pixelSize: 10
                        font.bold: true
                    }
                    HoverHandler { id: diagStatusHover }
                    ToolTip.visible: diagStatusHover.hovered
                    ToolTip.text: {
                        var list = backend.editorDiagnostics
                        if (!list || list.length === 0) return ""
                        var first = list[0]
                        return qsTr("Line %1: %2 (Click to jump)").arg(first.line).arg(first.message)
                    }
                    ToolTip.delay: 200
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            var list = backend.editorDiagnostics
                            if (list && list.length > 0) {
                                jumpToLineCol(list[0].line, list[0].col)
                            }
                        }
                    }
                }

                // Live Symbol Signature & F1 Docs Pill at Cursor
                Rectangle {
                    visible: backend.projectLoaded && !showingLibCard && activeSymbolInfo && activeSymbolInfo.signature !== undefined && activeSymbolInfo.signature.length > 0 && win.width >= 880
                    implicitWidth: Math.min(260, symStatusTxt.implicitWidth + 12)
                    implicitHeight: 19
                    radius: 3
                    clip: true
                    color: symStatusHover.hovered ? bgHover : "transparent"
                    Text {
                        id: symStatusTxt
                        anchors.centerIn: parent
                        width: Math.min(248, implicitWidth)
                        elide: Text.ElideRight
                        text: activeSymbolInfo && activeSymbolInfo.signature ? activeSymbolInfo.signature : ""
                        color: backend.busy ? theme.accentForeground : theme.accent
                        font.family: "monospace"
                        font.pixelSize: 10
                    }
                    HoverHandler { id: symStatusHover }
                    ToolTip.visible: symStatusHover.hovered
                    ToolTip.text: qsTr("Click (or press F1) to open docs for '%1'").arg(activeSymbolInfo && activeSymbolInfo.name ? activeSymbolInfo.name : "")
                    ToolTip.delay: 200
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (activeSymbolInfo && activeSymbolInfo.anchor) {
                                backend.openDocs(activeSymbolInfo.anchor)
                            }
                        }
                    }
                }

                // Live Cursor Line / Column indicator
                Text {
                    visible: backend.projectLoaded && backend.activeFile.length > 0 && !showingLibCard && win.width >= 660
                    text: qsTr("Ln %1, Col %2").arg(cursorLine).arg(cursorCol)
                    color: backend.busy ? theme.accentForeground : textMuted
                    font.family: "monospace"
                    font.pixelSize: 11
                }

                // Single Authoritative Flash & RAM Resource Gauges
                Item {
                    visible: backend.projectLoaded
                    Layout.preferredHeight: 20
                    implicitWidth: statusResRow.implicitWidth

                    RowLayout {
                        id: statusResRow
                        anchors.centerIn: parent
                        spacing: 10

                        RowLayout {
                            spacing: 5
                            Text {
                                text: "Flash"
                                color: backend.busy ? theme.accentForeground : textMuted
                                font.pixelSize: 11
                            }
                            Rectangle {
                                visible: backend.flashPercent >= 0 && win.width >= 620
                                width: 34; height: 5; radius: 2
                                color: backend.busy ? "#33000000" : bgHover
                                Rectangle {
                                    height: parent.height; radius: 2
                                    width: parent.width * (Math.max(0, Math.min(100, backend.flashPercent)) / 100.0)
                                    color: memColor(backend.flashPercent, backend.busy)
                                }
                            }
                            Text {
                                text: backend.flashPercent >= 0 ? (backend.flashPercent + "%") : "--"
                                color: memColor(backend.flashPercent, backend.busy)
                                font.pixelSize: 11
                                font.bold: backend.flashPercent >= 0
                                font.family: "monospace"
                            }
                        }

                        RowLayout {
                            spacing: 5
                            Text {
                                text: "RAM"
                                color: backend.busy ? theme.accentForeground : textMuted
                                font.pixelSize: 11
                            }
                            Rectangle {
                                visible: backend.ramPercent >= 0 && win.width >= 620
                                width: 34; height: 5; radius: 2
                                color: backend.busy ? "#33000000" : bgHover
                                Rectangle {
                                    height: parent.height; radius: 2
                                    width: parent.width * (Math.max(0, Math.min(100, backend.ramPercent)) / 100.0)
                                    color: memColor(backend.ramPercent, backend.busy)
                                }
                            }
                            Text {
                                text: backend.ramPercent >= 0 ? (backend.ramPercent + "%") : "--"
                                color: memColor(backend.ramPercent, backend.busy)
                                font.pixelSize: 11
                                font.bold: backend.ramPercent >= 0
                                font.family: "monospace"
                            }
                        }
                    }

                    HoverHandler { id: statusResHover }
                    ToolTip.visible: statusResHover.hovered
                    ToolTip.text: memTooltip()
                    ToolTip.delay: 250
                }

                // Clickable Baud Rate selector pill
                Rectangle {
                    visible: backend.projectLoaded && win.width >= 540
                    implicitWidth: baudStatusTxt.implicitWidth + 10
                    implicitHeight: 19
                    radius: 3
                    color: baudStatusHover.hovered ? bgHover : "transparent"
                    Text {
                        id: baudStatusTxt
                        anchors.centerIn: parent
                        text: backend.baud + " baud"
                        color: backend.busy ? theme.accentForeground : (baudStatusHover.hovered ? textPrimary : textMuted)
                        font.family: "monospace"
                        font.pixelSize: 11
                    }
                    HoverHandler { id: baudStatusHover }
                    ToolTip.visible: baudStatusHover.hovered
                    ToolTip.text: qsTr("Click to change project serial baud rate")
                    ToolTip.delay: 300
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: baudPickerMenu.popup(0, -baudPickerMenu.implicitHeight)
                    }
                    Menu {
                        id: baudPickerMenu
                        Repeater {
                            model: [9600, 19200, 38400, 57600, 115200, 230400, 460800, 921600]
                            MenuItem {
                                text: modelData + " baud" + (modelData === backend.baud ? "  ✓" : "")
                                onTriggered: backend.setProjectBaud(modelData)
                            }
                        }
                    }
                }

                // Clickable Theme selector pill
                Rectangle {
                    Layout.maximumWidth: Math.max(90, win.width * 0.28)
                    implicitWidth: Math.min(Layout.maximumWidth, themeStatusTxt.implicitWidth + 10)
                    implicitHeight: 19
                    radius: 3
                    clip: true
                    color: themeStatusHover.hovered ? bgHover : "transparent"
                    Text {
                        id: themeStatusTxt
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: 5
                        anchors.rightMargin: 5
                        horizontalAlignment: Text.AlignHCenter
                        elide: Text.ElideRight
                        text: theme.currentThemeName
                        color: backend.busy ? theme.accentForeground : (themeStatusHover.hovered ? textPrimary : textMuted)
                        font.pixelSize: 11
                    }
                    HoverHandler { id: themeStatusHover }
                    ToolTip.visible: themeStatusHover.hovered
                    ToolTip.text: qsTr("Switch color theme (Ctrl+K Ctrl+T)")
                    ToolTip.delay: 300
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: showThemePicker = !showThemePicker
                    }
                }
            }
        }
    }

    // ----------------------------------------------------------------------
    // POP-OUT SERIAL MONITOR WINDOW
    // ----------------------------------------------------------------------
    Window {
        id: popMonitorWin
        visible: serialPoppedOut
        width: 720
        height: 460
        title: qsTr("Duino Serial Monitor — %1").arg(backend.projectName)
        color: bgInput
        Material.theme: theme.isDark ? Material.Dark : Material.Light
        Material.accent: theme.accent
        Material.roundedScale: theme.radius
        onClosing: serialPoppedOut = false

        ColumnLayout {
            anchors.fill: parent
            spacing: 0
            Material.theme: theme.isDark ? Material.Dark : Material.Light
            Material.accent: theme.accent
            Material.roundedScale: theme.radius

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 42
                color: bgChrome
                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: borderCol }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 8
                    Text {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: backend.monitorRunning ? qsTr("Connected (%1 baud)").arg(backend.baud) : qsTr("Disconnected")
                        color: backend.monitorRunning ? okColor : textMuted
                        font.pixelSize: 12
                    }
                    Item { Layout.fillWidth: true }
                    CheckBox {
                        text: qsTr("Auto-scroll")
                        checked: autoScrollSerial
                        font.pixelSize: 11
                        topPadding: 0
                        bottomPadding: 0
                        implicitHeight: 28
                        Layout.preferredHeight: 28
                        Layout.alignment: Qt.AlignVCenter
                        onToggled: autoScrollSerial = checked
                    }
                    Button {
                        text: backend.monitorRunning ? qsTr("Stop") : qsTr("Start")
                        highlighted: !backend.monitorRunning
                        font.pixelSize: 11
                        topInset: 0
                        bottomInset: 0
                        topPadding: 0
                        bottomPadding: 0
                        leftPadding: 12
                        rightPadding: 12
                        Layout.preferredHeight: 28
                        Layout.alignment: Qt.AlignVCenter
                        onClicked: backend.toggleMonitor()
                    }
                    Button {
                        text: qsTr("Clear")
                        flat: true
                        font.pixelSize: 11
                        topInset: 0
                        bottomInset: 0
                        topPadding: 0
                        bottomPadding: 0
                        Layout.preferredHeight: 28
                        Layout.alignment: Qt.AlignVCenter
                        onClicked: backend.clearSerialLog()
                    }
                    Button {
                        text: "✕"
                        flat: true
                        font.pixelSize: 12
                        topInset: 0
                        bottomInset: 0
                        topPadding: 0
                        bottomPadding: 0
                        leftPadding: 8
                        rightPadding: 8
                        Layout.preferredHeight: 28
                        Layout.alignment: Qt.AlignVCenter
                        onClicked: serialPoppedOut = false
                    }
                }
            }

            SerialLogPane {
                id: popSerialScroll
                Layout.fillWidth: true
                Layout.fillHeight: true
                autoScroll: autoScrollSerial
                placeholderText: backend.monitorRunning
                                 ? qsTr("Listening at %1 baud...").arg(backend.baud)
                                 : qsTr("Serial Monitor stopped. Click Start to connect.")
            }
        }
    }

    // ----------------------------------------------------------------------
    // POP-OUT SERIAL PLOTTER WINDOW (Oscilloscope / 2D XY / 3D XYZ)
    // ----------------------------------------------------------------------
    Window {
        id: popPlotterWin
        visible: plotterPoppedOut
        width: 860
        height: 520
        title: qsTr("Duino Serial Plotter — %1").arg(backend.projectName)
        color: bgInput
        Material.theme: theme.isDark ? Material.Dark : Material.Light
        Material.accent: theme.accent
        Material.roundedScale: theme.radius
        onClosing: plotterPoppedOut = false

        ColumnLayout {
            anchors.fill: parent
            spacing: 0
            Material.theme: theme.isDark ? Material.Dark : Material.Light
            Material.accent: theme.accent
            Material.roundedScale: theme.radius

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 38
                color: bgChrome
                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: borderCol }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 8
                    Text {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: backend.monitorRunning
                              ? qsTr("Live Serial (%1 baud)").arg(backend.baud)
                              : (backend.plotter.demoRunning ? qsTr("Demo Signal Generator") : qsTr("Monitor Stopped"))
                        color: backend.monitorRunning ? okColor : (backend.plotter.demoRunning ? warnColor : textMuted)
                        font.pixelSize: 12
                        font.bold: true
                    }
                    Item { Layout.fillWidth: true }
                    Button {
                        text: backend.monitorRunning ? qsTr("Stop") : qsTr("Start")
                        highlighted: !backend.monitorRunning
                        font.pixelSize: 11
                        topInset: 0; bottomInset: 0; topPadding: 0; bottomPadding: 0
                        leftPadding: 12; rightPadding: 12
                        Layout.preferredHeight: 26
                        onClicked: backend.toggleMonitor()
                    }
                    Button {
                        text: "✕"
                        flat: true
                        font.pixelSize: 12
                        topInset: 0; bottomInset: 0; topPadding: 0; bottomPadding: 0
                        leftPadding: 8; rightPadding: 8
                        Layout.preferredHeight: 26
                        onClicked: plotterPoppedOut = false
                    }
                }
            }

            SerialPlotterPane {
                Layout.fillWidth: true
                Layout.fillHeight: true
            }
        }
    }

    // ----------------------------------------------------------------------
    // COMMAND PALETTE OVERLAY (Ctrl+Shift+P / Ctrl+P)
    // ----------------------------------------------------------------------
    function filteredCommandPaletteItems() {
        var q = commandPaletteQuery.trim().toLowerCase()
        var items = [
            { category: "Action", label: "Build Firmware", shortcut: "Ctrl+Shift+B", action: "build" },
            { category: "Action", label: "Flash Firmware to Board", shortcut: "F5", action: "flash" },
            { category: "Action", label: "Run Host Unit Tests (duino test)", shortcut: "Ctrl+Shift+T", action: "test" },
            { category: "Action", label: "Simulate Sketch on Host CPU (5 loops)", shortcut: "duino sim", action: "sim" },
            { category: "Action", label: "Format Active Dlang File (duino fmt)", shortcut: "Ctrl+Shift+I", action: "fmt" },
            { category: "Action", label: "ELF Symbol Flash/RAM Size Report (duino size)", shortcut: "duino size", action: "size" },
            { category: "Action", label: "Inspect Generated Assembly / C99 (ASM/C)", shortcut: "", action: "asm" },
            { category: "Action", label: "Export Standalone Arduino Sketch (duino export)", shortcut: "duino export", action: "export" },
            { category: "Action", label: "Open Searchable HTML Documentation Hub", shortcut: "F1", action: "docs" },
            { category: "Action", label: "Go to Symbol Definition at Cursor", shortcut: "F12", action: "def" },
            { category: "Action", label: "Switch Color Theme", shortcut: "Ctrl+K Ctrl+T", action: "theme" },
            { category: "Action", label: "Toggle Serial Monitor", shortcut: "", action: "monitor" },
            { category: "Action", label: "Create New Duino Project", shortcut: "Ctrl+Shift+N", action: "new_proj" },
            { category: "Action", label: "Open Duino Project Folder", shortcut: "", action: "open_proj" }
        ]
        var pFiles = backend.projectFiles || []
        for (var i = 0; i < pFiles.length; ++i) {
            items.push({ category: "File", label: pFiles[i], shortcut: "Open Tab", action: "file", payload: pFiles[i] })
        }
        if (backend.projectLoaded && !showingLibCard && backend.activeFile.endsWith(".d")) {
            var syms = backend.documentOutline(codeArea.text) || []
            for (var j = 0; j < syms.length; ++j) {
                items.push({
                    category: "Symbol",
                    label: syms[j].name + " — " + (syms[j].detail || ""),
                    shortcut: "Ln " + syms[j].line,
                    action: "line",
                    payload: syms[j].line
                })
            }
        }
        if (q.length === 0) return items
        var out = []
        for (var k = 0; k < items.length; ++k) {
            var hay = (items[k].category + " " + items[k].label + " " + items[k].shortcut).toLowerCase()
            if (hay.indexOf(q) >= 0) out.push(items[k])
        }
        return out
    }

    function executeCommandPaletteItem(item) {
        if (!item) return
        showCommandPalette = false
        if (item.action === "build") { bottomPanelVisible = true; activeBottomTab = 0; backend.buildProject() }
        else if (item.action === "flash") { bottomPanelVisible = true; activeBottomTab = 0; backend.requestFlash() }
        else if (item.action === "test") { bottomPanelVisible = true; activeBottomTab = 0; backend.runHostTests() }
        else if (item.action === "sim") { bottomPanelVisible = true; activeBottomTab = 0; backend.runHostSimulation(5) }
        else if (item.action === "fmt") { backend.formatActiveFile() }
        else if (item.action === "size") { bottomPanelVisible = true; activeBottomTab = 0; backend.runSizeAnalysis() }
        else if (item.action === "asm") { backend.openGeneratedCode() }
        else if (item.action === "export") { bottomPanelVisible = true; activeBottomTab = 0; backend.exportProject() }
        else if (item.action === "docs") { backend.openDocs("") }
        else if (item.action === "def") { jumpToDefinitionAtCursor() }
        else if (item.action === "theme") { showThemePicker = true }
        else if (item.action === "monitor") { bottomPanelVisible = true; activeBottomTab = 1; backend.toggleMonitor() }
        else if (item.action === "new_proj") { openNewProjectModal() }
        else if (item.action === "open_proj") { backend.scanAvailableProjects(); showProjectPicker = true }
        else if (item.action === "file") { switchEditorFile(item.payload) }
        else if (item.action === "line") { jumpToLineCol(item.payload, 1) }
    }

    Popup {
        id: commandPalettePopup
        visible: showCommandPalette
        onOpened: {
            cmdPaletteInput.text = commandPaletteQuery
            cmdPaletteInput.forceActiveFocus()
        }
        onClosed: showCommandPalette = false
        anchors.centerIn: Overlay.overlay
        width: Math.min(540, Math.max(320, win.width - 28))
        height: Math.min(420, Math.max(240, win.height - 40))
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        padding: 12
        background: Rectangle {
            color: bgSide
            border.color: theme.accent
            border.width: 1
            radius: Math.min(6, theme.radius)
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 8

            TextField {
                id: cmdPaletteInput
                Layout.fillWidth: true
                placeholderText: qsTr("Type a command, file name, or symbol... (Enter to run · Esc to close)")
                font.pixelSize: 12
                onTextChanged: commandPaletteQuery = text
                onAccepted: {
                    var list = filteredCommandPaletteItems()
                    if (list.length > 0) executeCommandPaletteItem(list[0])
                }
                Keys.onEscapePressed: showCommandPalette = false
            }

            ListView {
                id: cmdPaletteList
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 3
                model: filteredCommandPaletteItems()
                delegate: Rectangle {
                    width: ListView.view.width
                    height: 32
                    radius: Math.min(4, theme.radius)
                    color: cpHover.hovered ? bgHover : bgInput

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        spacing: 8
                        Text {
                            text: modelData.category.toUpperCase()
                            color: modelData.category === "Action" ? theme.accent : (modelData.category === "File" ? theme.syntaxType : theme.syntaxFunc)
                            font.family: "monospace"
                            font.pixelSize: 9
                            font.bold: true
                            Layout.preferredWidth: 48
                        }
                        Text {
                            Layout.fillWidth: true
                            text: modelData.label
                            color: textPrimary
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                        Text {
                            visible: modelData.shortcut.length > 0
                            text: modelData.shortcut
                            color: textMuted
                            font.family: "monospace"
                            font.pixelSize: 10
                        }
                    }
                    HoverHandler { id: cpHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: executeCommandPaletteItem(modelData)
                    }
                }
            }
        }
    }

    // ----------------------------------------------------------------------
    // PROJECT PICKER OVERLAY (VS Code Quick-Open style)
    // ----------------------------------------------------------------------
    FolderDialog {
        id: openProjFolderDialog
        title: qsTr("Select Duino Project Folder")
        onAccepted: {
            var path = selectedFolder.toString().replace(/^file:\/\//, "")
            if (path.length > 0) {
                customPathInput.text = path
                backend.openProject(path)
                showProjectPicker = false
            }
        }
    }

    FolderDialog {
        id: newProjFolderDialog
        title: qsTr("Select Parent Folder for New Duino Project")
        onAccepted: {
            var base = selectedFolder.toString().replace(/^file:\/\//, "")
            if (base.length > 0) {
                var slug = newProjNameInput.text.trim()
                newProjFolderEdited = true
                newProjFolderInput.text = base + "/" + (slug.length > 0 ? slug : "MyDuinoProject")
            }
        }
    }

    Popup {
        id: projectPickerPopup
        visible: showProjectPicker
        onClosed: showProjectPicker = false
        anchors.centerIn: Overlay.overlay
        width: Math.min(480, Math.max(320, win.width - 28))
        height: Math.min(340, Math.max(240, win.height - 40))
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        padding: 16
        background: Rectangle {
            color: bgSide
            border.color: borderCol
            border.width: 1
            radius: Math.min(6, theme.radius)
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 10

            RowLayout {
                Layout.fillWidth: true
                Text {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: qsTr("Open Duino Project")
                    color: textPrimary
                    font.pixelSize: 14
                    font.bold: true
                }
                Item { Layout.fillWidth: true }
                Button {
                    text: qsTr("+ New Project")
                    highlighted: true
                    font.pixelSize: 11
                    topInset: 0
                    bottomInset: 0
                    topPadding: 0
                    bottomPadding: 0
                    leftPadding: 10
                    rightPadding: 10
                    Layout.preferredHeight: 26
                    onClicked: openNewProjectModal()
                }
                Button {
                    text: "✕"
                    flat: true
                    font.pixelSize: 12
                    Layout.preferredHeight: 26
                    onClicked: showProjectPicker = false
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                TextField {
                    id: customPathInput
                    Layout.fillWidth: true
                    placeholderText: qsTr("Enter folder path (e.g. %1/MyProject)").arg(backend.homeDir)
                    text: backend.projectDir
                    font.pixelSize: 12
                    onAccepted: {
                        backend.openProject(customPathInput.text)
                        showProjectPicker = false
                    }
                    Keys.onEscapePressed: showProjectPicker = false
                }
                Button {
                    text: qsTr("Browse...")
                    flat: true
                    onClicked: openProjFolderDialog.open()
                }
                Button {
                    text: qsTr("Open")
                    highlighted: true
                    onClicked: {
                        backend.openProject(customPathInput.text)
                        showProjectPicker = false
                    }
                }
            }

            Text {
                text: qsTr("Detected Projects")
                color: textMuted
                font.pixelSize: 11
                font.bold: true
            }

            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 4
                model: backend.availableProjects
                delegate: Rectangle {
                    width: ListView.view.width
                    height: 40
                    radius: Math.min(4, theme.radius)
                    color: pHover.hovered ? bgHover : bgInput

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        Text { Layout.maximumWidth: 160; elide: Text.ElideRight; text: modelData.name; color: textPrimary; font.pixelSize: 12; font.bold: true }
                        Text { Layout.fillWidth: true; text: modelData.path; color: textMuted; font.pixelSize: 11; elide: Text.ElideLeft }
                    }
                    HoverHandler { id: pHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            backend.openProject(modelData.path)
                            showProjectPicker = false
                        }
                    }
                }
            }
        }
    }

    // ----------------------------------------------------------------------
    // NEW PROJECT MODAL (duino init --json)
    // ----------------------------------------------------------------------
    Popup {
        id: newProjectPopup
        visible: showNewProject
        onClosed: showNewProject = false
        anchors.centerIn: Overlay.overlay
        width: Math.min(560, Math.max(340, win.width - 28))
        height: Math.min(530, Math.max(320, win.height - 40))
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        padding: 18
        background: Rectangle {
            color: bgSide
            border.color: borderCol
            border.width: 1
            radius: Math.min(6, theme.radius)
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 10

            RowLayout {
                Layout.fillWidth: true
                Text {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: qsTr("Create New Duino Project")
                    color: textPrimary
                    font.pixelSize: 15
                    font.bold: true
                }
                Button {
                    text: "✕"
                    flat: true
                    font.pixelSize: 12
                    Layout.preferredHeight: 26
                    onClicked: showNewProject = false
                }
            }

            RowLayout {
                id: newProjFormRow
                Layout.fillWidth: true
                spacing: 10
                ColumnLayout {
                    Layout.preferredWidth: Math.min(180, Math.max(105, newProjFormRow.width * 0.40))
                    spacing: 4
                    Text { text: qsTr("Project Name"); color: textMuted; font.pixelSize: 11; font.bold: true }
                    TextField {
                        id: newProjNameInput
                        Layout.fillWidth: true
                        placeholderText: "MyDuinoProject"
                        font.pixelSize: 12
                        Keys.onEscapePressed: showNewProject = false
                        onTextChanged: {
                            if (!newProjFolderEdited) {
                                var slug = text.trim()
                                newProjFolderInput.text = backend.homeDir + "/" + (slug.length > 0 ? slug : "MyDuinoProject")
                            }
                        }
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 4
                    Text { text: qsTr("Project Folder"); color: textMuted; font.pixelSize: 11; font.bold: true }
                    TextField {
                        id: newProjFolderInput
                        Layout.fillWidth: true
                        font.pixelSize: 12
                        font.family: "monospace"
                        rightPadding: 66
                        Keys.onEscapePressed: showNewProject = false
                        onTextEdited: newProjFolderEdited = true

                        Rectangle {
                            anchors.right: parent.right
                            anchors.rightMargin: 6
                            anchors.verticalCenter: parent.verticalCenter
                            width: browseNewTxt.implicitWidth + 12
                            height: 22
                            radius: 3
                            color: browseNewHover.hovered ? bgHover : bgSide
                            border.color: borderCol
                            border.width: 1
                            Text {
                                id: browseNewTxt
                                anchors.centerIn: parent
                                text: qsTr("Browse...")
                                color: textSecondary
                                font.pixelSize: 10
                                font.bold: true
                            }
                            HoverHandler { id: browseNewHover }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: newProjFolderDialog.open()
                            }
                        }
                    }
                }
            }

            // Starter Template & Dlang Showcase Selector
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4
                RowLayout {
                    Layout.fillWidth: true
                    Text {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: qsTr("Starter Sketch / Dlang Showcase")
                        color: textMuted
                        font.pixelSize: 11
                        font.bold: true
                    }
                    CheckBox {
                        text: qsTr("TL;DR Clean Code")
                        checked: newProjTldrMode
                        font.pixelSize: 10
                        topPadding: 0; bottomPadding: 0
                        implicitHeight: 22
                        Layout.preferredHeight: 22
                        onToggled: newProjTldrMode = checked
                    }
                }
                Flickable {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 36
                    contentWidth: starterTplRow.implicitWidth
                    contentHeight: height
                    flickableDirection: Flickable.HorizontalFlick
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true
                    Row {
                        id: starterTplRow
                        height: parent.height
                        spacing: 6
                        Repeater {
                            model: backend.starterTemplates
                            delegate: Rectangle {
                                readonly property bool picked: selectedStarterSlug === modelData.slug
                                height: 32
                                width: tplChipCol.implicitWidth + 16
                                radius: Math.min(4, theme.radius)
                                color: picked ? bgSelection : (tplHover.hovered ? bgHover : bgInput)
                                border.color: picked ? theme.accent : borderCol
                                border.width: 1
                                Column {
                                    id: tplChipCol
                                    anchors.centerIn: parent
                                    spacing: 1
                                    Text {
                                        text: modelData.title
                                        color: picked ? textPrimary : textSecondary
                                        font.pixelSize: 10
                                        font.bold: picked
                                    }
                                    Text {
                                        text: modelData.badge
                                        color: picked ? theme.accent : textMuted
                                        font.family: "monospace"
                                        font.pixelSize: 9
                                    }
                                }
                                HoverHandler { id: tplHover }
                                ToolTip.visible: tplHover.hovered
                                ToolTip.text: modelData.desc
                                ToolTip.delay: 250
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: selectedStarterSlug = modelData.slug
                                }
                            }
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: qsTr("Target Board")
                    color: textMuted
                    font.pixelSize: 11
                    font.bold: true
                }
                Button {
                    text: qsTr("Connected USB")
                    flat: newProjUseCatalog
                    highlighted: !newProjUseCatalog
                    font.pixelSize: 11
                    topInset: 0; bottomInset: 0; topPadding: 0; bottomPadding: 0
                    leftPadding: 10; rightPadding: 10
                    Layout.preferredHeight: 26
                    onClicked: {
                        newProjUseCatalog = false
                        selectedNewBoard = null
                        backend.detectBoards(false)
                    }
                }
                Button {
                    text: qsTr("Board Catalog")
                    flat: !newProjUseCatalog
                    highlighted: newProjUseCatalog
                    font.pixelSize: 11
                    topInset: 0; bottomInset: 0; topPadding: 0; bottomPadding: 0
                    leftPadding: 10; rightPadding: 10
                    Layout.preferredHeight: 26
                    onClicked: {
                        newProjUseCatalog = true
                        selectedNewBoard = null
                        if (backend.catalogBoards.length === 0) {
                            backend.searchBoardCatalog("esp32")
                        }
                    }
                }
            }

            // Connected USB toolbar or Catalog search bar
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                visible: !newProjUseCatalog
                Text {
                    Layout.fillWidth: true
                    text: backend.detectedBoards.length > 0
                          ? qsTr("Click a board below to lock its MAC / USB Serial ID into duino.sdl.")
                          : qsTr("No USB boards found. Try holding BOOTSEL/BOOT while plugging in (or check your cable/port), then click Refresh — or use Board Catalog.")
                    color: textMuted
                    font.pixelSize: 11
                    wrapMode: Text.WordWrap
                }
                Button {
                    text: backend.busy ? qsTr("Scanning...") : qsTr("Refresh")
                    enabled: !backend.busy
                    font.pixelSize: 11
                    topInset: 0; bottomInset: 0; topPadding: 0; bottomPadding: 0
                    leftPadding: 10; rightPadding: 10
                    Layout.preferredHeight: 26
                    onClicked: backend.detectBoards(false)
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                visible: newProjUseCatalog
                TextField {
                    id: catalogSearchInput
                    Layout.fillWidth: true
                    placeholderText: qsTr("Search board (e.g. esp32s3, uno, pico, esp32c3)")
                    text: "esp32"
                    font.pixelSize: 12
                    Keys.onEscapePressed: showNewProject = false
                    onAccepted: backend.searchBoardCatalog(text)
                }
                Button {
                    text: backend.busy ? qsTr("Searching...") : qsTr("Search")
                    enabled: !backend.busy
                    font.pixelSize: 11
                    topInset: 0; bottomInset: 0; topPadding: 0; bottomPadding: 0
                    leftPadding: 10; rightPadding: 10
                    Layout.preferredHeight: 26
                    onClicked: backend.searchBoardCatalog(catalogSearchInput.text)
                }
            }

            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 4
                model: newProjUseCatalog ? backend.catalogBoards : backend.detectedBoards
                delegate: Rectangle {
                    width: ListView.view.width
                    height: newProjUseCatalog ? 46 : 56
                    radius: Math.min(4, theme.radius)
                    property bool isSelected: selectedNewBoard !== null && (
                        newProjUseCatalog
                        ? (selectedNewBoard.fqbn === modelData.fqbn && selectedNewBoard.name === modelData.name)
                        : (selectedNewBoard.port === modelData.port)
                    )
                    color: isSelected ? bgSelection : (nbHover.hovered ? bgHover : bgInput)
                    border.color: isSelected ? theme.accent : borderCol
                    border.width: 1

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 8
                        spacing: 2
                        RowLayout {
                            Layout.fillWidth: true
                            Text {
                                Layout.fillWidth: true
                                text: newProjUseCatalog ? modelData.name : (modelData.chip || modelData.model || "USB Board")
                                color: textPrimary
                                font.pixelSize: 12
                                font.bold: true
                                elide: Text.ElideRight
                            }
                            Text {
                                visible: !newProjUseCatalog && modelData.hasUserFiles === true
                                text: qsTr("User scripts on flash")
                                color: warnColor
                                font.pixelSize: 10
                                font.bold: true
                            }
                        }
                        Text {
                            Layout.fillWidth: true
                            color: textMuted
                            font.pixelSize: 11
                            font.family: "monospace"
                            elide: Text.ElideRight
                            text: newProjUseCatalog
                                  ? modelData.fqbn
                                  : (modelData.port + " · ID: " + (modelData.mac || modelData.serial || (modelData.vendorId + ":" + modelData.modelId)) + " · " + (modelData.runtime || ""))
                        }
                    }

                    HoverHandler { id: nbHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: selectedNewBoard = modelData
                    }
                }
            }

            Text {
                visible: backend.initError.length > 0
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: errColor
                font.pixelSize: 11
                text: backend.initError
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 10
                Item { Layout.fillWidth: true }
                Button {
                    text: qsTr("Cancel")
                    flat: true
                    onClicked: showNewProject = false
                }
                Button {
                    text: backend.busy ? qsTr("Creating...") : qsTr("Create Project")
                    highlighted: true
                    enabled: !backend.busy && selectedNewBoard !== null && newProjFolderInput.text.trim().length > 0
                    onClicked: {
                        var projName = newProjNameInput.text.trim()
                        if (newProjUseCatalog) {
                            backend.createProject(
                                newProjFolderInput.text,
                                projName,
                                "",
                                "",
                                selectedNewBoard.fqbn,
                                selectedNewBoard.name,
                                selectedStarterSlug,
                                newProjTldrMode
                            )
                        } else {
                            var hwId = selectedNewBoard.mac || selectedNewBoard.serial || (selectedNewBoard.vendorId + ":" + selectedNewBoard.modelId)
                            backend.createProject(
                                newProjFolderInput.text,
                                projName,
                                selectedNewBoard.port,
                                hwId,
                                selectedNewBoard.fqbn || "",
                                selectedNewBoard.chip || "",
                                selectedStarterSlug,
                                newProjTldrMode
                            )
                        }
                    }
                }
            }
        }
    }

    // ----------------------------------------------------------------------
    // THEME SELECTOR MODAL (Ctrl+K Ctrl+T — F18 / F19 / F20 + VS Code / Zed Import)
    // ----------------------------------------------------------------------
    FileDialog {
        id: themeImportDialog
        title: qsTr("Import VS Code or Zed Theme (.json)")
        nameFilters: [qsTr("Theme JSON files (*.json)"), qsTr("All files (*)")]
        onAccepted: {
            const imported = theme.importThemeFile(selectedFile.toString())
            if (imported.length > 0) {
                themeImportNotice = "Imported & applied: " + imported
            } else {
                themeImportNotice = ""
            }
        }
    }

    function filteredThemes() {
        const all = theme.availableThemes || []
        const q = themeSearchQuery.trim().toLowerCase()
        const out = []
        for (let i = 0; i < all.length; ++i) {
            const t = all[i]
            if (themeModeFilter === "Dark" && !t.isDark) continue
            if (themeModeFilter === "Light" && t.isDark) continue
            if (themeModeFilter === "Imported" && !t.removable) continue
            if (q.length > 0) {
                const hay = (t.name + " " + t.description + " " + t.source).toLowerCase()
                if (hay.indexOf(q) < 0) continue
            }
            out.push(t)
        }
        return out
    }

    Popup {
        id: themePickerPopup
        visible: showThemePicker
        onClosed: {
            showThemePicker = false
            themeImportNotice = ""
        }
        anchors.centerIn: Overlay.overlay
        width: Math.min(560, Math.max(340, win.width - 28))
        height: Math.min(540, Math.max(320, win.height - 40))
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        padding: 16
        background: Rectangle {
            color: bgSide
            border.color: borderCol
            border.width: 1
            radius: Math.min(6, theme.radius)
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 10

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Select Color Theme")
                        color: textPrimary
                        font.pixelSize: 15
                        font.bold: true
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Ctrl+K Ctrl+T · Supports VS Code & Zed .json")
                        color: textMuted
                        font.pixelSize: 11
                        elide: Text.ElideRight
                    }
                }
                Rectangle {
                    implicitWidth: importBtnText.implicitWidth + 16
                    implicitHeight: 28
                    radius: Math.min(4, theme.radius)
                    color: importBtnHover.hovered ? bgHover : bgInput
                    border.color: theme.accent
                    border.width: 1
                    Text {
                        id: importBtnText
                        anchors.centerIn: parent
                        text: qsTr("+ Import .json")
                        color: textPrimary
                        font.pixelSize: 11
                        font.bold: true
                    }
                    HoverHandler { id: importBtnHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: themeImportDialog.open()
                    }
                }
                Rectangle {
                    implicitWidth: 28
                    implicitHeight: 28
                    radius: Math.min(4, theme.radius)
                    color: closeThemeHover.hovered ? bgHover : "transparent"
                    Text {
                        anchors.centerIn: parent
                        text: "✕"
                        color: textSecondary
                        font.pixelSize: 12
                    }
                    HoverHandler { id: closeThemeHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: showThemePicker = false
                    }
                }
            }

            // Search bar + filter pills stacked cleanly so narrow tiled windows never clip
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6

                TextField {
                    id: themeSearchField
                    Layout.fillWidth: true
                    Layout.preferredHeight: 32
                    placeholderText: qsTr("Filter themes (Catppuccin, Tokyo Night, Nord, Arduino…)")
                    text: themeSearchQuery
                    font.pixelSize: 12
                    color: textPrimary
                    placeholderTextColor: textMuted
                    verticalAlignment: TextInput.AlignVCenter
                    topPadding: 4
                    bottomPadding: 4
                    leftPadding: 10
                    rightPadding: 10
                    topInset: 0; bottomInset: 0; leftInset: 0; rightInset: 0
                    onTextChanged: themeSearchQuery = text
                    background: Rectangle {
                        color: bgInput
                        border.color: themeSearchField.activeFocus ? theme.accent : borderCol
                        border.width: 1
                        radius: Math.min(4, theme.radius)
                    }
                }

                Flow {
                    Layout.fillWidth: true
                    spacing: 6
                    Repeater {
                        model: ["All", "Dark", "Light", "Imported"]
                        delegate: Rectangle {
                            property bool active: themeModeFilter === modelData
                            width: filterLbl.implicitWidth + 16
                            height: 26
                            radius: Math.min(4, theme.radius)
                            color: active ? theme.accent : (fpHover.hovered ? bgHover : bgInput)
                            border.color: active ? theme.accent : borderCol
                            border.width: 1
                            Text {
                                id: filterLbl
                                anchors.centerIn: parent
                                text: modelData
                                color: active ? theme.accentForeground : textSecondary
                                font.pixelSize: 11
                                font.bold: active
                            }
                            HoverHandler { id: fpHover }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: themeModeFilter = modelData
                            }
                        }
                    }
                }
            }

            // Import feedback / error banner
            Rectangle {
                Layout.fillWidth: true
                visible: themeImportNotice.length > 0 || theme.lastImportError.length > 0
                implicitHeight: importMsgText.implicitHeight + 10
                radius: Math.min(4, theme.radius)
                color: theme.lastImportError.length > 0 ? bgInput : bgSelection
                border.color: theme.lastImportError.length > 0 ? errColor : okColor
                border.width: 1
                Text {
                    id: importMsgText
                    anchors.fill: parent
                    anchors.margins: 5
                    text: theme.lastImportError.length > 0 ? theme.lastImportError : themeImportNotice
                    color: theme.lastImportError.length > 0 ? errColor : okColor
                    font.pixelSize: 11
                    wrapMode: Text.WordWrap
                }
            }

            ListView {
                id: themeListView
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 6
                model: filteredThemes()
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                delegate: Rectangle {
                    property bool isCurrent: theme.currentThemeId === modelData.id
                    width: ListView.view.width - 6
                    height: 58
                    radius: Math.min(5, theme.radius)
                    color: isCurrent ? bgSelection : (thHover.hovered ? bgHover : bgInput)
                    border.color: isCurrent ? theme.accent : borderCol
                    border.width: isCurrent ? 2 : 1

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 12

                        // Theme Color Swatch Preview
                        Rectangle {
                            width: 42; height: 32; radius: 4
                            color: modelData.bgBase
                            border.color: borderCol
                            border.width: 1
                            Row {
                                anchors.centerIn: parent
                                spacing: 3
                                Rectangle { width: 8; height: 14; radius: 2; color: modelData.accent }
                                Rectangle { width: 8; height: 14; radius: 2; color: modelData.kwFlow }
                                Rectangle { width: 8; height: 14; radius: 2; color: modelData.func }
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 0
                            spacing: 2
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6
                                Text {
                                    Layout.fillWidth: true
                                    Layout.maximumWidth: implicitWidth
                                    elide: Text.ElideRight
                                    text: modelData.name
                                    color: textPrimary
                                    font.pixelSize: 13
                                    font.bold: true
                                }
                                Rectangle {
                                    radius: 3
                                    color: modelData.isDark ? "#27272e" : "#e5e7eb"
                                    implicitWidth: modeTag.implicitWidth + 8
                                    implicitHeight: 16
                                    Text {
                                        id: modeTag
                                        anchors.centerIn: parent
                                        text: modelData.isDark ? "DARK" : "LIGHT"
                                        color: modelData.isDark ? "#c4c4cc" : "#3f3f46"
                                        font.pixelSize: 9
                                        font.bold: true
                                    }
                                }
                                Rectangle {
                                    visible: modelData.source !== "Built-in"
                                    radius: 3
                                    color: modelData.source === "Omarchy" ? theme.accent : bgSubheader
                                    border.color: borderCol
                                    border.width: modelData.source === "Omarchy" ? 0 : 1
                                    implicitWidth: srcTag.implicitWidth + 8
                                    implicitHeight: 16
                                    Text {
                                        id: srcTag
                                        anchors.centerIn: parent
                                        text: modelData.source === "Omarchy" ? "LIVE" : modelData.source.toUpperCase()
                                        color: modelData.source === "Omarchy" ? theme.accentForeground : textSecondary
                                        font.pixelSize: 9
                                        font.bold: true
                                    }
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: modelData.description
                                color: textMuted
                                font.pixelSize: 11
                                elide: Text.ElideRight
                            }
                        }

                        Button {
                            visible: !!modelData.removable
                            text: "✕"
                            flat: true
                            font.pixelSize: 11
                            Layout.preferredWidth: 26
                            Layout.preferredHeight: 26
                            ToolTip.visible: hovered
                            ToolTip.text: qsTr("Remove imported theme")
                            onClicked: theme.removeCustomTheme(modelData.id)
                        }

                        Text {
                            visible: isCurrent
                            text: "✓"
                            color: theme.accent
                            font.pixelSize: 16
                            font.bold: true
                        }
                    }

                    HoverHandler { id: thHover }
                    MouseArea {
                        anchors.fill: parent
                        anchors.rightMargin: modelData.removable ? 36 : 0
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            theme.selectTheme(modelData.id)
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Text {
                    Layout.fillWidth: true
                    text: qsTr("Showing %1 of %2 themes · Drop .json files in %3")
                        .arg(themeListView.count)
                        .arg((theme.availableThemes || []).length)
                        .arg(theme.customThemesDir)
                    color: textMuted
                    font.pixelSize: 10
                    elide: Text.ElideMiddle
                }
            }
        }
    }

    // ----------------------------------------------------------------------
    // FLOATING HARDWARE MINI-PIC PREVIEW CARD (Hover in LIBS Sidebar)
    // ----------------------------------------------------------------------
    Rectangle {
        id: libHoverPreview
        visible: showModulePhotos && activeSideTab === 2 && sideBarVisible && hoveredLibItem !== null
        z: 250
        x: 48 + sideBar.width + 8
        y: Math.max(50, Math.min(win.height - height - 34, hoveredLibY - 16))
        width: 224
        height: libPreviewCol.implicitHeight + 18
        radius: Math.min(6, theme.radius + 1)
        color: bgSide
        border.color: theme.accent
        border.width: 1

        ColumnLayout {
            id: libPreviewCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 9
            spacing: 7

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 146
                radius: Math.min(4, theme.radius)
                color: bgInput
                border.color: borderCol
                clip: true

                Image {
                    anchors.fill: parent
                    anchors.margins: 1
                    source: hoveredLibItem && hoveredLibItem.image ? hoveredLibItem.image : "qrc:/assets/modules/generic.jpg"
                    fillMode: Image.PreserveAspectCrop
                    smooth: true
                    asynchronous: true
                }
            }

            Text {
                Layout.fillWidth: true
                text: hoveredLibItem ? (hoveredLibItem.clean_name || hoveredLibItem.name || "") : ""
                color: textPrimary
                font.pixelSize: 12
                font.bold: true
                elide: Text.ElideRight
            }

            Text {
                Layout.fillWidth: true
                text: hoveredLibItem ? (hoveredLibItem.description || "") : ""
                color: textSecondary
                font.pixelSize: 10
                wrapMode: Text.WordWrap
                maximumLineCount: 2
                elide: Text.ElideRight
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 6
                Text {
                    text: hoveredLibItem ? (hoveredLibItem.protocol || "Arduino C++") : ""
                    color: theme.accent
                    font.pixelSize: 10
                    font.bold: true
                    font.family: "monospace"
                }
                Text { text: "·"; color: textMuted; font.pixelSize: 10 }
                Text {
                    Layout.fillWidth: true
                    text: hoveredLibItem ? (hoveredLibItem.voltage || "3.3V - 5V") : ""
                    color: (hoveredLibItem && hoveredLibItem.voltage && hoveredLibItem.voltage.indexOf("ONLY") >= 0) ? warnColor : textMuted
                    font.pixelSize: 10
                    font.family: "monospace"
                    elide: Text.ElideRight
                }
            }
        }
    }

    // ----------------------------------------------------------------------
    // ESP32 PARTITION OVERFLOW CONFIRMATION MODAL
    // ----------------------------------------------------------------------
    Popup {
        id: partitionOverflowPopup
        visible: backend.partitionOverflowPending
        onClosed: backend.dismissPartitionOverflow()
        anchors.centerIn: Overlay.overlay
        width: Math.min(490, Math.max(320, win.width - 28))
        height: Math.min(partitionOverflowCol.implicitHeight + 36, Math.max(220, win.height - 40))
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        padding: 18
        background: Rectangle {
            color: bgSide
            border.color: warnColor
            border.width: 1
            radius: Math.min(6, theme.radius)
        }

        ColumnLayout {
            id: partitionOverflowCol
            anchors.left: parent.left
            anchors.right: parent.right
            spacing: 12

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Rectangle {
                    width: 10; height: 10; radius: 5
                    color: warnColor
                }
                Text {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: qsTr("ESP32 App Partition Overflow")
                    color: textPrimary
                    font.pixelSize: 15
                    font.bold: true
                }
                Button {
                    text: "✕"
                    flat: true
                    font.pixelSize: 12
                    Layout.preferredHeight: 26
                    onClicked: backend.dismissPartitionOverflow()
                }
            }

            Text {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: textSecondary
                font.pixelSize: 12
                text: qsTr("Your compiled firmware exceeds the default 1.2 MB ESP32 app partition (which reserves Flash space for OTA firmware updates). Switching to the 3 MB 'huge_app' partition gives your sketch more room without changing your code.")
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: fqbnPreviewCol.implicitHeight + 16
                radius: Math.min(4, theme.radius)
                color: bgInput
                border.color: borderCol

                ColumnLayout {
                    id: fqbnPreviewCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 8
                    spacing: 4
                    Text {
                        text: qsTr("PROPOSED TARGET FQBN")
                        color: textMuted
                        font.pixelSize: 9
                        font.bold: true
                        font.letterSpacing: 0.7
                    }
                    Text {
                        Layout.fillWidth: true
                        text: backend.partitionSuggestedFqbn
                        color: theme.accent
                        font.pixelSize: 11
                        font.family: "monospace"
                        wrapMode: Text.WrapAnywhere
                    }
                }
            }

            Flow {
                Layout.fillWidth: true
                Layout.topMargin: 4
                layoutDirection: Qt.RightToLeft
                spacing: 10
                Button {
                    text: backend.partitionOverflowWasFlash
                          ? qsTr("Switch to 3MB & Flash")
                          : qsTr("Switch to 3MB & Build")
                    highlighted: true
                    onClicked: backend.confirmSwitchHugeAppPartition()
                }
                Button {
                    text: qsTr("Cancel")
                    flat: true
                    onClicked: backend.dismissPartitionOverflow()
                }
            }
        }
    }
}
