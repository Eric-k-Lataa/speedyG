#!/usr/bin/env python3
"""Servidor falso de una sola conexión para verif/scripts/TC-015.sh.

Permite provocar respuestas que el daemon real no produce con el cliente
oficial (p. ej. un rechazo por versión de protocolo incompatible, o un servidor
que no responde) y comprobar el código de salida del cliente.

Modos (--mode):
  reply  : lee la solicitud hasta \\n o EOF y responde con --reply-text.
  silent : acepta la conexión, lee la solicitud y no responde (para timeouts).
  close  : acepta y cierra de inmediato sin leer ni responder.

Escribe en stdout la solicitud recibida (una línea) y termina tras atender una
conexión o tras --max-wait segundos.
"""
import argparse
import os
import socket
import sys
import time


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--socket", help="ruta del socket Unix a crear")
    ap.add_argument("--tcp", help="HOST:PUERTO a escuchar")
    ap.add_argument("--mode", choices=["reply", "silent", "close"], default="reply")
    ap.add_argument("--reply-text", default="")
    ap.add_argument("--max-wait", type=float, default=15.0)
    ap.add_argument("--hold", type=float, default=3.0,
                    help="segundos que mantiene abierta la conexión en modo silent")
    ap.add_argument("--ready-file",
                    help="archivo que se crea cuando el servidor ya escucha")
    a = ap.parse_args()
    if bool(a.socket) == bool(a.tcp):
        ap.error("indicar exactamente uno de --socket o --tcp")

    if a.socket:
        if os.path.exists(a.socket):
            os.unlink(a.socket)
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(a.socket)
    else:
        host, _, port = a.tcp.rpartition(":")
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((host, int(port)))
    srv.listen(1)
    srv.settimeout(a.max_wait)
    if a.ready_file:
        open(a.ready_file, "w").close()

    try:
        conn, _ = srv.accept()
    except socket.timeout:
        print("fake_server=timeout_sin_conexion", file=sys.stderr)
        return 2

    if a.mode == "close":
        conn.close()
        return 0

    conn.settimeout(3.0)
    data = b""
    try:
        while not data.endswith(b"\n"):
            part = conn.recv(4096)
            if not part:
                break
            data += part
    except socket.timeout:
        pass
    sys.stdout.write(data.decode("utf-8", "replace"))
    sys.stdout.flush()

    if a.mode == "reply":
        conn.sendall(a.reply_text.encode("utf-8"))
        conn.close()
    else:
        time.sleep(a.hold)
        conn.close()
    if a.socket and os.path.exists(a.socket):
        os.unlink(a.socket)
    return 0


if __name__ == "__main__":
    sys.exit(main())
