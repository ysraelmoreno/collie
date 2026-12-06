#!/usr/bin/env python3
"""de-0 Android: tempo do toque até o primeiro quadro diferente, por caminho.

  measure.py grpc   [--fmt rgb|png] [--mmap] [--width 360]   tela por streamScreenshot, toque por sendTouch (gRPC)
  measure.py scrcpy                                          o caminho de hoje: scrcpy-server 5.0.1 com os args do Collie,
                                                             H.264 decodificado pacote a pacote (PyAV/libavcodec, 1 thread, low_delay), toque pelo canal de controle

Tudo em memória: nenhum quadro vai para o disco (o --mmap usa um único buffer de um quadro, sobrescrito).
Toque num ponto inofensivo (padrão: vão entre cartões na home de Ajustes) com show_touches=1: o ponto do dedo é o quadro diferente.
Imprime uma linha JSON com mediana/p95 do toque, fps do arrasto ao vivo e CPU/memória do leitor.
"""
import argparse, json, os, re, resource, socket, struct, subprocess, sys, tempfile, threading, time, mmap
import numpy as np

SDK = os.path.expanduser("~/Library/Android/sdk")
ADB = f"{SDK}/platform-tools/adb"
PROTO_DIR = f"{SDK}/emulator/lib"
SERIAL = "emulator-5554"
DEV_W, DEV_H = 1440, 3040
JAR = os.path.join(os.path.dirname(__file__), "../../../vendor/scrcpy-server")
REMOTE_JAR = "/data/local/tmp/de0-scrcpy-server.jar"   # não o do Collie (collie-scrcpy-server.jar)


def adb(*a, check=True):
    return subprocess.run([ADB, "-s", SERIAL, *a], capture_output=True, text=True, check=check).stdout


class Frames:
    """Último quadro (cinza, numpy) + condição; o leitor chama push()."""
    def __init__(self):
        self.cv = threading.Condition()
        self.frame, self.t, self.count = None, 0.0, 0

    def push(self, f):
        with self.cv:
            self.frame, self.t, self.count = f, time.perf_counter(), self.count + 1
            self.cv.notify_all()

    def wait_state(self, region, pred, after, timeout):
        """Primeiro quadro recebido depois de `after` cuja região (média) satisfaz `pred`; devolve o instante de chegada."""
        end = time.perf_counter() + timeout
        seen = -1
        with self.cv:
            while True:
                if self.count != seen and self.t > after and self.frame is not None:
                    seen = self.count
                    if pred(float(crop(self.frame, region).mean())):
                        return self.t
                left = end - time.perf_counter()
                if left <= 0:
                    return None
                self.cv.wait(left)


def crop(f, r):
    x0, y0, x1, y1 = r
    return f[y0:y1, x0:x1].astype(np.int16)


# ---------- gRPC ----------
def grpc_stubs():
    out = tempfile.mkdtemp(prefix="de0-proto-")
    from grpc_tools import protoc
    import grpc_tools
    inc = os.path.join(os.path.dirname(grpc_tools.__file__), "_proto")
    rc = protoc.main(["protoc", f"-I{PROTO_DIR}", f"-I{inc}", f"--python_out={out}", f"--grpc_python_out={out}",
                      f"{PROTO_DIR}/emulator_controller.proto"])
    assert rc == 0, "protoc falhou"
    sys.path.insert(0, out)
    import emulator_controller_pb2 as pb, emulator_controller_pb2_grpc as pbg
    return pb, pbg


def discovery():
    run = os.path.expanduser("~/Library/Caches/TemporaryItems/avd/running")
    for n in os.listdir(run):
        if n.startswith("pid_") and n.endswith(".ini"):
            kv = dict(l.split("=", 1) for l in open(os.path.join(run, n)).read().splitlines() if "=" in l)
            if kv.get("port.serial") == SERIAL.split("-")[1]:
                return int(kv["grpc.port"]), kv.get("grpc.token")
    raise SystemExit("emulador sem arquivo de descoberta em " + run)


class GrpcPath:
    def __init__(self, fmt, use_mmap, width):
        import grpc
        self.pb, pbg = grpc_stubs()
        port, token = discovery()
        self.ch = grpc.insecure_channel(f"localhost:{port}", options=[("grpc.max_receive_message_length", 64 << 20)])
        self.md = [("authorization", f"Bearer {token}")] if token else []
        self.stub = pbg.EmulatorControllerStub(self.ch)
        self.frames = Frames()
        self.fmt, self.use_mmap = fmt, use_mmap
        self.w, self.h = width, round(width * DEV_H / DEV_W)
        self.bytes_in = 0
        self.transit = []
        pb = self.pb
        f = pb.ImageFormat(format=pb.ImageFormat.PNG if fmt == "png" else pb.ImageFormat.RGB888, width=self.w, height=self.h)
        if use_mmap:
            self.mfile = tempfile.NamedTemporaryFile(prefix="de0-mmap-")
            self.mfile.truncate(self.w * self.h * 3)
            self.mm = mmap.mmap(self.mfile.fileno(), self.w * self.h * 3)
            f.transport.channel = pb.ImageTransport.MMAP
            f.transport.handle = "file://" + self.mfile.name
        self.call = self.stub.streamScreenshot(f, metadata=self.md)
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        try:
            for img in self.call:
                w, h = img.format.width, img.format.height
                if not w or not h:
                    continue
                if img.timestampUs:   # quadro pronto no emulador -> chegou aqui (mesmo relógio: mesma máquina)
                    self.transit.append(time.time() * 1000 - img.timestampUs / 1000)
                if self.fmt == "png":
                    from PIL import Image as PI; import io
                    a = np.asarray(PI.open(io.BytesIO(img.image)).convert("L"))
                    self.bytes_in += len(img.image)
                else:
                    buf = self.mm[: w * h * 3] if self.use_mmap else img.image
                    self.bytes_in += len(img.image)
                    a = np.frombuffer(buf, np.uint8).reshape(h, w, 3)[:, :, 1]
                self.frames.push(a)
        except Exception as e:
            if "CANCELLED" not in str(e):
                print("grpc stream:", e, file=sys.stderr)

    def touch(self, x, y, down):
        pb = self.pb
        self.stub.sendTouch(pb.TouchEvent(touches=[pb.Touch(x=x, y=y, identifier=0, pressure=1 if down else 0)]), metadata=self.md)

    def to_frame(self, x, y):
        return x * self.w // DEV_W, y * self.h // DEV_H

    def close(self):
        self.call.cancel()
        self.ch.close()


# ---------- scrcpy (caminho de hoje) ----------
class ScrcpyPath:
    def __init__(self, pid=2**64 - 1):
        self.pid = pid   # -1 = mouse (o que o Collie manda); -2 = dedo genérico
        adb("push", JAR, REMOTE_JAR)
        scid = "%08x" % (int.from_bytes(os.urandom(4), "big") & 0x7FFFFFFF)
        self.port = int(adb("forward", "tcp:0", f"localabstract:scrcpy_{scid}").strip())
        # mesmos args de Sources/CollieDevice/ScrcpyProtocol.swift serverArgs, só o jar remoto muda
        args = [f"CLASSPATH={REMOTE_JAR}", "app_process", "/", "com.genymobile.scrcpy.Server", "5.0.1", f"scid={scid}",
                "log_level=info", "tunnel_forward=true", "audio=false", "control=true", "cleanup=true", "video_codec=h264",
                "max_size=1280", "max_fps=60", "video_bit_rate=4000000", "send_device_meta=false", "send_dummy_byte=true",
                "send_stream_meta=true", "send_frame_meta=true", "clipboard_autosync=false"]
        self.server = subprocess.Popen([ADB, "-s", SERIAL, "shell", *args], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        end = time.time() + 25
        while True:
            try:
                v = socket.create_connection(("127.0.0.1", self.port), timeout=5)
                if v.recv(1) == b"\0":
                    break
                v.close()
            except OSError:
                pass
            if time.time() > end:
                raise SystemExit("scrcpy: sem conexão")
            time.sleep(0.1)
        self.v = v
        self.c = socket.create_connection(("127.0.0.1", self.port), timeout=5)
        self.c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.c.settimeout(None)
        threading.Thread(target=lambda: [None for _ in iter(lambda: self.c.recv(4096), b"")], daemon=True).start()
        codec = self.recvn(4)
        assert codec == b"h264", codec
        hdr = self.recvn(12)
        flags = struct.unpack(">Q", hdr[:8])[0]
        assert flags >> 63 == 1, "esperava sessão"
        self.vw, self.vh = struct.unpack(">II", hdr[4:12])
        self.w, self.h = self.vw // 2, self.vh // 2
        self.v.settimeout(None)   # tela parada = nenhum pacote por muito tempo
        import av
        self.dec = av.CodecContext.create("h264", "r")   # pacote a pacote, sem parser (como o AVSampleBufferDisplayLayer)
        self.dec.thread_count = 1
        self.dec.flags |= av.codec.context.Flags.low_delay
        self.frames = Frames()
        self.bytes_in = 0
        threading.Thread(target=self.pump, daemon=True).start()

    def recvn(self, n):
        b = b""
        while len(b) < n:
            x = self.v.recv(n - len(b))
            if not x:
                raise EOFError
            b += x
        return b

    def pump(self):
        cfg = b""
        try:
            while True:
                hdr = self.recvn(12)
                flags, ln = struct.unpack(">QI", hdr)
                if flags >> 63:
                    continue  # nova sessão (rotação): fora do escopo
                data = self.recvn(ln)
                self.bytes_in += ln
                if flags >> 62 & 1:   # config (SPS/PPS): vai junto do próximo pacote, como no cliente oficial
                    cfg = data; continue
                data, cfg = cfg + data, b""
                import av
                for fr in self.dec.decode(av.Packet(data)):
                    g = fr.to_ndarray(format="gray")
                    self.frames.push(g[::2, ::2])
        except (EOFError, OSError, ValueError) as e:
            if not isinstance(e, EOFError) and self.server.poll() is None:
                print("scrcpy pump:", type(e).__name__, e, file=sys.stderr)

    def touch(self, x, y, down):
        vx, vy = x * self.vw // DEV_W, y * self.vh // DEV_H
        # = Scrcpy.touch em Sources/CollieDevice/ScrcpyProtocol.swift
        msg = struct.pack(">BBQiiHHHII", 2, 0 if down else 1, self.pid, vx, vy, self.vw, self.vh,
                          0xFFFF if down else 0, 1, 1 if down else 0)
        self.c.sendall(msg)

    def move(self, x, y):
        vx, vy = x * self.vw // DEV_W, y * self.vh // DEV_H
        self.c.sendall(struct.pack(">BBQiiHHHII", 2, 2, self.pid, vx, vy, self.vw, self.vh, 0xFFFF, 0, 1))

    def to_frame(self, x, y):
        return x * self.w // DEV_W, y * self.h // DEV_H

    def close(self):
        for s in (self.v, self.c):
            try: s.close()
            except OSError: pass
        self.server.terminate()
        self.server.wait(5)
        adb("forward", "--remove", f"tcp:{self.port}", check=False)
        adb("shell", "rm", "-f", REMOTE_JAR, check=False)


def grpc_move(p, x, y):
    pb = p.pb
    p.stub.sendTouch(pb.TouchEvent(touches=[pb.Touch(x=x, y=y, identifier=0, pressure=1)]), metadata=p.md)


def pct(xs, q):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(round(q * (len(xs) - 1))))]


def qemu_cpu():
    out = subprocess.run(["ps", "-A", "-o", "%cpu=,command="], capture_output=True, text=True).stdout
    return sum(float(l.split()[0]) for l in out.splitlines() if "qemu-system" in l)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("path", choices=["grpc", "scrcpy"])
    ap.add_argument("--fmt", default="rgb", choices=["rgb", "png"])
    ap.add_argument("--mmap", action="store_true")
    ap.add_argument("--width", type=int, default=360)
    ap.add_argument("--finger", action="store_true", help="scrcpy: pointerId -2 (dedo) em vez de -1 (mouse, o do Collie)")
    ap.add_argument("-n", type=int, default=20)
    ap.add_argument("--x", type=int, default=720)
    ap.add_argument("--y", type=int, default=1520)
    a = ap.parse_args()

    load = os.getloadavg()
    t_start, ru0 = time.perf_counter(), resource.getrusage(resource.RUSAGE_SELF)
    p = GrpcPath(a.fmt, a.mmap, a.width) if a.path == "grpc" else ScrcpyPath(2**64 - (2 if a.finger else 1))
    try:
        # quadro inicial: cutuca a tela (o stream só manda quadro quando algo muda)
        deadline = time.time() + 5
        while p.frames.frame is None and time.time() < deadline:
            p.touch(a.x, a.y, True); time.sleep(0.15); p.touch(a.x, a.y, False); time.sleep(0.5)
        assert p.frames.frame is not None, "nenhum quadro"
        fx, fy = p.to_frame(a.x, a.y)
        r = max(4, p.w // 30)
        region = (max(0, fx - r), max(0, fy - r), fx + r, fy + r)
        lat, miss = [], 0
        # app de teste: branca sem dedo, preta com dedo. Só toca depois de ver a tela branca (nenhum quadro velho conta).
        white, black = (lambda m: m > 180), (lambda m: m < 80)
        for i in range(a.n):
            if p.frames.wait_state(region, white, 0, 5.0) is None:
                miss += 1; p.touch(a.x, a.y, False); continue
            time.sleep(0.4)
            t0 = time.perf_counter()
            p.touch(a.x, a.y, True)
            t1 = p.frames.wait_state(region, black, t0, 3.0)
            if t1 is None: miss += 1
            else: lat.append((t1 - t0) * 1000)
            time.sleep(0.15)
            p.touch(a.x, a.y, False)
            p.frames.wait_state(region, white, time.perf_counter(), 3.0)
        # arrasto ao vivo: 3 s de movimento a 60 Hz em linha horizontal no vão, conta quadros recebidos
        time.sleep(0.6)
        c0, q0, t0 = p.frames.count, qemu_cpu(), time.perf_counter()
        p.touch(a.x - 300, a.y, True)
        k = 0
        while time.perf_counter() - t0 < 3.0:
            k += 1
            x = a.x - 300 + int(600 * ((k % 90) / 90 if (k // 90) % 2 == 0 else 1 - (k % 90) / 90))
            (p.move(x, a.y) if a.path == "scrcpy" else grpc_move(p, x, a.y))
            time.sleep(1 / 60)
        q1 = qemu_cpu()
        p.touch(a.x, a.y, False)
        fps = (p.frames.count - c0) / (time.perf_counter() - t0)
    finally:
        p.close()
    wall = time.perf_counter() - t_start
    ru, ruc = resource.getrusage(resource.RUSAGE_SELF), resource.getrusage(resource.RUSAGE_CHILDREN)
    cpu_self = (ru.ru_utime - ru0.ru_utime + ru.ru_stime - ru0.ru_stime) / wall * 100
    cpu_child = (ruc.ru_utime + ruc.ru_stime) / wall * 100
    name = a.path + (("-finger" if a.finger else "-mouse") if a.path == "scrcpy" else f"-{a.fmt}{'-mmap' if a.mmap else ''}-{a.width}w")
    print(json.dumps({
        "path": name, "n": len(lat), "miss": miss,
        "median_ms": round(pct(lat, .5), 1) if lat else None, "p95_ms": round(pct(lat, .95), 1) if lat else None,
        "min_ms": round(min(lat), 1) if lat else None, "max_ms": round(max(lat), 1) if lat else None,
        "drag_fps": round(fps, 1), "frame": f"{p.w}x{p.h}",
        "reader_cpu_pct": round(cpu_self, 1), "children_cpu_pct": round(cpu_child, 1),
        "reader_maxrss_mb": round(ru.ru_maxrss / 2**20, 1), "children_maxrss_mb": round(ruc.ru_maxrss / 2**20, 1),
        "qemu_cpu_pct_drag": round((q0 + q1) / 2, 1), "MB_in": round(p.bytes_in / 2**20, 1), "wall_s": round(wall, 1),
        "load_before": [round(x, 2) for x in load], "load_after": [round(x, 2) for x in os.getloadavg()],
        "transit_ms_median": round(pct(p.transit, .5), 1) if getattr(p, "transit", None) else None,
        "transit_ms_p95": round(pct(p.transit, .95), 1) if getattr(p, "transit", None) else None,
        "lat_ms": [round(x, 1) for x in lat]}))


if __name__ == "__main__":
    main()
