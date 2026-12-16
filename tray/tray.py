#!/usr/bin/env python3
"""AI Screensaver tray app for COSMIC (Wayland).

- StatusNotifierItem + com.canonical.dbusmenu over D-Bus (dbus-python, GLib loop)
- Idle detection via the ext-idle-notify-v1 helper (ai-screensaver-idle)
- Starts the Godot screensaver (ai-screensaver-run) on idle or on demand
- GTK3 settings window, saved to ~/.config/ai-screensaver/settings.json
Never touches the AI servers or coding-agent sessions.
"""
import json
import os
import signal
import subprocess
import sys
import time

import dbus
import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
import gi

gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk  # noqa: E402

HOME = os.path.expanduser("~")
APP_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.dirname(APP_DIR)
IDLE_BIN = os.path.join(APP_DIR, "ai-screensaver-idle")
RUN_BIN = os.path.join(HOME, ".local", "bin", "ai-screensaver-run")
CONF_DIR = os.path.join(HOME, ".config", "ai-screensaver")
CONF = os.path.join(CONF_DIR, "settings.json")
LOG_DIR = os.path.join(HOME, ".local", "state", "ai-screensaver")
LOG = os.path.join(LOG_DIR, "tray.log")
BUS_NAME = "com.squatchgames.AIScreensaver"
ICON_PATH = os.path.join(APP_DIR, "icons")

DEFAULTS = {
    "idle_enabled": True,
    "idle_minutes": 5.0,
    "rain_speed": 1.0,
    "rain_density": 1.0,
    "color": "green",
    "font_size": 16,
    "move_min_sec": 20,
    "move_max_sec": 60,
    "show_status": True,
    "show_terminal": True,
    "mouse_exit_px": 24,
    "branches_enabled": True,
    "branch_frequency": 1.0,
    "typing_speed": 14.0,
    "ai_mode": "auto",
    "ai_url": "http://127.0.0.1:8080",
    "ai_backend": "auto",
    "privacy_demo": False,
}
COLORS = ["green", "amber", "cyan", "red", "purple", "white"]


def log(msg):
    os.makedirs(LOG_DIR, exist_ok=True)
    line = time.strftime("%Y-%m-%d %H:%M:%S ") + msg
    print(line, flush=True)
    try:
        with open(LOG, "a") as f:
            f.write(line + "\n")
    except OSError:
        pass


def load_settings():
    s = dict(DEFAULTS)
    try:
        with open(CONF) as f:
            data = json.load(f)
        if isinstance(data, dict):
            for k in DEFAULTS:
                if k in data:
                    s[k] = data[k]
    except (OSError, ValueError):
        pass
    return s


def save_settings(s):
    os.makedirs(CONF_DIR, exist_ok=True)
    tmp = CONF + ".tmp"
    with open(tmp, "w") as f:
        json.dump(s, f, indent=2)
    os.replace(tmp, CONF)


# ---------------------------------------------------------------- dbusmenu
MENU_START, MENU_SETTINGS, MENU_PAUSE, MENU_SEP, MENU_QUIT = 1, 2, 3, 4, 5
DBUSMENU_IFACE = "com.canonical.dbusmenu"
SNI_IFACE = "org.kde.StatusNotifierItem"
PROPS_IFACE = "org.freedesktop.DBus.Properties"


class Menu(dbus.service.Object):
    def __init__(self, bus, app):
        super().__init__(bus, "/MenuBar")
        self.app = app
        self.revision = 1

    def _items(self):
        paused = self.app.paused
        running = self.app.saver_running()
        return [
            (MENU_START, {"label": "Start screensaver now", "enabled": not running}),
            (MENU_SETTINGS, {"label": "Settings\u2026"}),
            (MENU_PAUSE, {"label": "Pause idle trigger", "toggle-type": "checkmark",
                          "toggle-state": 1 if paused else 0}),
            (MENU_SEP, {"type": "separator"}),
            (MENU_QUIT, {"label": "Quit AI Screensaver"}),
        ]

    @staticmethod
    def _props(d):
        out = dbus.Dictionary({}, signature="sv")
        for k, v in d.items():
            if isinstance(v, bool):
                out[k] = dbus.Boolean(v)
            elif isinstance(v, int):
                out[k] = dbus.Int32(v)
            else:
                out[k] = dbus.String(v)
        return out

    def _layout(self):
        children = dbus.Array([], signature="v")
        for iid, props in self._items():
            children.append(dbus.Struct((dbus.Int32(iid), self._props(props), dbus.Array([], signature="v")),
                                        signature="ia{sv}av"))
        root = dbus.Struct((dbus.Int32(0), dbus.Dictionary({"children-display": "submenu"}, signature="sv"), children),
                           signature="ia{sv}av")
        return root

    def bump(self):
        self.revision += 1
        self.LayoutUpdated(dbus.UInt32(self.revision), dbus.Int32(0))

    @dbus.service.method(DBUSMENU_IFACE, in_signature="iias", out_signature="u(ia{sv}av)")
    def GetLayout(self, parent_id, depth, names):
        return dbus.UInt32(self.revision), self._layout()

    @dbus.service.method(DBUSMENU_IFACE, in_signature="aias", out_signature="a(ia{sv})")
    def GetGroupProperties(self, ids, names):
        res = dbus.Array([], signature="(ia{sv})")
        items = dict(self._items())
        for i in ids:
            if int(i) in items:
                res.append(dbus.Struct((dbus.Int32(i), self._props(items[int(i)])), signature="ia{sv}"))
        return res

    @dbus.service.method(DBUSMENU_IFACE, in_signature="is", out_signature="v")
    def GetProperty(self, iid, name):
        items = dict(self._items())
        return self._props(items.get(int(iid), {})).get(name, dbus.String(""))

    @dbus.service.method(DBUSMENU_IFACE, in_signature="isvu", out_signature="")
    def Event(self, iid, event_id, data, timestamp):
        if event_id == "clicked":
            GLib.idle_add(self.app.on_menu, int(iid))

    @dbus.service.method(DBUSMENU_IFACE, in_signature="a(isvu)", out_signature="ai")
    def EventGroup(self, events):
        for iid, event_id, data, ts in events:
            if event_id == "clicked":
                GLib.idle_add(self.app.on_menu, int(iid))
        return dbus.Array([], signature="i")

    @dbus.service.method(DBUSMENU_IFACE, in_signature="i", out_signature="b")
    def AboutToShow(self, iid):
        return False

    @dbus.service.method(DBUSMENU_IFACE, in_signature="ai", out_signature="aiai")
    def AboutToShowGroup(self, ids):
        return dbus.Array([], signature="i"), dbus.Array([], signature="i")

    @dbus.service.signal(DBUSMENU_IFACE, signature="ui")
    def LayoutUpdated(self, revision, parent):
        pass

    @dbus.service.signal(DBUSMENU_IFACE, signature="a(ia{sv})a(ias)")
    def ItemsPropertiesUpdated(self, updated, removed):
        pass

    @dbus.service.method(PROPS_IFACE, in_signature="ss", out_signature="v")
    def Get(self, iface, prop):
        return self.GetAll(iface)[prop]

    @dbus.service.method(PROPS_IFACE, in_signature="s", out_signature="a{sv}")
    def GetAll(self, iface):
        return dbus.Dictionary({
            "Version": dbus.UInt32(3),
            "TextDirection": dbus.String("ltr"),
            "Status": dbus.String("normal"),
            "IconThemePath": dbus.Array([], signature="s"),
        }, signature="sv")


# ---------------------------------------------------------------- SNI item
class Item(dbus.service.Object):
    def __init__(self, bus, app):
        super().__init__(bus, "/StatusNotifierItem")
        self.app = app

    def _tooltip(self):
        return dbus.Struct(("ai-screensaver", dbus.Array([], signature="(iiay)"), "AI Screensaver",
                            self.app.status_text()), signature="sa(iiay)ss")

    @dbus.service.method(PROPS_IFACE, in_signature="ss", out_signature="v")
    def Get(self, iface, prop):
        return self.GetAll(iface)[prop]

    @dbus.service.method(PROPS_IFACE, in_signature="s", out_signature="a{sv}")
    def GetAll(self, iface):
        return dbus.Dictionary({
            "Category": dbus.String("ApplicationStatus"),
            "Id": dbus.String("ai-screensaver"),
            "Title": dbus.String("AI Screensaver"),
            "Status": dbus.String("Active"),
            "WindowId": dbus.Int32(0),
            "IconName": dbus.String("ai-screensaver"),
            "IconThemePath": dbus.String(ICON_PATH),
            "IconPixmap": self.app.icon_pixmap,
            "OverlayIconName": dbus.String(""),
            "AttentionIconName": dbus.String(""),
            "ToolTip": self._tooltip(),
            "ItemIsMenu": dbus.Boolean(False),
            "Menu": dbus.ObjectPath("/MenuBar"),
        }, signature="sv")

    @dbus.service.method(SNI_IFACE, in_signature="ii", out_signature="")
    def Activate(self, x, y):
        log("tray: left-click (Activate)")
        GLib.idle_add(self.app.start_saver, "left-click")

    @dbus.service.method(SNI_IFACE, in_signature="ii", out_signature="")
    def SecondaryActivate(self, x, y):
        GLib.idle_add(self.app.start_saver, "middle-click")

    @dbus.service.method(SNI_IFACE, in_signature="ii", out_signature="")
    def ContextMenu(self, x, y):
        pass

    @dbus.service.method(SNI_IFACE, in_signature="is", out_signature="")
    def Scroll(self, delta, orientation):
        pass

    @dbus.service.signal(SNI_IFACE, signature="")
    def NewIcon(self):
        pass

    @dbus.service.signal(SNI_IFACE, signature="")
    def NewToolTip(self):
        pass

    @dbus.service.signal(SNI_IFACE, signature="s")
    def NewStatus(self, status):
        pass


class Control(dbus.service.Object):
    """Small control interface so scripts/tests can drive the tray."""

    def __init__(self, bus, app):
        super().__init__(bus, "/Control")
        self.app = app

    @dbus.service.method(BUS_NAME, in_signature="s", out_signature="s")
    def Command(self, cmd):
        ids = {"start": MENU_START, "settings": MENU_SETTINGS, "pause": MENU_PAUSE, "quit": MENU_QUIT}
        if cmd == "status":
            return json.dumps({"running": self.app.saver_running(), "paused": self.app.paused,
                               "idle_helper": self.app.idle_proc is not None and self.app.idle_proc.poll() is None,
                               "settings": self.app.settings})
        if cmd == "dialog-save":  # test hook: press Save in an open settings window
            if self.app.settings_win is not None:
                GLib.idle_add(self.app.settings_win.on_save)
                return "ok"
            return "no-dialog"
        if cmd in ids:
            GLib.idle_add(self.app.on_menu, ids[cmd])
            return "ok"
        return "unknown"


# ---------------------------------------------------------------- settings UI
class SettingsWindow(Gtk.Window):
    def __init__(self, app):
        super().__init__(title="AI Screensaver Settings")
        self.app = app
        self.set_default_size(420, -1)
        self.set_border_width(14)
        self.set_position(Gtk.WindowPosition.CENTER)
        s = app.settings
        grid = Gtk.Grid(column_spacing=12, row_spacing=8)
        self.add(grid)
        self.w = {}
        row = 0

        def add(label, widget, key):
            nonlocal row
            lab = Gtk.Label(label=label, xalign=0)
            grid.attach(lab, 0, row, 1, 1)
            widget.set_hexpand(True)
            grid.attach(widget, 1, row, 1, 1)
            self.w[key] = widget
            row += 1

        def spin(val, lo, hi, step, digits=0):
            adj = Gtk.Adjustment(value=float(val), lower=lo, upper=hi, step_increment=step, page_increment=step * 10)
            sp = Gtk.SpinButton(adjustment=adj, digits=digits)
            sp.set_numeric(True)
            return sp

        def scale(val, lo, hi, step):
            sc = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, lo, hi, step)
            sc.set_value(float(val))
            sc.set_digits(1)
            return sc

        def switch(val):
            sw = Gtk.Switch(active=bool(val))
            sw.set_halign(Gtk.Align.START)
            return sw

        add("Start on idle", switch(s["idle_enabled"]), "idle_enabled")
        add("Idle timeout (minutes)", spin(s["idle_minutes"], 0.5, 240, 0.5, 1), "idle_minutes")
        add("Rain speed", scale(s["rain_speed"], 0.2, 3.0, 0.1), "rain_speed")
        add("Rain density", scale(s["rain_density"], 0.1, 1.5, 0.1), "rain_density")
        combo = Gtk.ComboBoxText()
        for c in COLORS:
            combo.append(c, c.capitalize())
        combo.set_active_id(s["color"] if s["color"] in COLORS else "green")
        add("Color", combo, "color")
        add("Font size (px)", spin(s["font_size"], 8, 48, 8), "font_size")
        add("Panel move min (s)", spin(s["move_min_sec"], 5, 600, 5), "move_min_sec")
        add("Panel move max (s)", spin(s["move_max_sec"], 5, 600, 5), "move_max_sec")
        add("Show AI status readout", switch(s["show_status"]), "show_status")
        add("Show terminal log", switch(s["show_terminal"]), "show_terminal")
        add("Mouse exit distance (px)", spin(s["mouse_exit_px"], 2, 400, 2), "mouse_exit_px")
        add("Typed side branches", switch(s["branches_enabled"]), "branches_enabled")
        add("Branch frequency", scale(s["branch_frequency"], 0.1, 4.0, 0.1), "branch_frequency")
        add("Typing speed (chars/s)", spin(s["typing_speed"], 2, 60, 1), "typing_speed")
        det = Gtk.ComboBoxText()
        det.append("auto", "Auto-detect")
        det.append("manual", "Manual URL")
        det.set_active_id(s["ai_mode"] if s["ai_mode"] in ("auto", "manual") else "auto")
        add("AI detection", det, "ai_mode")
        url = Gtk.Entry()
        url.set_text(str(s["ai_url"]))
        url.set_placeholder_text("http://127.0.0.1:8080")
        add("Manual AI server URL", url, "ai_url")
        be = Gtk.ComboBoxText()
        for bid, blabel in (("auto", "Auto"), ("llamacpp", "llama.cpp"), ("ollama", "Ollama"), ("openai", "OpenAI-compatible")):
            be.append(bid, blabel)
        be.set_active_id(s["ai_backend"] if s["ai_backend"] in ("auto", "llamacpp", "ollama", "openai") else "auto")
        add("Backend type", be, "ai_backend")
        add("Privacy/demo mode (hide model name)", switch(s["privacy_demo"]), "privacy_demo")

        note = Gtk.Label(xalign=0)
        note.set_markup("<small>Smaller mouse distance = exits on smaller movements.\nChanges apply right away, even while the screensaver is showing.</small>")
        grid.attach(note, 0, row, 2, 1)
        row += 1

        box = Gtk.Box(spacing=8, halign=Gtk.Align.END)
        reset = Gtk.Button(label="Defaults")
        reset.connect("clicked", self.on_defaults)
        cancel = Gtk.Button(label="Close")
        cancel.connect("clicked", lambda *_: self.destroy())
        save = Gtk.Button(label="Save")
        save.get_style_context().add_class("suggested-action")
        save.connect("clicked", self.on_save)
        box.pack_start(reset, False, False, 0)
        box.pack_start(cancel, False, False, 0)
        box.pack_start(save, False, False, 0)
        grid.attach(box, 0, row, 2, 1)

    def collect(self):
        w = self.w
        s = {
            "idle_enabled": w["idle_enabled"].get_active(),
            "idle_minutes": round(w["idle_minutes"].get_value(), 2),
            "rain_speed": round(w["rain_speed"].get_value(), 2),
            "rain_density": round(w["rain_density"].get_value(), 2),
            "color": w["color"].get_active_id() or "green",
            "font_size": int(w["font_size"].get_value()),
            "move_min_sec": int(w["move_min_sec"].get_value()),
            "move_max_sec": int(w["move_max_sec"].get_value()),
            "show_status": w["show_status"].get_active(),
            "show_terminal": w["show_terminal"].get_active(),
            "mouse_exit_px": int(w["mouse_exit_px"].get_value()),
            "branches_enabled": w["branches_enabled"].get_active(),
            "branch_frequency": round(w["branch_frequency"].get_value(), 2),
            "typing_speed": float(w["typing_speed"].get_value()),
            "ai_mode": w["ai_mode"].get_active_id() or "auto",
            "ai_url": w["ai_url"].get_text().strip() or "http://127.0.0.1:8080",
            "ai_backend": w["ai_backend"].get_active_id() or "auto",
            "privacy_demo": w["privacy_demo"].get_active(),
        }
        if s["move_max_sec"] < s["move_min_sec"]:
            s["move_max_sec"] = s["move_min_sec"]
        return s

    def on_defaults(self, *_):
        self.app.apply_settings(dict(DEFAULTS))
        self.destroy()
        GLib.idle_add(self.app.open_settings)

    def on_save(self, *_):
        self.app.apply_settings(self.collect())
        self.destroy()


# ---------------------------------------------------------------- app
class App:
    def __init__(self, bus):
        self.bus = bus
        self.settings = load_settings()
        if not os.path.exists(CONF):
            save_settings(self.settings)
        self.paused = False
        self.saver = None          # subprocess.Popen of ai-screensaver-run
        self.idle_proc = None
        self.idle_buf = b""
        self.idle_watch = None
        self.settings_win = None
        self.idle_restart_id = None
        self.icon_pixmap = self._make_pixmap()
        self.menu = Menu(bus, self)
        self.item = Item(bus, self)
        self.control = Control(bus, self)
        self.register()
        # re-register when the watcher (panel applet) restarts
        bus.add_signal_receiver(self._on_owner_changed, "NameOwnerChanged", "org.freedesktop.DBus",
                                arg0="org.kde.StatusNotifierWatcher")
        self.restart_idle()
        GLib.timeout_add_seconds(2, self._poll_saver)
        log("tray: started (pid %d), settings %s" % (os.getpid(), json.dumps(self.settings)))

    # --- icon: tiny green "matrix" glyph grid as ARGB32 pixmap
    def _make_pixmap(self):
        out = dbus.Array([], signature="(iiay)")
        for size in (22, 32, 48):
            px = bytearray()
            pattern = [
                "1.1..1", "1.1.11", "111.1.", ".1.111", "11.1.1", "1.11.1",
            ]
            cell = size / 6.0
            for y in range(size):
                for x in range(size):
                    cx, cy = int(x / cell), int(y / cell)
                    inner = (x % cell) > cell * 0.15 and (y % cell) > cell * 0.15
                    on = pattern[cy][cx] == "1" and inner
                    if on:
                        g = 255 if cy % 2 == 0 else 190
                        px += bytes((255, 40, g, 70))  # ARGB, network byte order
                    else:
                        px += bytes((0, 0, 0, 0))
            out.append(dbus.Struct((dbus.Int32(size), dbus.Int32(size), dbus.ByteArray(bytes(px))), signature="iiay"))
        return out

    def register(self):
        try:
            watcher = self.bus.get_object("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher")
            watcher.RegisterStatusNotifierItem(self.bus.get_unique_name() if False else BUS_NAME,
                                               dbus_interface="org.kde.StatusNotifierWatcher")
            log("tray: registered with StatusNotifierWatcher")
        except dbus.DBusException as e:
            log("tray: could not register with StatusNotifierWatcher: %s" % e)

    def _on_owner_changed(self, name, old, new):
        if new:
            GLib.timeout_add(500, lambda: (self.register(), False)[1])

    def status_text(self):
        if self.saver_running():
            return "Screensaver showing"
        if self.paused or not self.settings.get("idle_enabled", True):
            return "Idle trigger paused"
        return "Starts after %g min idle" % float(self.settings["idle_minutes"])

    # --- idle helper
    def restart_idle(self):
        self.stop_idle()
        if self.paused or not self.settings.get("idle_enabled", True):
            log("idle: trigger off")
            return
        ms = int(float(self.settings["idle_minutes"]) * 60000)
        try:
            self.idle_proc = subprocess.Popen([IDLE_BIN, str(ms)], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        except OSError as e:
            log("idle: cannot start helper: %s" % e)
            self.idle_proc = None
            return
        fd = self.idle_proc.stdout.fileno()
        os.set_blocking(fd, False)
        self.idle_watch = GLib.io_add_watch(fd, GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
                                            self._on_idle_io)
        log("idle: helper started, timeout %d ms" % ms)

    def stop_idle(self):
        if self.idle_watch is not None:
            GLib.source_remove(self.idle_watch)
            self.idle_watch = None
        if self.idle_proc is not None:
            try:
                self.idle_proc.terminate()
                self.idle_proc.wait(timeout=2)
            except Exception:
                try:
                    self.idle_proc.kill()
                except Exception:
                    pass
            self.idle_proc = None

    def _on_idle_io(self, fd, cond):
        try:
            data = os.read(fd, 4096)
        except BlockingIOError:
            return True
        except OSError:
            data = b""
        if not data:
            err = b""
            try:
                err = self.idle_proc.stderr.read() or b""
            except Exception:
                pass
            log("idle: helper exited: %s" % err.decode(errors="replace").strip())
            self.idle_watch = None
            self.idle_proc = None
            # retry later (e.g. compositor restart)
            if self.idle_restart_id is None:
                self.idle_restart_id = GLib.timeout_add_seconds(10, self._retry_idle)
            return False
        self.idle_buf += data
        while b"\n" in self.idle_buf:
            line, self.idle_buf = self.idle_buf.split(b"\n", 1)
            ev = line.decode().strip()
            if ev == "idle":
                log("idle: seat idle")
                if not self.paused and self.settings.get("idle_enabled", True):
                    self.start_saver("idle")
            elif ev == "resumed":
                log("idle: input resumed")
            elif ev:
                log("idle: " + ev)
        return True

    def _retry_idle(self):
        self.idle_restart_id = None
        self.restart_idle()
        return False

    # --- screensaver process
    def saver_running(self):
        if self.saver is not None and self.saver.poll() is None:
            return True
        r = subprocess.run(["pgrep", "-u", str(os.getuid()), "-f", "godot-bin.*--path " + PROJECT],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return r.returncode == 0

    def start_saver(self, reason):
        if self.saver_running():
            log("saver: already showing (%s)" % reason)
            return False
        log("saver: start (%s)" % reason)
        try:
            self.saver = subprocess.Popen([RUN_BIN], stdin=subprocess.DEVNULL, start_new_session=True)
        except OSError as e:
            log("saver: cannot start: %s" % e)
        self.menu.bump()
        return False

    def _poll_saver(self):
        if self.saver is not None and self.saver.poll() is not None:
            log("saver: exited (code %s), back to waiting in tray" % self.saver.returncode)
            self.saver = None
            self.menu.bump()
        return True

    def stop_saver(self):
        subprocess.run(["pkill", "-TERM", "-u", str(os.getuid()), "-f", "godot-bin.*--path " + PROJECT],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if self.saver is not None:
            try:
                os.killpg(self.saver.pid, signal.SIGTERM)
            except Exception:
                pass
            try:
                self.saver.wait(timeout=3)
            except Exception:
                pass
            self.saver = None

    # --- settings
    def apply_settings(self, s):
        old = self.settings
        self.settings = s
        save_settings(s)
        log("settings: saved %s" % json.dumps(s))
        if old.get("idle_minutes") != s["idle_minutes"] or old.get("idle_enabled") != s["idle_enabled"]:
            self.restart_idle()
        self.menu.bump()

    def open_settings(self):
        if self.settings_win is not None:
            self.settings_win.present()
            return False
        self.settings = load_settings()
        self.settings_win = SettingsWindow(self)
        self.settings_win.connect("destroy", self._settings_closed)
        self.settings_win.show_all()
        return False

    def _settings_closed(self, *_):
        self.settings_win = None

    # --- menu
    def on_menu(self, iid):
        if iid == MENU_START:
            self.start_saver("menu")
        elif iid == MENU_SETTINGS:
            self.open_settings()
        elif iid == MENU_PAUSE:
            self.paused = not self.paused
            log("menu: idle trigger %s" % ("paused" if self.paused else "resumed"))
            self.restart_idle()
            self.menu.bump()
        elif iid == MENU_QUIT:
            self.quit()
        return False

    def quit(self, *_):
        log("tray: quitting")
        self.stop_idle()
        self.stop_saver()
        Gtk.main_quit()
        return False


def main():
    DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()
    req = bus.request_name(BUS_NAME, dbus.bus.NAME_FLAG_DO_NOT_QUEUE)
    if req != dbus.bus.REQUEST_NAME_REPLY_PRIMARY_OWNER:
        print("AI Screensaver tray is already running.")
        return 0
    name = dbus.service.BusName(BUS_NAME, bus)  # keep a reference
    app = App(bus)
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, sig, app.quit)
    Gtk.main()
    del name
    return 0


if __name__ == "__main__":
    sys.exit(main())
