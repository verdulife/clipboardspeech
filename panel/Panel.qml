import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Bar icon plus settings panel for Clipboard Speech.
//
// This panel is a thin client of the script: it reads `state`, asks `voices`
// for a language, and writes through `set`. The script owns settings.conf,
// the Speechify API and the token; nothing here touches the network or writes
// a file. After every `set` the panel re-reads `state` instead of assuming
// the write landed.
Panel {
  id: root

  moduleName: "clipboardspeech"
  manageIpc: false

  // Declared in manifest.json (barWidget.defaults and barWidget.schema), so
  // shell.json can point this widget at another checkout.
  // No absolute path is shipped: the setting wins, and the default is the layout the
  // README recommends, so a fresh clone works without editing anything.
  readonly property string scriptPath: {
    var configured = String(setting("scriptPath", ""))
    if (configured !== "") return configured
    return Quickshell.env("HOME") + "/Projects/clipboard-speech/clipboard-speech"
  }
  // The bar sizes a widget by its implicit size; without these it gets 0x0 and
  // the icon is laid out into nothing (an invisible slot in the bar).
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // bar.foreground is only the theme's foreground; bar.barForeground is the one that
  // accounts for a transparent or image-backed bar, which is what the built-in
  // widgets use (ActiveWindow.qml:38). Using the wrong one pins the icon to white.
  // Bar icon colour: bar.barForeground follows the bar (theme, transparency, image).
  readonly property color foreground: bar ? bar.barForeground : Commons.Color.foreground
  // Panel text colour: the popup has its own background, so it must NOT follow the
  // bar. popups.text is what the kit uses for panel content and is themed apart.
  readonly property color popupText: Commons.Color.popups.text
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent

  // The last `state` snapshot, and the voice catalogue of the locale on
  // screen. `catalogueLocale` is empty while those voices are the ones
  // `state` ships, which are already filtered to the current voice's language.
  property var snapshot: null
  property var localeOptions: []
  property var voiceOptions: []
  property string catalogueLocale: ""
  property string lastError: ""
  // Token form: hidden until the key button is pressed. The value never leaves
  // the panel except through the script's stdin.
  property bool tokenOpen: false
  property string tokenStatus: ""
  // One command at a time: a Process cannot be started while it is running,
  // and a `set` must not overtake the `state` that follows it.
  property var queue: []

  readonly property var prefs: snapshot && snapshot.settings ? snapshot.settings : ({})
  readonly property var quota: snapshot && snapshot.quota ? snapshot.quota : ({})
  readonly property bool playing: snapshot ? snapshot.playing === true : false
  readonly property bool tokenConfigured: snapshot ? snapshot.tokenConfigured === true : false
  readonly property var keybinds: snapshot && snapshot.keys ? snapshot.keys : ({})
  // The summary needs a local agent CLI; when there is none the switch is disabled
  // and says why, instead of failing silently after the press.
  readonly property bool summaryAvailable: !!(snapshot && snapshot.summaryEngine && snapshot.summaryEngine.available)
  readonly property string summaryReason: (snapshot && snapshot.summaryEngine && snapshot.summaryEngine.reason)
    ? String(snapshot.summaryEngine.reason) : "sin motor de resumen"
  property string keyStatus: ""
  readonly property string currentVoiceId: root.prefs.voice ? String(root.prefs.voice) : ""
  readonly property var currentVoice: root.voiceById(root.snapshot, root.currentVoiceId)
  readonly property string currentLocale: root.localeOf(root.snapshot)

  // Quota and playback, in the language of the panel's other text.
  readonly property string statusLine: {
    if (!root.snapshot) return "Leyendo el estado…"
    var used = root.groupDigits(root.quota.used)
    var cap = root.groupDigits(root.quota.cap)
    return "Cuota: " + used + " / " + cap + " caracteres · "
      + (root.playing ? "Reproduciendo" : "Parado")
  }

  // ------------------------------------------------------------- snapshot --

  function localeOf(snap) {
    var prefs = snap && snap.settings ? snap.settings : ({})
    var language = prefs.language ? String(prefs.language) : ""
    if (language !== "") return language
    var voice = root.voiceById(snap, prefs.voice ? String(prefs.voice) : "")
    return voice && voice.locale ? String(voice.locale) : ""
  }

  function voiceById(snap, id) {
    if (!id || !snap || !Array.isArray(snap.voices)) return null
    for (var i = 0; i < snap.voices.length; i++) {
      var voice = snap.voices[i]
      if (voice && String(voice.id) === id) return voice
    }
    return null
  }

  function stringList(value) {
    var out = []
    if (!Array.isArray(value)) return out
    for (var i = 0; i < value.length; i++) out.push(String(value[i]))
    return out
  }

  // [{id, name, locale}] as the script sends it, into Dropdown options.
  function voiceList(value) {
    var out = []
    if (!Array.isArray(value)) return out
    for (var i = 0; i < value.length; i++) {
      var voice = value[i]
      if (!voice || !voice.id) continue
      var name = voice.name ? String(voice.name) : String(voice.id)
      var locale = voice.locale ? String(voice.locale) : ""
      out.push({ value: String(voice.id), label: locale !== "" ? locale + " · " + name : name })
    }
    return out
  }

  // "1,25×" — the panel's text is Spanish, so the decimal separator is a comma.
  function formatSpeed(value) {
    return Number(value).toFixed(2).replace(".", ",") + "×"
  }

  function groupDigits(value) {
    var digits = String(Math.round(Number(value) || 0))
    var out = ""
    for (var i = 0; i < digits.length; i++) {
      out += digits.charAt(i)
      var fromEnd = digits.length - i - 1
      if (fromEnd > 0 && fromEnd % 3 === 0) out += "."
    }
    return out
  }

  // ------------------------------------------------------------- commands --

  function request(args) {
    root.queue.push(args)
    root.pump()
  }

  // Coalesce: a queued or running `state` already answers this call.
  function refreshState() {
    var last = root.queue.length > 0 ? root.queue[root.queue.length - 1] : null
    if (last && last[0] === "state") return
    if (commandProcess.running && commandProcess.callArgs[0] === "state") return
    root.request(["state"])
  }

  function pump() {
    if (commandProcess.running || root.queue.length === 0) return
    var args = root.queue.shift()
    commandProcess.callArgs = args
    // The script is a bash executable with a shebang, not a Python helper: run it directly.
    commandProcess.command = [root.scriptPath].concat(args)
    commandProcess.running = true
  }

  function loadVoices(locale) {
    var language = String(locale || "")
    if (language === "") return
    root.catalogueLocale = language
    root.request(["voices", language])
  }

  function setSummary(enabled) {
    root.request(["set", "summary", enabled ? "on" : "off"])
  }

  function saveKey(action, value) {
    if (keyProcess.running) return
    keyProcess.callAction = action
    keyProcess.callChord = String(value || "")
    root.keyStatus = "Guardando…"
    keyProcess.running = true
  }

  function saveToken(value) {
    var tok = String(value || "").trim()
    if (tok === "") { root.tokenStatus = "Token vacío"; return }
    if (tokenProcess.running || commandProcess.running) return
    root.tokenStatus = "Comprobando…"
    tokenProcess.secret = tok
    tokenProcess.running = true
  }

  function setSpeed(value) {
    // The slider is continuous; `set speed` takes 0.5..2.0 in steps of 0.05.
    var steps = Math.round(Number(value) * 20)
    steps = Math.max(10, Math.min(40, steps))
    root.request(["set", "speed", (steps / 20).toFixed(2)])
  }

  function setVoice(id) {
    var voiceId = String(id || "")
    if (voiceId === "") return
    root.request(["set", "voice", voiceId])
  }

  function applyState(text) {
    var parsed = null
    try {
      parsed = JSON.parse(String(text))
    } catch (error) {
      root.lastError = "No pude leer el estado del script."
      return
    }
    if (!parsed || parsed.ok !== true) {
      root.lastError = "El script devolvió un estado inválido."
      return
    }

    root.snapshot = parsed
    root.localeOptions = root.stringList(parsed.locales)
    var locale = root.localeOf(parsed)
    if (root.catalogueLocale === "" || root.catalogueLocale === locale) {
      root.voiceOptions = root.voiceList(parsed.voices)
      localeSelect.value = locale
    }

    var prefs = parsed.settings ? parsed.settings : ({})
    var speed = prefs.speed !== undefined && prefs.speed !== null ? Number(prefs.speed) : 1.0
    summaryToggle.checked = prefs.summary === true
    if (!speedSlider.dragging) {
      speedSlider.value = speed
      speedSlider.liveValue = speed
    }
    voiceSelect.value = prefs.voice ? String(prefs.voice) : ""
  }

  function applyVoices(text) {
    var parsed = null
    try {
      parsed = JSON.parse(String(text))
    } catch (error) {
      root.lastError = "No pude leer las voces del idioma."
      return
    }
    root.voiceOptions = root.voiceList(parsed)
  }

  function togglePanel() {
    root.toggle()
  }

  onOpenedChanged: {
    if (!root.opened) return
    // Every open starts from the script's own state, not from what the last
    // open left in the controls.
    root.catalogueLocale = ""
    root.refreshState()
  }

  Component.onCompleted: root.refreshState()

  Process {
    id: commandProcess
    property var callArgs: []
    stdout: StdioCollector {
      id: commandStdout
      waitForEnd: true
    }
    stderr: StdioCollector {
      id: commandStderr
      waitForEnd: true
    }
    onExited: function(exitCode) {
      var args = commandProcess.callArgs
      var output = String(commandStdout.text || "")
      var failure = String(commandStderr.text || "").trim()
      if (exitCode !== 0) {
        root.lastError = failure !== "" ? failure : "El script falló con el código " + exitCode + "."
      } else if (args[0] === "state") {
        root.applyState(output)
      } else {
        if (args[0] === "voices") root.applyVoices(output)
        // A command we sent was accepted, so an older complaint is stale.
        root.lastError = ""
      }
      commandProcess.callArgs = []
      // The script writes settings.conf: read it back rather than trusting
      // the value we just asked for.
      if (args[0] === "set") root.request(["state"])
      root.pump()
    }
  }

  // The token goes in through stdin, so it never appears in the process list.
  Process {
    id: tokenProcess
    property string secret: ""
    stdinEnabled: true
    command: [root.scriptPath, "set-token"]
    stdout: StdioCollector { id: tokenOut; waitForEnd: true }
    stderr: StdioCollector { id: tokenErr; waitForEnd: true }
    // Same idiom as network/Panel.qml: the secret goes over stdin, never argv.
    onStarted: {
      write(secret + "\n")
      secret = ""
    }
    onExited: function(code) {
      root.tokenStatus = code === 0 ? "Token guardado" : (String(tokenErr.text).trim() || "No se pudo guardar")
      if (code === 0) {
        root.tokenOpen = false
        tokenField.text = ""
        root.refreshState()
      }
      root.pump()
    }
  }

  // Rewrites the bind line in bindings.lua and reloads Hyprland; the script rolls
  // back on any config error and rejects combos another bind already owns.
  Process {
    id: keyProcess
    property string callAction: ""
    property string callChord: ""
    command: [root.scriptPath, "set-key", callAction, callChord]
    stdout: StdioCollector { id: keyOut; waitForEnd: true }
    stderr: StdioCollector { id: keyErr; waitForEnd: true }
    onExited: function(code) {
      root.keyStatus = code === 0
        ? String(keyOut.text).trim()
        : (String(keyErr.text).trim() || "No se pudo guardar")
      if (code === 0) root.refreshState()
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // The logo is single-ink, so it is painted as the bar's foreground through its
    // own alpha: it follows light/dark themes exactly like the rest of the bar.
    // A plain Image would keep the file's baked-in black fill and vanish on dark.
    // Going through iconComponent (not `text`) also fixes the spacing: the button
    // reserves the icon canvas and centres the painted bounds, instead of fitting
    // a glyph's ink, which left a white gap around the mark.
    iconComponent: Component {
      Item {
        Image {
          id: logo
          anchors.fill: parent
          fillMode: Image.PreserveAspectFit
          source: Qt.resolvedUrl("logo.svg")
          sourceSize.width: Math.round(Math.min(width, height) * Screen.devicePixelRatio)
          sourceSize.height: Math.round(Math.min(width, height) * Screen.devicePixelRatio)
          // Hidden but rendered to a texture, so the mask below can sample it.
          visible: false
          layer.enabled: true
        }
        Rectangle {
          anchors.fill: logo
          color: root.foreground
          layer.enabled: true
          layer.effect: MultiEffect {
            maskEnabled: true
            maskSource: logo
            maskThresholdMin: 0.5
            maskSpreadAtMin: 1.0
          }
        }
      }
    }
    fontSize: Style.font.icon
    foreground: root.foreground
    tooltipText: "Clipboard Speech"
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.LeftButton) root.togglePanel()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(720))

    Column {
      id: column
      width: parent.width
      spacing: Style.space(12)

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: "Clipboard Speech"
        color: root.popupText
        font.family: Style.font.family
        font.pixelSize: Style.font.heading
        font.bold: true
      }

      // Quota: the ring is the glance, the figures sit beside it, vertically centred.
      Row {
        width: parent.width
        spacing: Style.space(18)
        topPadding: Style.space(4)
        bottomPadding: Style.space(4)

        Item {
          id: quotaRing
          width: Style.space(96)
          height: width
          readonly property real fraction: (root.quota && root.quota.cap > 0)
            ? Math.max(0, Math.min(1, (root.quota.used || 0) / root.quota.cap)) : 0
          readonly property real thickness: Style.space(7)
          // Animated sweep: fills from empty each time the panel opens.
          property real shownFraction: 0
          Behavior on shownFraction {
            NumberAnimation {
              duration: Style.duration(520)
              easing.type: Easing.BezierSpline
              easing.bezierCurve: Style.easeOut
            }
          }
          onFractionChanged: if (root.opened) shownFraction = fraction
          Connections {
            target: root
            function onOpenedChanged() {
              if (!root.opened) return
              quotaRing.shownFraction = 0
              Qt.callLater(function() { quotaRing.shownFraction = quotaRing.fraction })
            }
          }
          readonly property real arcRadius: width / 2 - thickness / 2

          Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer

            ShapePath {
              strokeColor: Qt.rgba(root.popupText.r, root.popupText.g, root.popupText.b, 0.16)
              strokeWidth: quotaRing.thickness
              fillColor: "transparent"
              capStyle: ShapePath.RoundCap
              PathAngleArc {
                centerX: quotaRing.width / 2
                centerY: quotaRing.height / 2
                radiusX: quotaRing.arcRadius
                radiusY: quotaRing.arcRadius
                startAngle: -90
                sweepAngle: 359.9
              }
            }

            ShapePath {
              strokeColor: Commons.Color.accent
              strokeWidth: quotaRing.thickness
              fillColor: "transparent"
              capStyle: ShapePath.RoundCap
              PathAngleArc {
                centerX: quotaRing.width / 2
                centerY: quotaRing.height / 2
                radiusX: quotaRing.arcRadius
                radiusY: quotaRing.arcRadius
                startAngle: -90
                sweepAngle: quotaRing.shownFraction > 0 ? 359.9 * quotaRing.shownFraction : 0
              }
            }
          }

          Text {
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: Math.round(quotaRing.fraction * 100) + "%"
            color: root.popupText
            font.family: Style.font.family
            font.pixelSize: Style.font.heading
          }
        }

        Column {
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(3)

          Text {
            textFormat: Text.PlainText
            text: root.groupDigits(root.quota.used || 0)
            color: root.popupText
            font.family: Style.font.family
            font.pixelSize: Style.font.heading
          }

          Text {
            textFormat: Text.PlainText
            text: "de " + root.groupDigits(root.quota.cap || 0) + " caracteres"
            color: Qt.darker(root.popupText, 1.4)
            font.family: Style.font.family
            font.pixelSize: Style.font.subtitle
          }
        }
      }


      Toggle {
        id: summaryToggle
        width: parent.width
        enabled: root.snapshot !== null && root.summaryAvailable
        opacity: root.summaryAvailable ? 1.0 : 0.45
        label: "Resumir"
        description: root.summaryAvailable
          ? "Leer un resumen en vez del texto completo"
          : "No disponible: " + root.summaryReason
        foreground: root.popupText
        // The kit's Toggle is stateless: the script's answer sets `checked`
        // again through applyState().
        onClicked: root.setSummary(!summaryToggle.checked)
      }

      Item {
        width: parent.width
        height: speedTitle.implicitHeight

        Text {
          id: speedTitle
          anchors.left: parent.left
          textFormat: Text.PlainText
          text: "Velocidad"
          color: root.popupText
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
          font.bold: true
        }

        Text {
          anchors.right: parent.right
          anchors.baseline: speedTitle.baseline
          textFormat: Text.PlainText
          text: root.formatSpeed(speedSlider.liveValue)
          color: Qt.darker(root.popupText, 1.4)
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
        }
      }

      PanelSlider {
        id: speedSlider
        width: parent.width
        bar: root.bar
        enabled: root.snapshot !== null
        value: 1.0
        minimum: 0.5
        maximum: 2.0
        step: 0.05
        // Only the release writes: dragging plays with the value, not the file.
        onReleased: function(released) { root.setSpeed(released) }
      }

      Dropdown {
        id: localeSelect
        width: parent.width
        enabled: root.snapshot !== null
        label: "Idioma"
        options: root.localeOptions
        onChanged: function(selected) { root.loadVoices(selected) }
      }

      Dropdown {
        id: voiceSelect
        width: parent.width
        enabled: root.snapshot !== null
        label: "Voz"
        options: root.voiceOptions
        onChanged: function(selected) { root.setVoice(selected) }
      }

      PanelSeparator {
        width: parent.width
      }

      Text {
        textFormat: Text.PlainText
        text: "Configura los botones"
        color: root.popupText
        font.family: Style.font.family
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }

      // Side by side so the block below stays reachable: the panel has no scroll.
      Row {
        width: parent.width
        spacing: Style.space(12)

        Column {
          width: (parent.width - parent.spacing) / 2
          spacing: Style.space(3)

          Text {
            textFormat: Text.PlainText
            text: "Hablar"
            color: root.popupText
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          TextField {
            id: speakKeyField
            width: parent.width
            text: String(root.keybinds.speak || "")
            placeholderText: "ALT + X"
            foreground: root.popupText
            onAccepted: root.saveKey("speak", text)
          }
        }

        Column {
          width: (parent.width - parent.spacing) / 2
          spacing: Style.space(3)

          Text {
            textFormat: Text.PlainText
            text: "Pausa / reanudar"
            color: root.popupText
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          TextField {
            id: pauseKeyField
            width: parent.width
            text: String(root.keybinds.pause || "")
            placeholderText: "ALT + C"
            foreground: root.popupText
            onAccepted: root.saveKey("pause", text)
          }
        }
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        text: root.keyStatus !== ""
          ? root.keyStatus
          : "Escribe la combinación y pulsa Intro."
        color: Qt.darker(root.popupText, 1.5)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      // Separator: the token block is not part of the settings above it.
      PanelSeparator {
        width: parent.width
      }

      // Token: a key button reveals the field; the value is shown as a password.
      Row {
        width: parent.width
        spacing: Style.space(8)

        Button {
          iconText: "\uf084"   // Nerd Font key: monochrome, takes the panel colour
          bordered: true      // reads as a button before you hover it
          onClicked: {
            root.tokenOpen = !root.tokenOpen
            root.tokenStatus = ""
          }
        }

        Text {
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width - parent.spacing - Style.space(40)
          textFormat: Text.PlainText
          text: root.tokenStatus !== ""
            ? root.tokenStatus
            : (root.tokenConfigured
                ? "Token añadido · pulsa para cambiarlo"
                : "Falta el token · pulsa para añadirlo")
          color: Qt.darker(root.popupText, 1.4)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      Row {
        width: parent.width
        spacing: Style.space(8)
        visible: root.tokenOpen

        TextField {
          id: tokenField
          width: parent.width - saveTokenButton.width - parent.spacing
          password: true
          placeholderText: "sk_…"
          foreground: root.popupText
          onAccepted: root.saveToken(text)
        }

        Button {
          id: saveTokenButton
          text: "Guardar"
          onClicked: root.saveToken(tokenField.text)
        }
      }

      // Credit where it is due, with a way to get a key.
      Text {
        width: parent.width
        textFormat: Text.StyledText
        wrapMode: Text.WordWrap
        color: Qt.darker(root.popupText, 1.5)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        linkColor: Commons.Color.accent
        text: "Voz de Speechify AI · "
            + "<a href=\"https://platform.speechify.ai\">crea tu cuenta y tu token aquí</a>"
        onLinkActivated: function(url) { Qt.openUrlExternally(url) }
      }

      Text {
        width: parent.width
        visible: root.lastError !== ""
        textFormat: Text.PlainText
        text: root.lastError
        color: root.urgent
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }
    }
  }
}
