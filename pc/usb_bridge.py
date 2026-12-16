"""USBケーブルでつないだiPhoneから手のデータを受け取り、PC内の UE / SteamVR(VMT) へ渡す中継ツール。

使い方:
    python usb_bridge.py                 # OSC は 9000 番、VMT は 39570 番へ自動で振り分け
    python usb_bridge.py --osc-port 8000 # UE 側のポートを変える場合

必要なもの:
    - Windows: 「Apple Devices」アプリ（Microsoft Store）か iTunes。iPhone を USB でつなぎ「このコンピュータを信頼」
    - macOS: 追加の準備は不要
    - Python 3.8 以降（標準ライブラリだけで動きます）

仕組み: Apple の USB 多重化サービス (usbmuxd) を通して iPhone アプリの TCP 9100 番に接続し、
届いた OSC パケット(4バイト長さ + 本体)を、PC 内の UDP ポートへそのまま送ります。
"""
import argparse
import os
import plistlib
import socket
import struct
import sys
import time

DEVICE_PORT = 9100


def usbmux_socket():
    if sys.platform == "win32":
        s = socket.create_connection(("127.0.0.1", 27015), timeout=5)
    else:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(5)
        s.connect("/var/run/usbmuxd")
    return s


def recv_exact(s, n):
    buf = b""
    while len(buf) < n:
        chunk = s.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("接続が切れました")
        buf += chunk
    return buf


def usbmux_request(s, payload, tag=1):
    body = plistlib.dumps(payload)
    s.sendall(struct.pack("<IIII", 16 + len(body), 1, 8, tag) + body)
    length, _version, _type, _tag = struct.unpack("<IIII", recv_exact(s, 16))
    return plistlib.loads(recv_exact(s, length - 16))


BASE = {"ClientVersionString": "hand-tracking-bridge", "ProgName": "hand-tracking-bridge"}


def find_usb_device():
    with usbmux_socket() as s:
        reply = usbmux_request(s, {**BASE, "MessageType": "ListDevices"})
    for d in reply.get("DeviceList", []):
        props = d.get("Properties", {})
        if props.get("ConnectionType") == "USB":
            return d["DeviceID"], props.get("SerialNumber", "?")
    return None, None


def connect_device(device_id):
    s = usbmux_socket()
    reply = usbmux_request(s, {**BASE, "MessageType": "Connect", "DeviceID": device_id,
                               "PortNumber": socket.htons(DEVICE_PORT)})
    if reply.get("Number", 1) != 0:
        s.close()
        return None
    s.settimeout(None)
    return s


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--osc-port", type=int, default=9000, help="UE などへの送り先ポート (既定 9000)")
    ap.add_argument("--vmt-port", type=int, default=39570, help="Virtual Motion Tracker のポート (既定 39570)")
    ap.add_argument("--host", default="127.0.0.1", help="送り先 (既定 127.0.0.1)")
    args = ap.parse_args()

    out = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    last_msg = ""

    def status(msg):
        nonlocal last_msg
        if msg != last_msg:
            print(msg, flush=True)
            last_msg = msg

    while True:
        try:
            device_id, serial = find_usb_device()
        except OSError:
            status("Apple の USB サービスが見つかりません。Windows では「Apple Devices」か iTunes を入れてください。")
            time.sleep(3)
            continue
        if device_id is None:
            status("USB でつながった iPhone を待っています…")
            time.sleep(2)
            continue
        s = connect_device(device_id)
        if s is None:
            status("iPhone は見つかりました。アプリを開き「PC連携」で USB ケーブルを選んで送信をオンにしてください。")
            time.sleep(2)
            continue
        status(f"iPhone ({serial}) に接続しました。OSC → {args.host}:{args.osc_port} / VMT → {args.host}:{args.vmt_port}")
        count, t0 = 0, time.time()
        try:
            while True:
                (n,) = struct.unpack(">I", recv_exact(s, 4))
                packet = recv_exact(s, n)
                port = args.vmt_port if b"/VMT/" in packet else args.osc_port
                out.sendto(packet, (args.host, port))
                count += 1
                if time.time() - t0 >= 5:
                    print(f"  {count / (time.time() - t0):.0f} パケット/秒", flush=True)
                    count, t0 = 0, time.time()
        except (ConnectionError, OSError):
            status("iPhone との接続が切れました。再接続を待っています…")
        finally:
            s.close()
        time.sleep(1)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
