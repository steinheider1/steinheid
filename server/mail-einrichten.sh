#!/bin/bash
# Steinheid: neue Spielfehler-Meldungen per E-Mail bekommen. Laeuft getrennt vom Spielserver und aendert nichts an ihm oder am Pi-hole.
{ # alles erst ganz laden, dann ausfuehren
set -euo pipefail
W="${STEINHEID_WURZEL:-}"; TTY="${STEINHEID_TTY:-/dev/tty}"
fehler(){ echo; echo "FEHLER: $*"; exit 1; }
[ "$(id -u)" = 0 ] || fehler "Bitte mit sudo starten."
command -v python3 >/dev/null || fehler "Python 3 fehlt auf diesem Pi."
[ -d "$W/var/lib/steinheid" ] || fehler "Der Spielserver ist hier nicht eingerichtet."
if [ "${1:-}" = weg ]; then
  systemctl disable --now steinheid-mail.timer 2>/dev/null || true
  rm -rf "$W/etc/systemd/system/steinheid-mail.timer" "$W/etc/systemd/system/steinheid-mail.service" "$W/etc/steinheid-mail.json" "$W/usr/local/lib/steinheid/mail.py" "$W/var/lib/steinheid-mail"
  systemctl daemon-reload; echo "Der E-Mail-Versand ist wieder weg."; exit 0
fi
echo; echo "Spielfehler per E-Mail"; echo "Das Passwort bleibt nur auf diesem Pi und wird beim Tippen nicht angezeigt."; echo
read -rp "Deine E-Mail-Adresse: " ADR <"$TTY"
ADR="$(printf %s "$ADR" | tr -d '[:space:]')"
[[ "$ADR" =~ ^[^@]+@[^@]+\.[^@]+$ ]] || fehler "Das ist keine E-Mail-Adresse."
case "${ADR##*@}" in
  gmail.com|googlemail.com) HOST=smtp.gmail.com; echo "Google verlangt ein App-Passwort mit 16 Buchstaben, das normale Passwort geht nicht.";;
  gmx.*) HOST=mail.gmx.net;;
  web.de) HOST=smtp.web.de;;
  t-online.de|magenta.de) HOST=securesmtp.t-online.de;;
  outlook.*|hotmail.*|live.*) fehler "Microsoft laesst das nicht mehr zu. Nimm bitte eine andere Adresse.";;
  *) read -rp "Postausgangsserver (SMTP) von deinem Anbieter: " HOST <"$TTY"; HOST="$(printf %s "$HOST" | tr -d '[:space:]')";;
esac
read -rsp "App-Passwort: " PW <"$TTY"; echo
[ -n "$PW" ] || fehler "Kein Passwort eingegeben."
install -d -m 755 "$W/usr/local/lib/steinheid"
cat > "$W/usr/local/lib/steinheid/mail.py" <<'P'
#!/usr/bin/env python3
# Schickt neue Zeilen aus meldungen.txt per E-Mail. "probe": nur anmelden und eine Testmail schicken.
import hashlib, json, os, smtplib, ssl, sys
from email.message import EmailMessage
W = os.environ.get("STEINHEID_WURZEL", "")
KONF, MELD, MERK = W + "/etc/steinheid-mail.json", W + "/var/lib/steinheid/meldungen.txt", W + "/var/lib/steinheid-mail/"

def schick(k, betreff, text):
    m = EmailMessage()
    m["Subject"], m["From"], m["To"] = betreff, k["adr"], k["adr"]
    m.set_content(text)
    with smtplib.SMTP_SSL(k["host"], 465, timeout=30, context=ssl.create_default_context()) as s:
        s.login(k["adr"], k["pw"])
        s.send_message(m)

def lies(w, leer):
    try:
        with open(w, encoding="utf-8", errors="replace") as f:
            return f.read()
    except FileNotFoundError:
        return leer

def neue(k):
    if os.path.exists(MERK + "halt"):  # Passwort abgelehnt: nicht weiter anklopfen, sonst sperrt der Anbieter das Konto
        return
    z = [q for q in lies(MELD, "").split("\n") if q.strip()]
    h = [hashlib.sha256(q.encode()).hexdigest() for q in z]
    alt = set(json.loads(lies(MERK + "gesehen.json", "[]")))
    L = [q for q, s in zip(z, h) if s not in alt]
    if L:
        t = "\n\n----------\n\n".join(q.replace("\\n", "\n") for q in L[-40:])
        if len(L) > 40:
            t = "%d neue Meldungen, hier die letzten 40.\n\n" % len(L) + t
        try:
            schick(k, "Steinheid: %d neue %s" % (len(L), "Fehlermeldung" if len(L) == 1 else "Fehlermeldungen"), t)
        except smtplib.SMTPAuthenticationError:
            open(MERK + "halt", "w").close()
            sys.exit("Passwort abgelehnt. Bitte neu einrichten.")
    if set(h) != alt:
        with open(MERK + "gesehen.neu", "w") as f:
            json.dump(h, f)
        os.replace(MERK + "gesehen.neu", MERK + "gesehen.json")

if __name__ == "__main__":
    if sys.argv[1:] == ["probe"]:
        k = json.load(sys.stdin)
        try:
            schick(k, "Steinheid: E-Mail klappt", "Ab jetzt kommen hier die gemeldeten Spielfehler an.\n")
        except smtplib.SMTPAuthenticationError:
            sys.exit("Adresse oder App-Passwort stimmt nicht.")
        except Exception as e:
            sys.exit("Der Mailserver ist nicht erreichbar: %s" % e)
    else:
        try:
            neue(json.load(open(KONF)))
        except (OSError, smtplib.SMTPException) as e:
            sys.exit("Diesmal nicht geklappt, naechster Versuch in 5 Minuten: %s" % e)
P
chmod 755 "$W/usr/local/lib/steinheid/mail.py"
echo "Schicke eine Testmail ..."
KONF="$(ADR="$ADR" HOST="$HOST" PW="$PW" python3 -c 'import json,os;e=os.environ;p=e["PW"].strip();p=p.replace(" ","") if e["HOST"]=="smtp.gmail.com" else p;print(json.dumps({"adr":e["ADR"],"host":e["HOST"],"pw":p}))')"
unset PW
printf %s "$KONF" | python3 "$W/usr/local/lib/steinheid/mail.py" probe || { rm -f "$W/usr/local/lib/steinheid/mail.py"; fehler "Es wurde nichts eingerichtet. Einfach noch einmal starten."; }
(umask 077; printf %s "$KONF" > "$W/etc/steinheid-mail.json"); chmod 600 "$W/etc/steinheid-mail.json"
install -d -m 700 "$W/var/lib/steinheid-mail"; rm -f "$W/var/lib/steinheid-mail/halt"
install -d "$W/etc/systemd/system"
cat > "$W/etc/systemd/system/steinheid-mail.service" <<N
[Unit]
Description=Steinheid Fehlermeldungen per E-Mail
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/bin/python3 -I /usr/local/lib/steinheid/mail.py
StateDirectory=steinheid-mail
StateDirectoryMode=0700
CapabilityBoundingSet=CAP_DAC_READ_SEARCH
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
MemoryMax=60M
TimeoutStartSec=90
N
cat > "$W/etc/systemd/system/steinheid-mail.timer" <<N
[Unit]
Description=Alle fuenf Minuten nach neuen Fehlermeldungen sehen

[Timer]
OnBootSec=3min
OnUnitInactiveSec=5min

[Install]
WantedBy=timers.target
N
systemctl daemon-reload
systemctl enable --now steinheid-mail.timer >/dev/null 2>&1
systemctl start steinheid-mail.service || echo "Hinweis: Der erste Durchlauf hat nicht geklappt, in 5 Minuten wird es wieder versucht."
echo; echo "FERTIG. Schau in dein Postfach, auch im Spam-Ordner. Neue Meldungen kommen spaetestens nach etwa 5 Minuten."
exit 0
}
