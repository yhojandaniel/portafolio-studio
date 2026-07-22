#!/usr/bin/env python3
"""
tunel-boton.py — Traduce el botón físico del Arduino Nano en cortes del túnel SSH.

Mientras el contacto (D2–GND) está cerrado, el enlace sede <-> nube queda caído;
al abrirlo, se restablece. Sirve para demostrar el failover de la plataforma sin
tocar el teclado: el portal remoto pasa al respaldo de solo lectura y la sede
sigue operando con normalidad.

No requiere librerías externas: el puerto serie se configura con stty y se lee
como un archivo normal.

Uso:
    ./tunel-boton.py                 # corte limpio (recomendado para la demo)
    ./tunel-boton.py --modo mudo     # simula pérdida de internet (canal mudo)
    ./tunel-boton.py --puerto /dev/ttyUSB0

Modos de corte:
  limpio  Termina el proceso ssh y detiene el relanzador mientras dure la
          pulsación. La puerta pública recibe "conexión rechazada" y conmuta al
          respaldo de inmediato (<1 s). Al soltar, el túnel vuelve en ~5 s.
  mudo    Congela el proceso ssh (SIGSTOP). El canal queda abierto pero sin
          responder, que es justo lo que ocurre cuando se cae la WAN de golpe:
          la puerta tarda ~6 s en conmutar (su tiempo de espera de lectura).
          Al soltar, el túnel se reanuda al instante (SIGCONT).

Seguridad de la demo: pase lo que pase (Ctrl-C, error, cierre de terminal), el
túnel se restablece antes de salir.
"""
import argparse
import atexit
import glob
import os
import signal
import subprocess
import sys
import time

PATRON_RELANZADOR = "platform-tunnel.sh"      # el script que mantiene el túnel
PATRON_SSH = "18000:10.0.50.10"               # el proceso ssh del reenvío


def pids(patron):
    r = subprocess.run(["pgrep", "-f", patron], capture_output=True, text=True)
    mios = {os.getpid(), os.getppid()}
    return [int(p) for p in r.stdout.split() if p.isdigit() and int(p) not in mios]


def senal(patron, sig):
    enviados = []
    for pid in pids(patron):
        try:
            os.kill(pid, sig)
            enviados.append(pid)
        except ProcessLookupError:
            pass
    return enviados


def detectar_puerto():
    for p in sorted(glob.glob("/dev/ttyUSB*") + glob.glob("/dev/ttyACM*")):
        return p
    return None


def abrir_serie(puerto, baudios=9600):
    # raw: sin traducción de caracteres; -echo: no devolver lo recibido
    subprocess.run(["stty", "-F", puerto, str(baudios), "raw", "-echo"], check=True)
    return open(puerto, "rb", buffering=0)


class Enlace:
    """Corta y restablece el túnel; recuerda si lo dejó caído."""

    def __init__(self, modo):
        self.modo = modo
        self.caido = False

    def cortar(self):
        if self.caido:
            return
        if self.modo == "mudo":
            afectados = senal(PATRON_SSH, signal.SIGSTOP)
            detalle = f"proceso ssh congelado ({afectados})"
        else:
            senal(PATRON_RELANZADOR, signal.SIGSTOP)   # que no reconecte solo
            afectados = senal(PATRON_SSH, signal.SIGTERM)
            detalle = f"proceso ssh terminado ({afectados})"
        self.caido = True
        print(f"[{time.strftime('%H:%M:%S')}] ENLACE CAÍDO — {detalle}", flush=True)

    def restablecer(self):
        if not self.caido:
            return
        if self.modo == "mudo":
            senal(PATRON_SSH, signal.SIGCONT)
            detalle = "proceso ssh reanudado"
        else:
            senal(PATRON_RELANZADOR, signal.SIGCONT)
            detalle = "relanzador activo; el túnel vuelve en unos segundos"
        self.caido = False
        print(f"[{time.strftime('%H:%M:%S')}] ENLACE RESTABLECIDO — {detalle}", flush=True)

    def asegurar(self):
        """Red de seguridad: nunca dejar el enlace caído al salir."""
        if self.caido:
            print("Saliendo: restableciendo el enlace…", flush=True)
            self.restablecer()
        else:                       # por si quedó algo parado de una ejecución previa
            senal(PATRON_RELANZADOR, signal.SIGCONT)
            senal(PATRON_SSH, signal.SIGCONT)


def main():
    ap = argparse.ArgumentParser(description="Botón físico de corte del túnel SSH")
    ap.add_argument("--puerto", help="puerto serie del Nano (autodetectado si se omite)")
    ap.add_argument("--modo", choices=["limpio", "mudo"], default="limpio",
                    help="limpio: corte inmediato · mudo: simula caída de la WAN")
    args = ap.parse_args()

    puerto = args.puerto or detectar_puerto()
    if not puerto:
        sys.exit("No se encontró ningún Arduino conectado (/dev/ttyUSB* o /dev/ttyACM*).")
    if not pids(PATRON_RELANZADOR):
        print("AVISO: no se está ejecutando platform-tunnel.sh; el botón no tendrá efecto "
              "hasta que lo levantes.", flush=True)

    enlace = Enlace(args.modo)
    atexit.register(enlace.asegurar)
    for s in (signal.SIGINT, signal.SIGTERM):
        signal.signal(s, lambda *_: sys.exit(0))

    print(f"Escuchando {puerto} · modo «{args.modo}» · Ctrl-C para salir")
    print("Une los jumpers D2–GND para cortar el enlace; sepáralos para restablecerlo.\n")

    with abrir_serie(puerto) as ser:
        time.sleep(2)          # el Nano se reinicia al abrirse el puerto
        buffer = b""
        while True:
            datos = ser.read(64)
            if not datos:
                time.sleep(0.02)
                continue
            buffer += datos
            while b"\n" in buffer:
                linea, buffer = buffer.split(b"\n", 1)
                msg = linea.decode(errors="ignore").strip()
                if msg == "DOWN":
                    enlace.cortar()
                elif msg == "UP":
                    enlace.restablecer()
                elif msg.startswith("STATE:"):
                    # resincroniza si se perdió algún evento
                    pulsado = msg.endswith("0")
                    if pulsado and not enlace.caido:
                        enlace.cortar()
                    elif not pulsado and enlace.caido:
                        enlace.restablecer()
                elif msg == "BOOT":
                    print("Arduino listo.", flush=True)


if __name__ == "__main__":
    main()
