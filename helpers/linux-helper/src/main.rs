//! Small helper for the Linux build of the screensaver app.
//! - Shows a StatusNotifierItem tray icon (works on COSMIC, KDE, GNOME with the
//!   AppIndicator extension, XFCE, ...) with a dbusmenu: Start / Settings / Pause / Quit.
//! - Watches user idle time:
//!     1. Wayland ext-idle-notify-v1 (COSMIC, KDE Plasma, Sway, Hyprland, ...)
//!     2. GNOME: org.gnome.Mutter.IdleMonitor.GetIdletime (D-Bus, polled)
//!     3. org.freedesktop.ScreenSaver.GetSessionIdleTime (D-Bus, polled)
//! Built as a static musl binary so it does not depend on the system's Python, GTK or libdbus.
//!
//! Protocol (line based):
//!   stdin : "idle-ms <N>" (0 = off) | "paused <0|1>" | "tooltip <text>" | "quit"
//!   stdout: "ready tray=<0|1> idle=<backend>" | "menu <start|settings|pause|quit>"
//!           | "activate" | "idle" | "resumed" | "log <text>"
//! The helper exits when stdin closes (parent gone).

use std::io::{BufRead, Write};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

static OUT: Mutex<()> = Mutex::new(());

fn emit(line: &str) {
    let _g = OUT.lock().unwrap();
    let mut o = std::io::stdout().lock();
    let _ = writeln!(o, "{}", line);
    let _ = o.flush();
}

// ------------------------------------------------------------------ tray
struct AppTray {
    id: String,
    name: String,
    paused: bool,
    tooltip: String,
}

const ICON16: &[u8] = include_bytes!("../icons/icon16.argb");
const ICON22: &[u8] = include_bytes!("../icons/icon22.argb");
const ICON32: &[u8] = include_bytes!("../icons/icon32.argb");
const ICON48: &[u8] = include_bytes!("../icons/icon48.argb");
const ICON64: &[u8] = include_bytes!("../icons/icon64.argb");

impl ksni::Tray for AppTray {
    fn id(&self) -> String { self.id.clone() }
    fn title(&self) -> String { self.name.clone() }
    fn category(&self) -> ksni::Category { ksni::Category::ApplicationStatus }
    fn icon_pixmap(&self) -> Vec<ksni::Icon> {
        [(16, ICON16), (22, ICON22), (32, ICON32), (48, ICON48), (64, ICON64)]
            .iter()
            .map(|(s, d)| ksni::Icon { width: *s, height: *s, data: d.to_vec() })
            .collect()
    }
    fn tool_tip(&self) -> ksni::ToolTip {
        ksni::ToolTip { title: self.name.clone(), description: self.tooltip.clone(), ..Default::default() }
    }
    fn activate(&mut self, _x: i32, _y: i32) { emit("activate"); }
    fn menu(&self) -> Vec<ksni::MenuItem<Self>> {
        use ksni::menu::*;
        vec![
            StandardItem { label: "Start screensaver now".into(), activate: Box::new(|_: &mut Self| emit("menu start")), ..Default::default() }.into(),
            StandardItem { label: "Settings\u{2026}".into(), activate: Box::new(|_: &mut Self| emit("menu settings")), ..Default::default() }.into(),
            CheckmarkItem { label: "Pause idle trigger".into(), checked: self.paused, activate: Box::new(|t: &mut Self| { t.paused = !t.paused; emit("menu pause"); }), ..Default::default() }.into(),
            MenuItem::Separator,
            StandardItem { label: format!("Quit {}", self.name), activate: Box::new(|_: &mut Self| emit("menu quit")), ..Default::default() }.into(),
        ]
    }
    fn watcher_offline(&self, _reason: ksni::OfflineReason) -> bool {
        emit("log tray watcher offline (no StatusNotifier host); will retry when one appears");
        true
    }
    fn watcher_online(&self) { emit("log tray watcher online"); }
}

// ------------------------------------------------------------------ idle: wayland
mod wl {
    use super::*;
    use wayland_client::globals::{registry_queue_init, GlobalListContents};
    use wayland_client::protocol::{wl_registry, wl_seat};
    use wayland_client::{Connection, Dispatch, QueueHandle};
    use wayland_protocols::ext::idle_notify::v1::client::{ext_idle_notification_v1, ext_idle_notifier_v1};

    pub struct St;
    impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for St {
        fn event(_: &mut Self, _: &wl_registry::WlRegistry, _: wl_registry::Event, _: &GlobalListContents, _: &Connection, _: &QueueHandle<Self>) {}
    }
    impl Dispatch<wl_seat::WlSeat, ()> for St {
        fn event(_: &mut Self, _: &wl_seat::WlSeat, _: wl_seat::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
    }
    impl Dispatch<ext_idle_notifier_v1::ExtIdleNotifierV1, ()> for St {
        fn event(_: &mut Self, _: &ext_idle_notifier_v1::ExtIdleNotifierV1, _: ext_idle_notifier_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
    }
    impl Dispatch<ext_idle_notification_v1::ExtIdleNotificationV1, ()> for St {
        fn event(_: &mut Self, _: &ext_idle_notification_v1::ExtIdleNotificationV1, ev: ext_idle_notification_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
            match ev {
                ext_idle_notification_v1::Event::Idled => emit("idle"),
                ext_idle_notification_v1::Event::Resumed => emit("resumed"),
                _ => {}
            }
        }
    }

    /// Returns Err if ext-idle-notify-v1 is unavailable (so the caller can fall back).
    pub fn run(timeout: Arc<AtomicU64>, on_ready: &mut dyn FnMut()) -> Result<(), String> {
        let conn = Connection::connect_to_env().map_err(|e| format!("no wayland: {e}"))?;
        let (globals, mut queue) = registry_queue_init::<St>(&conn).map_err(|e| format!("registry: {e}"))?;
        let qh = queue.handle();
        let seat: wl_seat::WlSeat = globals.bind(&qh, 1..=1, ()).map_err(|_| "no wl_seat".to_string())?;
        let notifier: ext_idle_notifier_v1::ExtIdleNotifierV1 = globals.bind(&qh, 1..=2, ()).map_err(|_| "compositor lacks ext-idle-notify-v1".to_string())?;
        on_ready();
        let mut st = St;
        let mut current: u64 = u64::MAX;
        let mut notif: Option<ext_idle_notification_v1::ExtIdleNotificationV1> = None;
        loop {
            let want = timeout.load(Ordering::Relaxed);
            if want != current {
                if let Some(n) = notif.take() { n.destroy(); }
                if want > 0 {
                    // get_idle_notification respects idle inhibitors (video players etc.)
                    notif = Some(notifier.get_idle_notification(want.min(u32::MAX as u64) as u32, &seat, &qh, ()));
                }
                current = want;
            }
            queue.dispatch_pending(&mut st).map_err(|e| format!("dispatch: {e}"))?;
            conn.flush().map_err(|e| format!("flush: {e}"))?;
            if let Some(guard) = queue.prepare_read() {
                use std::os::fd::AsRawFd;
                let fd = guard.connection_fd().as_raw_fd();
                let mut pfd = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
                let r = unsafe { libc::poll(&mut pfd, 1, 500) };
                if r > 0 {
                    match guard.read() {
                        Ok(_) => {}
                        // spurious wakeup / another reader got the events first: not an error
                        Err(wayland_client::backend::WaylandError::Io(e)) if e.kind() == std::io::ErrorKind::WouldBlock || e.kind() == std::io::ErrorKind::Interrupted => {}
                        Err(e) => return Err(format!("read: {e}")),
                    }
                }
            }
            queue.dispatch_pending(&mut st).map_err(|e| format!("dispatch: {e}"))?;
        }
    }
}

// ------------------------------------------------------------------ idle: D-Bus polling
fn dbus_idle_ms(conn: &zbus::blocking::Connection, kind: u8) -> Option<u64> {
    match kind {
        1 => {
            let m = conn.call_method(Some("org.gnome.Mutter.IdleMonitor"), "/org/gnome/Mutter/IdleMonitor/Core",
                Some("org.gnome.Mutter.IdleMonitor"), "GetIdletime", &()).ok()?;
            m.body().deserialize::<u64>().ok()
        }
        _ => {
            for path in ["/org/freedesktop/ScreenSaver", "/ScreenSaver"] {
                if let Ok(m) = conn.call_method(Some("org.freedesktop.ScreenSaver"), path,
                    Some("org.freedesktop.ScreenSaver"), "GetSessionIdleTime", &()) {
                    if let Ok(v) = m.body().deserialize::<u32>() {
                        return Some(v as u64 * 1000); // spec: seconds
                    }
                }
            }
            None
        }
    }
}

fn dbus_poll(timeout: Arc<AtomicU64>) -> Option<&'static str> {
    let conn = zbus::blocking::Connection::session().ok()?;
    let kind = if dbus_idle_ms(&conn, 1).is_some() { 1 } else if dbus_idle_ms(&conn, 2).is_some() { 2 } else { return None };
    let name = if kind == 1 { "gnome-mutter" } else { "freedesktop-screensaver" };
    std::thread::spawn(move || {
        let mut idle = false;
        loop {
            let want = timeout.load(Ordering::Relaxed);
            if let Some(ms) = dbus_idle_ms(&conn, kind) {
                let now_idle = want > 0 && ms >= want;
                if now_idle != idle {
                    idle = now_idle;
                    emit(if idle { "idle" } else { "resumed" });
                }
            }
            std::thread::sleep(Duration::from_millis(if idle { 250 } else { 1000 }));
        }
    });
    Some(name)
}

fn start_idle(timeout: Arc<AtomicU64>) -> &'static str {
    let (tx, rx) = std::sync::mpsc::channel();
    let t2 = timeout.clone();
    let tx2 = tx.clone();
    std::thread::spawn(move || {
        // Reconnect if the Wayland connection fails after it worked once.
        let mut worked = false;
        for attempt in 0..1000u32 {
            let res = wl::run(t2.clone(), &mut || {
                if !worked { let _ = tx2.send(true); }
                worked = true;
            });
            match res {
                Err(e) if !worked => {
                    emit(&format!("log wayland idle unavailable: {e}"));
                    let _ = tx2.send(false);
                    return;
                }
                Err(e) => emit(&format!("log wayland idle error ({e}), reconnecting (attempt {})", attempt + 1)),
                Ok(()) => return,
            }
            std::thread::sleep(Duration::from_secs(2));
        }
    });
    if rx.recv_timeout(Duration::from_secs(3)).unwrap_or(false) {
        return "ext-idle-notify-v1";
    }
    dbus_poll(timeout).unwrap_or("none")
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mut name = "Screensaver".to_string();
    let mut id = "screensaver".to_string();
    let mut idle_ms: u64 = 0;
    let mut no_tray = false;
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--name" if i + 1 < args.len() => { name = args[i + 1].clone(); i += 1; }
            "--id" if i + 1 < args.len() => { id = args[i + 1].clone(); i += 1; }
            "--idle-ms" if i + 1 < args.len() => { idle_ms = args[i + 1].parse().unwrap_or(0); i += 1; }
            "--no-tray" => no_tray = true,
            "--version" => { println!("aiss-helper 1.0.0"); return; }
            _ => {}
        }
        i += 1;
    }
    let timeout = Arc::new(AtomicU64::new(idle_ms));
    let idle_backend = start_idle(timeout.clone());

    let handle = if no_tray { None } else {
        use ksni::blocking::TrayMethods;
        let t = AppTray { id: id.clone(), name: name.clone(), paused: false, tooltip: String::new() };
        match t.assume_sni_available(true).spawn() {
            Ok(h) => Some(h),
            Err(e) => { emit(&format!("log tray unavailable: {e}")); None }
        }
    };
    emit(&format!("ready tray={} idle={}", if handle.is_some() { 1 } else { 0 }, idle_backend));

    let quit = Arc::new(AtomicBool::new(false));
    let stdin = std::io::stdin();
    for line in stdin.lock().lines() {
        let Ok(line) = line else { break };
        let line = line.trim();
        if line == "quit" { quit.store(true, Ordering::Relaxed); break; }
        if let Some(v) = line.strip_prefix("idle-ms ") {
            timeout.store(v.trim().parse().unwrap_or(0), Ordering::Relaxed);
        } else if let Some(v) = line.strip_prefix("paused ") {
            let p = v.trim() == "1";
            if let Some(h) = &handle { h.update(|t| t.paused = p); }
        } else if let Some(v) = line.strip_prefix("tooltip ") {
            let s = v.to_string();
            if let Some(h) = &handle { h.update(|t| t.tooltip = s.clone()); }
        }
    }
    if let Some(h) = handle { h.shutdown().wait(); }
    std::process::exit(0);
}
