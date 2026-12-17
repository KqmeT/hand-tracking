"""HandLink の中身（画面なし）。iPhone から届いた手のデータを受け取り、SteamVR(VMT) と UE(OSC) へ送る。

受け取り方:
    USB   … Apple の USB 多重化サービス (usbmuxd) 経由で iPhone アプリの TCP 9100 番に接続
    Wi-Fi … UDP で待ち受け（既定 9100 番）

iPhone アプリの送信先が「OSC（UE など）」のとき、21点と指の曲がりから PC 側で VMT の
メッセージを作る（位置の調整・なめらかさ・奥行き推定・ピンチでトリガーはここで行う）。
送信先が「SteamVR（VMT）」のときは、届いた VMT のメッセージをそのまま VMT へ渡す。

標準ライブラリだけで動きます（Python 3.8 以降）。
"""
import math
import plistlib
import socket
import struct
import sys
import threading
import time

DEVICE_PORT = 9100           # iPhone アプリが USB 用に待ち受ける TCP ポート
VMT_ALIVE_PORT = 39571       # VMT ドライバーが /VMT/Out/Alive を送ってくるポート
HAND_TIMEOUT = 0.35          # これだけ届かなければ手を見失ったとみなす（秒）


# ---------------------------------------------------------------- OSC

def _pad_str(s):
    b = s.encode("utf-8")
    return b + b"\0" * (4 - len(b) % 4)


def osc_message(address, *args):
    tags, body = ",", b""
    for a in args:
        if isinstance(a, bool) or isinstance(a, int):
            tags += "i"; body += struct.pack(">i", int(a))
        elif isinstance(a, float):
            tags += "f"; body += struct.pack(">f", a)
        else:
            tags += "s"; body += _pad_str(str(a))
    return _pad_str(address) + _pad_str(tags) + body


def osc_bundle(messages):
    out = _pad_str("#bundle") + struct.pack(">II", 0, 1)
    for m in messages:
        out += struct.pack(">i", len(m)) + m
    return out


def _read_str(b, i):
    end = b.index(b"\0", i)
    return b[i:end].decode("utf-8", "replace"), (end + 4) & ~3


def osc_parse(b):
    """OSC パケット（バンドル可）を [(address, [args])] にする。壊れたパケットは空リスト。"""
    try:
        if b.startswith(b"#bundle"):
            i, out = 16, []
            while i + 4 <= len(b):
                (n,) = struct.unpack(">i", b[i:i + 4])
                out += osc_parse(b[i + 4:i + 4 + n])
                i += 4 + n
            return out
        addr, i = _read_str(b, 0)
        tags, i = _read_str(b, i)
        args = []
        for t in tags[1:]:
            if t == "i":
                args.append(struct.unpack(">i", b[i:i + 4])[0]); i += 4
            elif t == "f":
                args.append(struct.unpack(">f", b[i:i + 4])[0]); i += 4
            elif t == "s":
                s, i = _read_str(b, i); args.append(s)
            else:
                return []
        return [(addr, args)]
    except (ValueError, struct.error, IndexError):
        return []


# ---------------------------------------------------------------- usbmuxd (USB)

def _usbmux_socket():
    if sys.platform == "win32":
        s = socket.create_connection(("127.0.0.1", 27015), timeout=5)
    else:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(5)
        s.connect("/var/run/usbmuxd")
    return s


def _recv_exact(s, n):
    buf = b""
    while len(buf) < n:
        chunk = s.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("接続が切れました")
        buf += chunk
    return buf


_MUX = {"ClientVersionString": "hand-link", "ProgName": "hand-link"}


def _usbmux_request(s, payload):
    body = plistlib.dumps(payload)
    s.sendall(struct.pack("<IIII", 16 + len(body), 1, 8, 1) + body)
    length = struct.unpack("<IIII", _recv_exact(s, 16))[0]
    return plistlib.loads(_recv_exact(s, length - 16))


def usb_find_device():
    with _usbmux_socket() as s:
        reply = _usbmux_request(s, {**_MUX, "MessageType": "ListDevices"})
    for d in reply.get("DeviceList", []):
        props = d.get("Properties", {})
        if props.get("ConnectionType") == "USB":
            return d["DeviceID"], props.get("SerialNumber", "?")
    return None, None


def usb_connect(device_id):
    s = _usbmux_socket()
    reply = _usbmux_request(s, {**_MUX, "MessageType": "Connect", "DeviceID": device_id,
                                "PortNumber": socket.htons(DEVICE_PORT)})
    if reply.get("Number", 1) != 0:
        s.close()
        return None
    s.settimeout(1.0)
    return s


def local_ips():
    """このPCのLANのIPアドレス（Wi-Fi 接続時に iPhone へ入力する値）。"""
    ips = set()
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("10.255.255.255", 1))
            ips.add(s.getsockname()[0])
    except OSError:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ips.add(info[4][0])
    except OSError:
        pass
    return sorted(ip for ip in ips if not ip.startswith("127."))


# ---------------------------------------------------------------- 設定

DEFAULTS = {
    "usb_enabled": True,
    "wifi_enabled": True,
    "wifi_port": 9100,
    "vmt_enabled": True,
    "vmt_host": "127.0.0.1",
    "vmt_port": 39570,
    "osc_enabled": True,
    "osc_host": "127.0.0.1",
    "osc_port": 9000,
    "distance": 0.40,       # ヘッドセットから手までの距離 (m)
    "width": 0.60,          # 画面の横幅に対応する幅 (m)
    "height": 0.40,         # 画面の縦幅に対応する高さ (m)
    "offset_y": -0.15,      # 上下のずらし (m)
    "smoothing": 0.5,       # 0 = そのまま、0.9 = とてもなめらか（遅れが増える）
    "depth_enabled": False, # 手の大きさから奥行きを推定する
    "depth_ref": 0.0,       # 基準にした手の大きさ（画面に対する割合）
    "swap_hands": False,    # 左右を入れ替える
    "pinch_trigger": True,  # 親指と人差し指をつまむとトリガー
}


# ---------------------------------------------------------------- 手の状態と変換

class HandState:
    def __init__(self):
        self.points = None    # 21 × (x, y)。見えない点は None
        self.curls = [0.0] * 5
        self.updated = 0.0
        self.pos = None       # なめらかにした後の位置 (x, y, z)
        self.sent_lost = True
        self.palm_size = 0.0

    def visible(self, now):
        return self.points is not None and now - self.updated < HAND_TIMEOUT


def _dist(a, b):
    return math.hypot(a[0] - b[0], a[1] - b[1])


def palm_size(points):
    """手首→中指の付け根と、人差し指の付け根→小指の付け根の長さの平均（画像に対する割合）。"""
    p = points
    parts = []
    if p[0] and p[9]:
        parts.append(_dist(p[0], p[9]))
    if p[5] and p[17]:
        parts.append(_dist(p[5], p[17]) * 1.25)
    return sum(parts) / len(parts) if parts else 0.0


def pinch_strength(points):
    """親指先と人差し指先の近さ（0 = 離れている、1 = くっついている）。"""
    p = points
    if not (p[4] and p[8]):
        return 0.0
    size = palm_size(points)
    if size <= 0:
        return 0.0
    d = _dist(p[4], p[8]) / size
    return max(0.0, min(1.0, (0.55 - d) / (0.55 - 0.15)))


def hand_to_vmt(side, hand, cfg, first=False):
    """1つの手から VMT 用のメッセージ一覧を作る。位置のなめらかさはここで更新する。"""
    left = side == "left"
    idx, enable = (1, 5) if left else (2, 6)
    msgs = []
    w = hand.points[0] if hand.points else None
    if w:
        x = (w[0] - 0.5) * cfg["width"]
        y = (0.5 - w[1]) * cfg["height"] + cfg["offset_y"]
        z = cfg["distance"]
        if cfg["depth_enabled"] and cfg["depth_ref"] > 0 and hand.palm_size > 0:
            z = cfg["distance"] * max(0.4, min(2.5, cfg["depth_ref"] / hand.palm_size))
            # 手が遠いほど画面上の動きは大きな移動になる
            x *= z / cfg["distance"]
            y = (y - cfg["offset_y"]) * z / cfg["distance"] + cfg["offset_y"]
        target = (x, y, z)
        a = max(0.0, min(0.95, cfg["smoothing"]))
        if hand.pos is None or first:
            hand.pos = target
        else:
            hand.pos = tuple(p * a + t * (1 - a) for p, t in zip(hand.pos, target))
        px, py, pz = hand.pos
        msgs.append(osc_message("/VMT/Follow/Unity", idx, enable, 0.0,
                                float(px), float(py), float(pz), 0.0, 0.0, 0.0, 1.0, "HMD"))
    # ボーン: 0 = 手首, 1 親指 … 5 小指。値は 0 = 握る, 1 = 開く
    msgs.append(osc_message("/VMT/Skeleton/Scalar", idx, 0, 1.0, 0, 0))
    for k, c in enumerate(hand.curls[:5]):
        msgs.append(osc_message("/VMT/Skeleton/Scalar", idx, k + 1, float(1 - c), 0, 0))
    msgs.append(osc_message("/VMT/Skeleton/Apply", idx, 0.0))
    if cfg["pinch_trigger"] and hand.points:
        msgs.append(osc_message("/VMT/Input/Trigger", idx, 0, 0.0, float(pinch_strength(hand.points))))
    return msgs


def lost_to_vmt(side):
    """見失ったとき: コントローラーは残し、手を開いてトリガーを離す。"""
    idx = 1 if side == "left" else 2
    msgs = [osc_message("/VMT/Skeleton/Scalar", idx, b, 1.0, 0, 0) for b in range(6)]
    msgs.append(osc_message("/VMT/Skeleton/Apply", idx, 0.0))
    msgs.append(osc_message("/VMT/Input/Trigger", idx, 0, 0.0, 0.0))
    return msgs


# ---------------------------------------------------------------- 本体

class HandLink:
    """受信スレッドを動かし、状態を保持する。画面側は status() を定期的に読む。"""

    def __init__(self, cfg, log=print):
        self.cfg = dict(DEFAULTS, **cfg)
        self.log = log
        self.lock = threading.Lock()
        self.hands = {"left": HandState(), "right": HandState()}
        self.out = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.running = False
        self.usb_status = "停止中"
        self.wifi_status = "停止中"
        self.vmt_alive = 0.0
        self.vmt_version = ""
        self.phone_mode = ""        # "osc" / "vmt"
        self.source = ""           # 最後に届いた経路 "USB" / "Wi-Fi"
        self.last_packet = 0.0
        self._count = 0
        self._rate_t0 = time.time()
        self.rate = 0.0
        self._threads = []
        self._wifi_sock = None

    # --- 制御
    def start(self):
        self.running = True
        for target in (self._usb_loop, self._wifi_loop, self._vmt_alive_loop, self._watchdog_loop):
            t = threading.Thread(target=target, daemon=True)
            t.start()
            self._threads.append(t)

    def stop(self):
        self.running = False

    def update_config(self, **kw):
        with self.lock:
            restart_wifi = "wifi_port" in kw and kw["wifi_port"] != self.cfg["wifi_port"]
            self.cfg.update(kw)
        if restart_wifi and self._wifi_sock:
            try:
                self._wifi_sock.close()
            except OSError:
                pass

    def calibrate_depth(self):
        """今の手の大きさを「距離 = distance」の基準にする。"""
        with self.lock:
            sizes = [h.palm_size for h in self.hands.values() if h.visible(time.time()) and h.palm_size > 0]
            if not sizes:
                return False
            self.cfg["depth_ref"] = sum(sizes) / len(sizes)
            self.cfg["depth_enabled"] = True
            return True

    # --- 受信
    def _usb_loop(self):
        last = None
        def status(msg):
            nonlocal last
            self.usb_status = msg
            if msg != last:
                self.log("[USB] " + msg)
                last = msg
        while self.running:
            if not self.cfg["usb_enabled"]:
                status("オフ")
                time.sleep(0.5)
                continue
            try:
                device_id, serial = usb_find_device()
            except OSError:
                if sys.platform == "win32":
                    status("Apple の USB サービスが見つかりません（「Apple Devices」か iTunes が必要）")
                else:
                    status("Apple の USB サービスに接続できません")
                time.sleep(3)
                continue
            if device_id is None:
                status("iPhone を USB でつないでください")
                time.sleep(1.5)
                continue
            try:
                s = usb_connect(device_id)
            except OSError:
                s = None
            if s is None:
                status("iPhone を検出。アプリの「PC連携」で USBケーブル を選び送信をオンに")
                time.sleep(1.5)
                continue
            status(f"接続中（iPhone {serial[-4:]}）")
            try:
                buf = b""
                while self.running and self.cfg["usb_enabled"]:
                    try:
                        chunk = s.recv(65536)
                    except socket.timeout:
                        continue
                    if not chunk:
                        raise ConnectionError
                    buf += chunk
                    while len(buf) >= 4:
                        (n,) = struct.unpack(">I", buf[:4])
                        if len(buf) < 4 + n:
                            break
                        self.handle_packet(buf[4:4 + n], "USB")
                        buf = buf[4 + n:]
            except (ConnectionError, OSError):
                status("iPhone との接続が切れました。再接続を待っています…")
            finally:
                s.close()
            time.sleep(0.5)

    def _wifi_loop(self):
        while self.running:
            if not self.cfg["wifi_enabled"]:
                self.wifi_status = "オフ"
                time.sleep(0.5)
                continue
            port = self.cfg["wifi_port"]
            try:
                sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                sock.bind(("0.0.0.0", port))
                sock.settimeout(0.5)
            except OSError as e:
                self.wifi_status = f"ポート {port} を開けません（{e.strerror or e}）"
                time.sleep(3)
                continue
            self._wifi_sock = sock
            self.wifi_status = f"UDP {port} 番で待ち受け中"
            self.log(f"[Wi-Fi] UDP {port} 番で待ち受けを開始")
            try:
                while self.running and self.cfg["wifi_enabled"] and self.cfg["wifi_port"] == port:
                    try:
                        data, _ = sock.recvfrom(65535)
                    except socket.timeout:
                        continue
                    self.handle_packet(data, "Wi-Fi")
            except OSError:
                pass
            finally:
                sock.close()
                self._wifi_sock = None

    def _vmt_alive_loop(self):
        """同じPCの VMT が動いているかを /VMT/Out/Alive で確かめる（ポートが使用中なら諦める）。"""
        try:
            sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            sock.bind(("127.0.0.1", VMT_ALIVE_PORT))
            sock.settimeout(0.5)
        except OSError:
            return
        while self.running:
            try:
                data, _ = sock.recvfrom(65535)
            except socket.timeout:
                continue
            except OSError:
                return
            for addr, args in osc_parse(data):
                if addr == "/VMT/Out/Alive":
                    self.vmt_alive = time.time()
                    if args:
                        self.vmt_version = str(args[0])

    def _watchdog_loop(self):
        while self.running:
            now = time.time()
            with self.lock:
                for side, h in self.hands.items():
                    if not h.sent_lost and not h.visible(now):
                        h.sent_lost = True
                        h.pos = None
                        if self.cfg["vmt_enabled"] and self.phone_mode == "osc":
                            self._send_vmt(osc_bundle(lost_to_vmt(side)))
                if now - self._rate_t0 >= 1.0:
                    self.rate = self._count / (now - self._rate_t0)
                    self._count, self._rate_t0 = 0, now
            time.sleep(0.05)

    # --- 処理
    def _send_vmt(self, data):
        try:
            self.out.sendto(data, (self.cfg["vmt_host"], int(self.cfg["vmt_port"])))
        except OSError:
            pass

    def _send_osc(self, data):
        try:
            self.out.sendto(data, (self.cfg["osc_host"], int(self.cfg["osc_port"])))
        except OSError:
            pass

    def handle_packet(self, packet, source):
        now = time.time()
        msgs = osc_parse(packet)
        if not msgs:
            return
        with self.lock:
            self.last_packet = now
            self.source = source
            self._count += 1
            cfg = self.cfg
            if any(a.startswith("/VMT/") for a, _ in msgs):
                # iPhone 側で VMT 形式にしたもの: そのまま渡す
                self.phone_mode = "vmt"
                if cfg["vmt_enabled"]:
                    self._send_vmt(packet)
                return
            self.phone_mode = "osc"
            if cfg["osc_enabled"]:
                self._send_osc(packet)
            touched = set()
            for addr, args in msgs:
                parts = addr.split("/")
                if len(parts) != 4 or parts[1] != "hand" or parts[2] not in ("left", "right"):
                    continue
                side = parts[2]
                if cfg["swap_hands"]:
                    side = "right" if side == "left" else "left"
                h = self.hands[side]
                kind = parts[3]
                if kind == "landmarks" and len(args) >= 63:
                    h.points = [None if args[i * 3] < 0 else (args[i * 3], args[i * 3 + 1]) for i in range(21)]
                    h.palm_size = palm_size(h.points)
                    touched.add(side)
                elif kind == "curl" and len(args) >= 5:
                    h.curls = [float(max(0.0, min(1.0, c))) for c in args[:5]]
                    touched.add(side)
                elif kind == "present" and args and args[0] == 0:
                    h.updated = 0.0
            for side in touched:
                h = self.hands[side]
                first = h.sent_lost
                h.updated = now
                h.sent_lost = False
                if cfg["vmt_enabled"] and h.points:
                    self._send_vmt(osc_bundle(hand_to_vmt(side, h, cfg, first)))

    # --- 画面用
    def snapshot(self):
        now = time.time()
        with self.lock:
            hands = {}
            for side, h in self.hands.items():
                vis = h.visible(now)
                hands[side] = {
                    "visible": vis,
                    "points": list(h.points) if (vis and h.points) else None,
                    "curls": list(h.curls) if vis else [0.0] * 5,
                    "pinch": pinch_strength(h.points) if (vis and h.points) else 0.0,
                    "pos": h.pos,
                }
            return {
                "usb": self.usb_status,
                "wifi": self.wifi_status,
                "receiving": now - self.last_packet < 1.0,
                "source": self.source,
                "rate": self.rate,
                "phone_mode": self.phone_mode,
                "vmt_alive": now - self.vmt_alive < 5.0,
                "vmt_version": self.vmt_version,
                "hands": hands,
            }
