#!/usr/bin/env python3
"""Mantiene conexiones abiertas con el daemon para verif/scripts/TC-025.sh.

Abre --unix-n conexiones por socket Unix y --tcp-n por TCP, y en cada una envía
un `health` para confirmar que el daemon la aceptó (y por tanto ocupa un cupo
del límite de clientes simultáneos). Después las mantiene abiertas, sin enviar
más datos, y se coordina con el script mediante archivos en --dir:

  ready    lo escribe este programa: "held=<n> ok=<n>"
  check    lo crea el script: se envía `health` por la primera conexión Unix y
           la primera TCP; el resultado se guarda en held-alive.txt y se crea
           `checked`
  release  lo crea el script: se cierran todas las conexiones y se termina

Código de salida: 0 = correcto, 2 = no se pudieron abrir las conexiones.
"""
import argparse
import json
import os
import socket
import sys
import time


def talk(sock, version, command):
    """Envía un comando y devuelve la respuesta completa como texto."""
    sock.settimeout(3.0)
    msg = json.dumps({"version": version, "command": command},
                     separators=(",", ":"))
    sock.sendall((msg + "\n").encode())
    data = sock.recv(4096)
    sock.settimeout(0.2)
    while data:
        try:
            part = sock.recv(4096)
        except socket.timeout:
            break
        if not part:
            break
        data += part
    return data.decode(errors="replace")


def wait_for(path, seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if os.path.exists(path):
            return True
        time.sleep(0.05)
    return False


def touch(path, text=""):
    with open(path, "w") as f:
        f.write(text)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--socket", required=True)
    ap.add_argument("--tcp", required=True, help="HOST:PUERTO")
    ap.add_argument("--unix-n", type=int, required=True)
    ap.add_argument("--tcp-n", type=int, required=True)
    ap.add_argument("--version", required=True, help="versión del protocolo, p. ej. 1.0")
    ap.add_argument("--dir", required=True)
    ap.add_argument("--max-wait", type=float, default=90.0)
    a = ap.parse_args()

    os.makedirs(a.dir, exist_ok=True)
    host, _, port = a.tcp.rpartition(":")

    conns = []  # (tipo, socket)
    ok = 0
    try:
        for kind, n in (("unix", a.unix_n), ("tcp", a.tcp_n)):
            for _ in range(n):
                if kind == "unix":
                    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                    s.settimeout(3.0)
                    s.connect(a.socket)
                else:
                    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                    s.settimeout(3.0)
                    s.connect((host, int(port)))
                conns.append((kind, s))
                if "status=active" in talk(s, a.version, "health"):
                    ok += 1
    except OSError as e:
        print(f"connect_error={e}", file=sys.stderr)
        touch(os.path.join(a.dir, "ready"), f"held={len(conns)} ok={ok} error={e}\n")
        for _, s in conns:
            s.close()
        return 2

    touch(os.path.join(a.dir, "ready"), f"held={len(conns)} ok={ok}\n")

    if wait_for(os.path.join(a.dir, "check"), a.max_wait):
        lines = []
        for kind in ("unix", "tcp"):
            sock = next((s for k, s in conns if k == kind), None)
            if sock is None:
                continue
            try:
                resp = talk(sock, a.version, "health").replace("\n", " ").strip()
            except OSError as e:
                resp = f"error={type(e).__name__}"
            lines.append(f"{kind}|{resp}")
        touch(os.path.join(a.dir, "held-alive.txt"), "\n".join(lines) + "\n")
        touch(os.path.join(a.dir, "checked"))

    wait_for(os.path.join(a.dir, "release"), a.max_wait)
    for _, s in conns:
        s.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
