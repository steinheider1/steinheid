#!/bin/bash
# Steinheid: Nachricht aufs Handy, wenn jemand online geht (ueber die kostenlose App ntfy). Laeuft getrennt vom Spielserver und aendert nichts an ihm oder am Pi-hole.
{ # alles erst ganz laden, dann ausfuehren
set -euo pipefail
W="${STEINHEID_WURZEL:-}"; TTY="${STEINHEID_TTY:-/dev/tty}"
fehler(){ echo; echo "FEHLER: $*"; exit 1; }
[ "$(id -u)" = 0 ] || fehler "Bitte mit sudo starten."
command -v python3 >/dev/null || fehler "Python 3 fehlt auf diesem Pi."
[ -d "$W/var/lib/steinheid" ] || fehler "Der Spielserver ist hier nicht eingerichtet."
KONF="$W/etc/steinheid-handy.conf"; PROG="$W/usr/local/lib/steinheid/handy.py"; DIENST="$W/etc/systemd/system/steinheid-handy.service"
if [ "${1:-}" = weg ]; then
  systemctl disable --now steinheid-handy.service 2>/dev/null || true
  rm -f "$DIENST" "$KONF" "$PROG"
  systemctl daemon-reload; echo "Die Nachrichten aufs Handy sind wieder aus."; exit 0
fi
# Der Kanalname ist wie ein Passwort: er wird hier ausgewuerfelt und bleibt beim zweiten Einrichten gleich
KANAL="$(sed -n 's/^KANAL=//p' "$KONF" 2>/dev/null || true)"
[ -n "$KANAL" ] || KANAL="steinheid-$(python3 -c 'import secrets;print("".join(secrets.choice("abcdefghkmnpqrstuvwxyz23456789") for _ in range(12)))')"
echo; echo "Nachricht aufs Handy, wenn jemand online geht"; echo
echo "1. Am Handy im Play Store die App  ntfy  installieren und oeffnen."
echo "2. In der App auf das Plus tippen und diesen Namen eintragen:"
echo; echo "        $KANAL"; echo
echo "   Alles klein, auch das erste Zeichen. Den Namen bitte niemandem geben."
echo "3. Auf Abonnieren tippen. Wenn die App Benachrichtigungen schicken will: erlauben."; echo
read -rp "Fertig? Dann hier Enter druecken. " _ <"$TTY"
read -rp "Dein eigener Spielername, damit du dich nicht selbst meldest (leer = egal): " ICH <"$TTY"
install -d -m 755 "$W/usr/local/lib/steinheid"
cat > "$PROG" <<'P'
#!/usr/bin/env python3
# Liest das Protokoll des Spielservers mit und schickt eine Nachricht, wenn jemand dazukommt. "probe": nur eine Testnachricht.
import base64, json, os, queue, re, subprocess, sys, threading, time, urllib.error, urllib.request
ZIEL = os.environ.get("ZIEL", "https://ntfy.sh/")
SAMMEL = float(os.environ.get("SAMMEL", "15"))   # so lange auf weitere warten, damit es eine Nachricht wird
RUHE = float(os.environ.get("RUHE", "900"))      # wer in dieser Zeit schon da war, wird nicht noch einmal gemeldet
AMTAG = 150
ZEILE = re.compile(r"^\S+ \S+ (dazu|weg): (.*) \((\d+) online\)$")

def schick(text):
    d = json.dumps({"topic": os.environ["KANAL"], "title": "Steinheid", "message": text, "tags": ["motorcycle"]}).encode()
    for w in (5, 20, 0):
        try:
            urllib.request.urlopen(urllib.request.Request(ZIEL, d, {"Content-Type": "application/json"}), timeout=20).read()
            return True
        except urllib.error.HTTPError as e:
            print("ntfy lehnt ab: %d" % e.code, flush=True)
            if e.code < 500:
                return False
        except OSError as e:
            print("ntfy nicht erreichbar: %s" % e, flush=True)
        time.sleep(w)
    return False

def satz(L, da, n):
    if not da:
        return ", ".join(L[:3]) + (" war" if len(L) == 1 else " waren") + " kurz online."
    t = L[0] if len(L) == 1 else ", ".join(L[:-1]) + " und " + L[-1] if len(L) < 5 else "%s und %d andere" % (", ".join(L[:3]), len(L) - 3)
    return t + (" ist" if len(L) == 1 else " sind") + " online. Insgesamt: %d" % n

def lauf(quelle):
    ich = base64.b64decode(os.environ.get("ICH", "")).decode("utf-8", "replace").strip().casefold()
    q = queue.Queue()
    def lesen():
        for z in quelle:
            q.put(z)
        q.put(None)
    threading.Thread(target=lesen, daemon=True).start()
    zuletzt, neu, da, n, bis, tag, heute = {}, [], set(), 0, None, "", 0
    ende = False
    while not ende or neu:
        try:
            z = q.get(timeout=None if bis is None else max(0.01, bis - time.monotonic()))
        except queue.Empty:
            z = ""
        if z is None:
            ende, z = True, ""
        m = ZEILE.match(z.rstrip("\n"))
        jetzt = time.monotonic()
        if m:
            art, name, n = m[1], m[2].split(", ")[0], int(m[3])  # bei "weg" steht der Grund hinter dem Komma
            k = name.casefold()
            if art == "weg":
                da.discard(name)
            else:
                da.add(name)
                if k != ich and jetzt - zuletzt.get(k, -1e9) > RUHE and name not in neu:
                    neu.append(name)
                    bis = bis or jetzt + SAMMEL
            zuletzt[k] = jetzt
            if len(zuletzt) > 500:
                zuletzt = {a: b for a, b in zuletzt.items() if jetzt - b < RUHE}
        if neu and (ende or jetzt >= bis):
            if tag != time.strftime("%j"):
                tag, heute = time.strftime("%j"), 0
            if heute < AMTAG:
                hier = [a for a in neu if a in da]
                schick(satz(hier or neu, bool(hier), n))
                heute += 1
            neu, bis = [], None

if __name__ == "__main__":
    if sys.argv[1:] == ["probe"]:
        sys.exit(0 if schick("Klappt! Ab jetzt erfährst du hier, wenn jemand online geht.") else 1)
    p = subprocess.Popen(["journalctl", "-u", "steinheid", "-f", "-n", "0", "-o", "cat"], stdout=subprocess.PIPE, text=True, encoding="utf-8", errors="replace")
    lauf(p.stdout)
    sys.exit("Protokoll zu Ende")
P
chmod 755 "$PROG"
echo; echo "Schicke eine Testnachricht ..."
KANAL="$KANAL" python3 "$PROG" probe || { [ -f "$DIENST" ] || rm -f "$PROG"; fehler "ntfy.sh ist nicht erreichbar. Einfach spaeter noch einmal starten."; }
(umask 077; printf 'KANAL=%s\nICH=%s\n' "$KANAL" "$(printf %s "$ICH" | base64 -w0)" > "$KONF"); chmod 600 "$KONF"
install -d "$W/etc/systemd/system"
cat > "$DIENST" <<N
[Unit]
Description=Steinheid Nachricht aufs Handy, wenn jemand online geht
After=network-online.target steinheid.service
Wants=network-online.target

[Service]
EnvironmentFile=/etc/steinheid-handy.conf
ExecStart=/usr/bin/python3 -I /usr/local/lib/steinheid/handy.py
DynamicUser=yes
SupplementaryGroups=systemd-journal
Restart=always
RestartSec=20
Nice=10
CPUWeight=20
MemoryMax=60M
TasksMax=20
NoNewPrivileges=yes
CapabilityBoundingSet=
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX

[Install]
WantedBy=multi-user.target
N
systemctl daemon-reload
systemctl enable --quiet steinheid-handy.service
systemctl restart steinheid-handy.service; sleep 2
systemctl is-active --quiet steinheid-handy.service || { journalctl -u steinheid-handy -n 10 --no-pager -o cat; fehler "Der Dienst startet nicht."; }
echo; echo "FERTIG. Auf dem Handy muesste jetzt \"Klappt!\" stehen."
exit 0
}
