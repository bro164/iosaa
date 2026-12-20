#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Quest VR — ПК-мост для SteamVR.

  iPhone ──UDP 9943──► server.py ──UDP 127.0.0.1:9945──► драйвер SteamVR (quest_bridge)
  iPhone ◄─TCP 9944── server.py  ◄── захват окна/экрана SteamVR (SBS, JPEG)

Принимает позу головы, руки, кнопки и «ходьбу» от iPhone, сглаживает руки фильтром One Euro,
отдаёт всё драйверу (HMD + 2 виртуальных контроллера Vive) и стримит картинку SteamVR обратно.
Работает, пока вы вручную не закроете процесс (Ctrl+C / закрыть окно).
"""
from __future__ import annotations

import argparse
import ctypes
import json
import math
import os
import socket
import struct
import sys
import threading
import time

try:
    import cv2
    import mss
    import numpy as np
    import psutil
except ImportError as exc:  # pragma: no cover
    sys.exit("Не установлен модуль '%s'. Выполните: pip install -r requirements.txt" % exc.name)

# --- протокол --------------------------------------------------------------
HDR = struct.Struct("<4sI4f2f")          # QVR2, seq, head quat xyzw, move xy
HAND = struct.Struct("<B3f4f2f")         # flags, pos, quat xyzw, trigger, grip
IN_LEN = HDR.size + 2 * HAND.size        # 106
DRV_HDR = struct.Struct("<4sI3f4f2f")    # QVD2, seq, head pos, head quat xyzw, move xy
MAGIC_IN = b"QVR2"
MAGIC_DRV = b"QVD2"


# --- кватернионы (x, y, z, w) ----------------------------------------------
def qmul(a, b):
    ax, ay, az, aw = a
    bx, by, bz, bw = b
    return (aw * bx + ax * bw + ay * bz - az * by,
            aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw,
            aw * bw - ax * bx - ay * by - az * bz)


def qconj(q):
    return (-q[0], -q[1], -q[2], q[3])


def qnorm(q):
    n = math.sqrt(sum(c * c for c in q)) or 1.0
    return tuple(c / n for c in q)


def qrot(q, v):
    r = qmul(qmul(q, (v[0], v[1], v[2], 0.0)), qconj(q))
    return (r[0], r[1], r[2])


# --- фильтр One Euro ---------------------------------------------------------
def _alpha(cutoff, dt):
    tau = 1.0 / (2.0 * math.pi * cutoff)
    return 1.0 / (1.0 + tau / dt)


class OneEuro:
    def __init__(self, min_cutoff=1.0, beta=0.0, d_cutoff=1.0):
        self.min_cutoff, self.beta, self.d_cutoff = min_cutoff, beta, d_cutoff
        self.reset()

    def reset(self):
        self.x = None
        self.dx = 0.0
        self.t = None

    def __call__(self, x, t):
        if self.x is None:
            self.x, self.t = x, t
            return x
        dt = max(t - self.t, 1e-3)
        a_d = _alpha(self.d_cutoff, dt)
        self.dx = a_d * ((x - self.x) / dt) + (1 - a_d) * self.dx
        a = _alpha(self.min_cutoff + self.beta * abs(self.dx), dt)
        self.x = a * x + (1 - a) * self.x
        self.t = t
        return self.x


class OneEuroVec:
    def __init__(self, n, min_cutoff, beta):
        self.f = [OneEuro(min_cutoff, beta) for _ in range(n)]

    def reset(self):
        for f in self.f:
            f.reset()

    def __call__(self, v, t):
        return tuple(f(c, t) for f, c in zip(self.f, v))


class OneEuroQuat(OneEuroVec):
    def __init__(self, min_cutoff, beta):
        super().__init__(4, min_cutoff, beta)
        self.prev = None

    def reset(self):
        super().reset()
        self.prev = None

    def __call__(self, q, t):
        if self.prev is not None and sum(a * b for a, b in zip(q, self.prev)) < 0:
            q = tuple(-c for c in q)
        out = qnorm(super().__call__(q, t))
        self.prev = out
        return out


# --- мост: iPhone → драйвер --------------------------------------------------
class Bridge:
    def __init__(self, a):
        self.a = a
        self.head_f = OneEuroQuat(a.head_cutoff, 0.01)
        self.pos_f = [OneEuroVec(3, a.min_cutoff, a.beta) for _ in range(2)]
        self.rot_f = [OneEuroQuat(a.min_cutoff * 1.5, a.beta * 0.4) for _ in range(2)]
        self.out = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.drv = ("127.0.0.1", a.driver_port)
        self.seq = 0
        self.rx = 0
        self.last_rx = 0.0
        self.last_addr = None

    def handle(self, data, t, addr):
        if len(data) != IN_LEN or data[:4] != MAGIC_IN:
            return
        self.rx += 1
        self.last_rx = time.time()
        self.last_addr = addr
        v = HDR.unpack_from(data, 0)
        head = qnorm(v[2:6]) if self.a.no_filter else self.head_f(qnorm(v[2:6]), t)
        move = (v[6], v[7])
        origin = (0.0, self.a.head_height, 0.0)

        hands = []
        for i in range(2):
            f = HAND.unpack_from(data, HDR.size + i * HAND.size)
            flags, p, q, trig, grip = f[0], f[1:4], f[4:8], f[8], f[9]
            if flags & 1:
                p = tuple(p)
                if self.a.hand_gain != 1.0:
                    rel = qrot(qconj(head), tuple(p[k] - origin[k] for k in range(3)))
                    rel = tuple(c * self.a.hand_gain for c in rel)
                    w = qrot(head, rel)
                    p = tuple(origin[k] + w[k] for k in range(3))
                q = qnorm(q)
                if not self.a.no_filter:
                    p = self.pos_f[i](p, t)
                    q = self.rot_f[i](q, t)
            else:
                self.pos_f[i].reset()
                self.rot_f[i].reset()
                p, q = (0.0, 0.0, 0.0), (0.0, 0.0, 0.0, 1.0)
            hands.append(HAND.pack(flags, *p, *q, trig, grip))

        self.seq += 1
        pkt = DRV_HDR.pack(MAGIC_DRV, self.seq, *origin, *head, *move) + b"".join(hands)
        try:
            self.out.sendto(pkt, self.drv)
        except OSError:
            pass


def udp_loop(bridge, port, stop):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", port))
    s.settimeout(0.5)
    while not stop.is_set():
        try:
            data, addr = s.recvfrom(1024)
        except socket.timeout:
            continue
        except OSError:
            continue
        bridge.handle(data, time.perf_counter(), addr)


# --- видео: SteamVR → iPhone -------------------------------------------------
class ClientSlot:
    def __init__(self):
        self.lock = threading.Lock()
        self.conn = None
        self.addr = None

    def set(self, conn, addr):
        with self.lock:
            old, self.conn, self.addr = self.conn, conn, addr
        if old:
            self._close(old)

    def get(self):
        with self.lock:
            return self.conn

    def drop(self, conn, notify=False):
        with self.lock:
            if self.conn is conn:
                self.conn = None
        if notify:
            try:
                conn.sendall(struct.pack(">I", 0))
            except OSError:
                pass
        self._close(conn)

    @staticmethod
    def _close(conn):
        try:
            conn.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        try:
            conn.close()
        except OSError:
            pass


def accept_loop(slot, port, stop):
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", port))
    srv.listen(1)
    srv.settimeout(0.5)
    while not stop.is_set():
        try:
            conn, addr = srv.accept()
        except socket.timeout:
            continue
        except OSError:
            continue
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        slot.set(conn, addr)
        print("[video] iPhone подключился:", addr[0])


_proc_cache = {}


def _proc_name(pid):
    if pid not in _proc_cache:
        try:
            _proc_cache[pid] = psutil.Process(pid).name().lower()
        except Exception:  # noqa: BLE001
            _proc_cache[pid] = ""
    return _proc_cache[pid]


def list_windows():
    """Все видимые окна: (hwnd, заголовок, процесс, (x, y, w, h)) — клиентская область."""
    if os.name != "nt":
        return []
    import ctypes.wintypes as wt
    user32 = ctypes.windll.user32
    out = []

    @ctypes.WINFUNCTYPE(ctypes.c_bool, wt.HWND, wt.LPARAM)
    def cb(hwnd, _lparam):
        if user32.IsWindowVisible(hwnd) and not user32.IsIconic(hwnd):
            n = user32.GetWindowTextLengthW(hwnd)
            buf = ctypes.create_unicode_buffer(n + 1)
            if n:
                user32.GetWindowTextW(hwnd, buf, n + 1)
            r = wt.RECT()
            user32.GetClientRect(hwnd, ctypes.byref(r))
            pt = wt.POINT(0, 0)
            user32.ClientToScreen(hwnd, ctypes.byref(pt))
            w, h = r.right - r.left, r.bottom - r.top
            if w >= 128 and h >= 128:
                pid = wt.DWORD(0)
                user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
                out.append((hwnd, buf.value, _proc_name(pid.value), (pt.x, pt.y, w, h)))
        return True

    user32.EnumWindows(cb, 0)
    return out


def driver_rect():
    """Прямоугольник окна шлема из настроек драйвера quest_bridge (на случай, если окно не нашлось)."""
    p = os.path.expandvars(r"%LOCALAPPDATA%\openvr\openvrpaths.vrpath")
    try:
        with open(p, encoding="utf-8") as f:
            dirs = json.load(f).get("external_drivers") or []
        for d in dirs:
            if os.path.basename(os.path.normpath(d)).lower() == "quest_bridge":
                with open(os.path.join(d, "resources", "settings", "default.vrsettings"), encoding="utf-8") as f:
                    c = json.load(f)["driver_quest_bridge"]
                return (int(c["windowX"]), int(c["windowY"]), int(c["windowWidth"]), int(c["windowHeight"]))
    except (OSError, ValueError, KeyError):
        pass
    return None


def pick_source(a, titles):
    """Возвращает (прямоугольник, описание, hwnd) или (None, ..., None) для захвата монитора."""
    if a.source == "monitor":
        return None, "монитор %d" % a.monitor, None
    wins = list_windows()
    best = None
    for hwnd, title, proc, rect in wins:                      # 1) окно процесса vrcompositor.exe
        if proc == "vrcompositor.exe" and (best is None or rect[2] * rect[3] > best[3][2] * best[3][3]):
            best = (hwnd, title, proc, rect)
    if best is None:                                           # 2) по части заголовка
        for hwnd, title, proc, rect in wins:
            if any(t.lower() in title.lower() for t in titles) and (best is None or rect[2] * rect[3] > best[3][2] * best[3][3]):
                best = (hwnd, title, proc, rect)
    if best:
        return best[3], "окно «%s» (%s)" % (best[1] or "без названия", best[2]), best[0]
    r = driver_rect()                                          # 3) по настройкам драйвера
    if r and steamvr_running():
        return r, "область из настроек драйвера", None
    return None, "монитор %d (окно SteamVR не найдено)" % a.monitor, None


def make_topmost(hwnd):
    try:
        # HWND_TOPMOST = -1; SWP_NOSIZE|SWP_NOMOVE|SWP_NOACTIVATE = 0x0001|0x0002|0x0010
        ctypes.windll.user32.SetWindowPos(hwnd, -1, 0, 0, 0, 0, 0x0013)
    except Exception:  # noqa: BLE001
        pass


def video_loop(a, slot, stop):
    sct = mss.mss()          # mss нужно создавать в том же потоке, где идёт захват
    rect, rect_t, last_desc, topmost_done = None, 0.0, None, set()
    period = 1.0 / a.fps
    titles = [t.strip() for t in a.window_title.split(",") if t.strip()]
    while not stop.is_set():
        t0 = time.perf_counter()
        conn = slot.get()
        if conn is None:
            time.sleep(0.05)
            continue
        if t0 - rect_t > 1.0:
            rect_t = t0
            rect, desc, hwnd = pick_source(a, titles)
            if desc != last_desc:
                print("[video] источник кадра:", desc, "" if rect is None else "%dx%d @%d,%d" % (rect[2], rect[3], rect[0], rect[1]))
                last_desc = desc
            if hwnd and a.topmost and hwnd not in topmost_done:
                make_topmost(hwnd)
                topmost_done.add(hwnd)
        region = ({"left": rect[0], "top": rect[1], "width": rect[2], "height": rect[3]}
                  if rect else sct.monitors[min(a.monitor, len(sct.monitors) - 1)])
        try:
            frame = cv2.cvtColor(np.asarray(sct.grab(region)), cv2.COLOR_BGRA2BGR)
        except Exception as exc:  # noqa: BLE001
            print("[video] ошибка захвата:", exc)
            time.sleep(0.5)
            continue
        h, w = frame.shape[:2]
        is_sbs = a.mode == "sbs" or (a.mode == "auto" and w / h >= 1.7)
        if is_sbs:
            out = cv2.resize(frame, (a.width, a.height), interpolation=cv2.INTER_LINEAR)
            if a.swap_eyes:
                half = a.width // 2
                out = np.hstack((out[:, half:], out[:, :half]))
        else:
            half_img = cv2.resize(frame, (a.width // 2, a.height), interpolation=cv2.INTER_LINEAR)
            out = np.hstack((half_img, half_img))
        ok, buf = cv2.imencode(".jpg", out, [cv2.IMWRITE_JPEG_QUALITY, a.quality])
        if ok:
            data = buf.tobytes()
            try:
                conn.sendall(struct.pack(">I", len(data)) + data)
            except OSError:
                print("[video] iPhone отключился")
                slot.drop(conn)
        dt = time.perf_counter() - t0
        if dt < period:
            time.sleep(period - dt)


# --- служебное ----------------------------------------------------------------
def steamvr_running():
    names = {"vrserver.exe", "vrcompositor.exe", "vrserver", "vrcompositor"}
    for p in psutil.process_iter(["name"]):
        if (p.info.get("name") or "").lower() in names:
            return True
    return False


def watch_steamvr(slot, stop):
    was = False
    while not stop.is_set():
        now = steamvr_running()
        if was and not now:
            conn = slot.get()
            if conn:
                print("[steamvr] SteamVR закрыт — сообщаю iPhone и возвращаю его в лобби")
                slot.drop(conn, notify=True)
        was = now
        stop.wait(1.0)


def stats_loop(bridge, slot, stop):
    last = 0
    while not stop.wait(5.0):
        rate = (bridge.rx - last) / 5.0
        last = bridge.rx
        print("[stat] трекинг: %.0f пакетов/с | видео-клиент: %s | SteamVR: %s" % (
            rate, "да" if slot.get() else "нет", "запущен" if steamvr_running() else "не запущен"))


def local_ips():
    ips = set()
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("10.255.255.255", 1))
        ips.add(s.getsockname()[0])
        s.close()
    except OSError:
        pass
    try:
        ips.update(socket.gethostbyname_ex(socket.gethostname())[2])
    except OSError:
        pass
    return sorted(i for i in ips if not i.startswith("127."))


def driver_registered():
    p = os.path.expandvars(r"%LOCALAPPDATA%\openvr\openvrpaths.vrpath")
    try:
        with open(p, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return None
    dirs = data.get("external_drivers") or []
    return any(os.path.basename(os.path.normpath(d)).lower() == "quest_bridge" for d in dirs)


def main():
    ap = argparse.ArgumentParser(description="Quest VR PC bridge для SteamVR")
    ap.add_argument("--udp-port", type=int, default=9943)
    ap.add_argument("--tcp-port", type=int, default=9944)
    ap.add_argument("--driver-port", type=int, default=9945)
    ap.add_argument("--head-height", type=float, default=1.6, help="высота головы в SteamVR, м")
    ap.add_argument("--hand-gain", type=float, default=1.0, help="множитель дальности рук от головы")
    ap.add_argument("--min-cutoff", type=float, default=1.2, help="One Euro: меньше = плавнее руки")
    ap.add_argument("--beta", type=float, default=0.05, help="One Euro: больше = меньше задержка при быстрых движениях")
    ap.add_argument("--head-cutoff", type=float, default=4.0)
    ap.add_argument("--no-filter", action="store_true", help="отключить сглаживание")
    ap.add_argument("--fps", type=int, default=60)
    ap.add_argument("--width", type=int, default=1920, help="ширина SBS-кадра (оба глаза)")
    ap.add_argument("--height", type=int, default=960)
    ap.add_argument("--quality", type=int, default=70, help="JPEG 1-100")
    ap.add_argument("--source", choices=["auto", "window", "monitor"], default="auto")
    ap.add_argument("--window-title", default="Headset Window,VR View",
                    help="части заголовка окна SteamVR через запятую")
    ap.add_argument("--monitor", type=int, default=1)
    ap.add_argument("--mode", choices=["auto", "sbs", "mono"], default="auto",
                    help="sbs: кадр уже содержит оба глаза; mono: продублировать на оба глаза")
    ap.add_argument("--swap-eyes", action="store_true")
    ap.add_argument("--no-topmost", dest="topmost", action="store_false",
                    help="не поднимать окно шлема поверх остальных (иначе его могут перекрыть → чёрный кадр)")
    ap.add_argument("--list-windows", action="store_true", help="показать видимые окна и выйти")
    ap.add_argument("--no-steamvr-watch", action="store_true")
    a = ap.parse_args()

    if a.list_windows:
        for hwnd, title, proc, rect in list_windows():
            print("%-22s %-36s %dx%d @%d,%d" % (proc, title[:36], rect[2], rect[3], rect[0], rect[1]))
        return

    stop = threading.Event()
    slot = ClientSlot()
    bridge = Bridge(a)

    print("=== Quest VR PC bridge ===")
    print("IP этого ПК (введите в приложении на iPhone):", ", ".join(local_ips()) or "не определён")
    print("Порты: UDP %d (трекинг), TCP %d (видео). Разрешите их в брандмауэре Windows." % (a.udp_port, a.tcp_port))
    reg = driver_registered()
    if reg is False:
        print("ВНИМАНИЕ: драйвер quest_bridge не зарегистрирован в SteamVR → запустите install-driver.bat")
    elif reg is None:
        print("(не удалось проверить регистрацию драйвера — SteamVR ещё не запускался?)")
    else:
        print("Драйвер quest_bridge зарегистрирован в SteamVR.")
    print("Закройте это окно или нажмите Ctrl+C, чтобы остановить мост.\n")

    threads = [
        threading.Thread(target=udp_loop, args=(bridge, a.udp_port, stop), daemon=True),
        threading.Thread(target=accept_loop, args=(slot, a.tcp_port, stop), daemon=True),
        threading.Thread(target=video_loop, args=(a, slot, stop), daemon=True),
        threading.Thread(target=stats_loop, args=(bridge, slot, stop), daemon=True),
    ]
    if not a.no_steamvr_watch:
        threads.append(threading.Thread(target=watch_steamvr, args=(slot, stop), daemon=True))
    for t in threads:
        t.start()
    try:
        while True:
            time.sleep(0.5)
    except KeyboardInterrupt:
        pass
    finally:
        stop.set()
        conn = slot.get()
        if conn:
            slot.drop(conn, notify=True)
        print("Мост остановлен.")


if __name__ == "__main__":
    main()
