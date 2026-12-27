#!/usr/bin/env bash
# Installs Sienna Lyrics for the current user. Run: bash install-sienna-lyrics.sh
set -e
python3 -c "import PyQt6" 2>/dev/null || { echo "First run: sudo pacman -S python-pyqt6"; exit 1; }
command -v qs >/dev/null || { echo "Quickshell (qs) is not installed."; exit 1; }
mkdir -p ~/.config/sienna ~/.local/bin ~/.local/share/applications

cat > ~/.config/sienna/lyrics.qml <<'QML'
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.Mpris

PanelWindow {
    id: win

    // saved automatically when you drag, scroll or click
    FileView {
        path: Quickshell.env("HOME") + "/.config/sienna/lyrics.json"
        blockLoading: true
        onAdapterUpdated: writeAdapter()
        JsonAdapter {
            id: cfg
            property int posX: -1
            property int posY: -1
            property int textSize: 28
            property bool shown: true
            property bool showWhenPaused: false
        }
    }

    IpcHandler {
        target: "lyrics"
        function toggle(): void { cfg.shown = !cfg.shown }
        function show(): void { cfg.shown = true }
        function pause(): void { cfg.showWhenPaused = !cfg.showWhenPaused }
    }


    // the player that is playing, otherwise the first one
    readonly property var player: Mpris.players.values.find(p => p.isPlaying) ?? Mpris.players.values[0] ?? null
    readonly property string song: player?.trackTitle ? player.trackArtist + "|" + player.trackTitle : ""
    property var lines: []
    property int index: -1

    // position is measured from the top-left corner
    anchors { top: true; left: true }
    margins {
        left: cfg.posX < 0 ? ((screen?.width ?? 1920) - width) / 2 : cfg.posX
        top: cfg.posY < 0 ? (screen?.height ?? 1080) - height - 60 : cfg.posY
    }
    exclusiveZone: 0
    WlrLayershell.layer: WlrLayer.Overlay
    mask: Region { item: column }   // only the text takes clicks
    color: "transparent"
    implicitWidth: cfg.textSize * 32
    implicitHeight: cfg.textSize * 3.2
    visible: cfg.shown && lines.length > 0 && (cfg.showWhenPaused || (player?.isPlaying ?? false))

    onSongChanged: { lines = []; index = -1; delay.restart() }

    // wait a moment so title and artist have both updated
    Timer { id: delay; interval: 600; running: true; onTriggered: win.load() }

    function load() {
        if (!song) return
        const wanted = song
        let title = player.trackTitle.replace(/\s*[\(\[].*?[\)\]]/g, "").split("|")[0].trim()
        let artist = player.trackArtist.replace(/ - Topic$/, "")
        const parts = title.split(" - ")        // "Artist - Song" on YouTube
        if (parts.length > 1) { artist = parts[0]; title = parts[1] }

        const xhr = new XMLHttpRequest()
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE || wanted !== song) return
            if (xhr.status !== 200) return console.log("lyrics request failed", xhr.status)
            const found = JSON.parse(xhr.responseText).filter(r => r.syncedLyrics)
            const best = found.find(r => Math.abs(r.duration - player.length) < 4) ?? found[0]
            if (!best) return console.log("no synced lyrics for", artist, title)
            lines = best.syncedLyrics.split("\n").map(l => {
                const m = l.match(/^\[(\d+):(\d+\.?\d*)\]\s*(.*)$/)
                return m ? { time: m[1] * 60 + Number(m[2]), text: m[3] } : null
            }).filter(l => l)
        }
        xhr.open("GET", "https://lrclib.net/api/search?track_name=" + encodeURIComponent(title)
                 + "&artist_name=" + encodeURIComponent(artist))
        xhr.send()
    }

    Timer {
        interval: 200
        repeat: true
        running: win.player?.isPlaying ?? false
        onTriggered: {
            win.player.positionChanged()        // refresh the position
            let i = -1
            while (i + 1 < win.lines.length && win.lines[i + 1].time <= win.player.position) i++
            win.index = i
        }
    }

    Column {
        id: column
        anchors.centerIn: parent
        spacing: 6

        Text {
            width: win.width - 20
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            text: win.lines[win.index]?.text || "♪"
            color: "#ffd7ee"
            style: Text.Outline
            styleColor: "#cc12060e"
            font.pixelSize: cfg.textSize
            font.bold: true
        }

        Text {
            width: win.width - 20
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            text: win.lines[win.index + 1]?.text ?? ""
            color: "#aaffffff"
            style: Text.Outline
            styleColor: "#cc12060e"
            font.pixelSize: cfg.textSize * 0.6
        }
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        cursorShape: Qt.SizeAllCursor
        property point grab
        property int startSize

        onPressed: mouse => {
            cfg.posX = win.margins.left         // pin the current spot
            cfg.posY = win.margins.top
            grab = Qt.point(mouse.x, mouse.y)
            startSize = cfg.textSize
        }
        onPositionChanged: mouse => {
            if (pressedButtons & Qt.RightButton) {          // right drag: move
                cfg.posX = Math.max(0, Math.min(win.screen.width - win.width, win.margins.left + mouse.x - grab.x))
                cfg.posY = Math.max(0, Math.min(win.screen.height - win.height, win.margins.top + mouse.y - grab.y))
            } else if (pressedButtons & Qt.LeftButton) {    // left drag: resize
                cfg.textSize = Math.max(16, Math.min(56, startSize + (mouse.x - grab.x) / 12))
            }
        }
        onWheel: wheel => {
            if (wheel.angleDelta.y !== 0)
                cfg.textSize = Math.max(16, Math.min(56, cfg.textSize + (wheel.angleDelta.y > 0 ? 1 : -1)))
        }
        onClicked: mouse => { if (mouse.button === Qt.MiddleButton) cfg.shown = false }
    }
}
QML

cat > ~/.config/sienna/tray.py <<'PY'
import math, os, subprocess, sys
from PyQt6.QtCore import QPointF, Qt
from PyQt6.QtGui import QColor, QIcon, QPainter, QPainterPath, QPen, QPixmap
from PyQt6.QtWidgets import QApplication, QMenu, QSystemTrayIcon

cmd = os.path.expanduser("~/.local/bin/sienna-lyrics")
app = QApplication(sys.argv)
app.setQuitOnLastWindowClosed(False)

pix = QPixmap(64, 64)
pix.fill(Qt.GlobalColor.transparent)
path = QPainterPath(QPointF(32, 32))
for i in range(1, 181):
    t = i / 180 * 5 * math.pi
    r = 28 * i / 180
    path.lineTo(32 + r * math.cos(t), 32 + r * math.sin(t))
p = QPainter(pix)
p.setRenderHint(QPainter.RenderHint.Antialiasing)
p.setPen(QPen(QColor("#ffb8e0"), 6, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap))
p.drawPath(path)
p.end()

def run(action):
    subprocess.Popen([cmd, action])

tray = QSystemTrayIcon(QIcon(pix))
tray.setToolTip("Sienna Lyrics")
menu = QMenu()
menu.addAction("Show / hide lyrics", lambda: run("toggle"))
menu.addAction("Keep when paused (on/off)", lambda: run("pause"))
menu.addAction("Quit", lambda: (run("stop"), app.quit()))
tray.setContextMenu(menu)
tray.activated.connect(lambda why: why == QSystemTrayIcon.ActivationReason.Trigger and run("toggle"))
tray.show()
sys.exit(app.exec())
PY

cat > ~/.local/bin/sienna-lyrics <<'CMD'
#!/usr/bin/env bash
app="$HOME/.config/sienna/lyrics.qml"
ipc() { qs -p "$app" ipc call lyrics "$1" >/dev/null 2>&1; }
start() { ipc show || { qs -d -p "$app" >/dev/null; sleep 1; ipc show || true; }; }
tray() { pgrep -f "sienna/tray.py" >/dev/null || setsid -f python3 "$HOME/.config/sienna/tray.py" >/dev/null 2>&1; }
[ "${1:-start}" = stop ] || tray
case "${1:-start}" in
    tray)   ;;
    pause)  ipc pause ;;
    start)  start ;;
    toggle) ipc toggle || start ;;
    stop)   qs -p "$app" kill; pkill -f "sienna/tray.py" ;;
    *)      echo "usage: sienna-lyrics [start|toggle|stop|tray|pause]" ;;
esac
CMD
chmod +x ~/.local/bin/sienna-lyrics

cat > ~/.local/share/applications/sienna-lyrics.desktop <<DESK
[Desktop Entry]
Type=Application
Name=Sienna Lyrics
Comment=Show or hide live lyrics
Exec=$HOME/.local/bin/sienna-lyrics toggle
Icon=audio-x-generic
Terminal=false
Categories=AudioVideo;
DESK

command -v fish >/dev/null && fish -c 'fish_add_path ~/.local/bin' || true
qs -p ~/.config/sienna/lyrics.qml kill >/dev/null 2>&1 || true
echo "Installed. Run: sienna-lyrics"
