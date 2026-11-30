#!/usr/bin/env python3
"""Cliente que se desconecta de forma abrupta, para verif/scripts/TC-019.sh.

Envía un mensaje (completo o solo sus primeros --partial bytes) y cierra la
conexión sin leer la respuesta. Con --rst el cierre es un reinicio de conexión
(SO_LINGER con tiempo 0 -> RST) en lugar de un cierre ordenado (FIN).

Código de salida: 0 = conexión establecida y cerrada, 2 = no se pudo conectar.
Los metadatos se escriben en stderr como pares clave=valor.
"""
import argparse
import socket
import struct
import sys
import time


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--socket", help="ruta del socket Unix")
    ap.add_argument("--tcp", help="HOST:PUERTO del listener TCP")
    ap.add_argument("--payload-file", required=True)
    ap.add_argument("--partial", type=int, default=0,
                    help="enviar solo los primeros N bytes (0 = mensaje completo)")
    ap.add_argument("--rst", action="store_true",
                    help="cerrar con RST (solo tiene efecto en TCP)")
    ap.add_argument("--wait", type=float, default=0.0,
                    help="segundos a esperar entre enviar y cerrar")
    a = ap.parse_args()
    if bool(a.socket) == bool(a.tcp):
        ap.error("indicar exactamente uno de --socket o --tcp")

    with open(a.payload_file, "rb") as f:
        data = f.read()
    if a.partial > 0:
        data = data[:a.partial]

    if a.tcp:
        host, _, port = a.tcp.rpartition(":")
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        target = (host, int(port))
    else:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        target = a.socket
    s.settimeout(3.0)
    try:
        s.connect(target)
    except OSError as e:
        print(f"connect_error={e}", file=sys.stderr)
        return 2

    sent = 0
    try:
        s.sendall(data)
        sent = len(data)
    except OSError as e:
        print(f"send_error={type(e).__name__}", file=sys.stderr)

    if a.wait > 0:
        time.sleep(a.wait)
    if a.rst and a.tcp:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
    s.close()
    print(f"sent={sent}/{len(data)} close={'rst' if a.rst and a.tcp else 'fin'}",
          file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
