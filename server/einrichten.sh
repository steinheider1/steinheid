#!/bin/bash
# Steinheid-Server auf dem Raspberry Pi einrichten oder aktualisieren. Laesst Pi-hole unberuehrt.
{ # alles erst ganz laden, dann ausfuehren
set -euo pipefail
BASIS="${STEINHEID_BASIS:-https://raw.githubusercontent.com/steinheider1/steinheid/main/server}"
PORT=27800
fehler(){ echo; echo "FEHLER: $*"; echo "Es wurde nichts am Pi-hole geaendert."; exit 1; }
[ "$(id -u)" = 0 ] || fehler "Bitte mit sudo starten."
command -v systemctl >/dev/null || fehler "Dieses System wird nicht unterstuetzt (systemd fehlt)."
# Welches Programm passt? Entscheidend ist das System, nicht nur der Prozessor
case "$(dpkg --print-architecture 2>/dev/null || uname -m)" in
  arm64|aarch64) DATEI=steinheid-server-arm64;;
  armhf|armv7l) DATEI=steinheid-server-arm; [ "$(uname -m)" = armv6l ] && fehler "Dieser Pi ist zu alt.";;
  amd64|x86_64) DATEI=steinheid-server-amd64;;
  *) fehler "Unbekannter Prozessor: $(uname -m)";;
esac
echo "1/5  Lade das Serverprogramm ..."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
curl -fsSL --retry 3 -o "$T/$DATEI" "$BASIS/$DATEI" || fehler "Das Programm liess sich nicht laden. Ist Internet da?"
curl -fsSL --retry 3 -o "$T/pruef.txt" "$BASIS/pruef.txt" || fehler "Die Pruefliste liess sich nicht laden."
(cd "$T" && grep " $DATEI\$" pruef.txt | sha256sum -c --quiet -) || fehler "Die geladene Datei ist beschaedigt. Bitte noch einmal versuchen."
echo "2/5  Lege einen eigenen Benutzer ohne Rechte an ..."
id steinheid >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin steinheid
install -d -o steinheid -g steinheid -m 700 /var/lib/steinheid
if ! command -v nft >/dev/null; then echo "     Installiere die Absperrung (nftables) ..."; apt-get install -y -qq nftables >/dev/null || fehler "nftables liess sich nicht installieren."; fi
echo "3/5  Sperre den Server vom Heimnetz ab ..."
install -d -m 755 /usr/local/lib/steinheid
cat > /usr/local/lib/steinheid/sperre.nft <<N
# Der Benutzer steinheid darf nur antworten, aber selbst nirgends hin eine Verbindung aufbauen
table inet steinheid
delete table inet steinheid
table inet steinheid {
  chain raus {
    type filter hook output priority 0; policy accept;
    meta skuid steinheid ct state established,related accept
    meta skuid steinheid counter reject
  }
}
N
NFT=$(command -v nft); $NFT -c -f /usr/local/lib/steinheid/sperre.nft || fehler "Die Absperrung passt nicht zu diesem System."
systemctl stop steinheid 2>/dev/null || true
install -m 755 "$T/$DATEI" /usr/local/lib/steinheid/steinheid-server
echo "4/5  Richte den Dienst ein ..."
cat > /etc/systemd/system/steinheid.service <<N
[Unit]
Description=Steinheid Spielserver
After=network-online.target
Wants=network-online.target

[Service]
User=steinheid
Group=steinheid
ExecStartPre=+$NFT -f /usr/local/lib/steinheid/sperre.nft
ExecStart=/usr/local/lib/steinheid/steinheid-server -port $PORT -max 30 -daten /var/lib/steinheid
Restart=always
RestartSec=5
# Pi-hole geht immer vor
CPUQuota=100%
CPUWeight=40
MemoryMax=150M
TasksMax=40
Nice=5
# so wenig Rechte wie moeglich
NoNewPrivileges=yes
CapabilityBoundingSet=
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_INET AF_INET6
RestrictNamespaces=yes
LockPersonality=yes
ReadWritePaths=/var/lib/steinheid

[Install]
WantedBy=multi-user.target
N
cat > /usr/local/bin/steinheid <<'N'
#!/bin/bash
# kleine Helfer:  sudo steinheid status | spieler | passwort | schluessel | neustart | log | weg
P=/usr/local/lib/steinheid/steinheid-server; D=/var/lib/steinheid
[ "$(id -u)" = 0 ] || { echo "Bitte mit sudo davor: sudo steinheid $1"; exit 1; }
case "${1:-status}" in
  status) systemctl is-active --quiet steinheid && echo "Server laeuft." || echo "Server laeuft NICHT."; journalctl -u steinheid -n 5 --no-pager -o cat; systemctl is-active --quiet pihole-FTL && echo "Pi-hole laeuft." || echo "Pi-hole: nicht gefunden oder aus.";;
  spieler) $P -daten $D -spieler;;
  passwort) echo "Beim Tippen siehst du nichts, das ist richtig so."; trap 'stty echo' EXIT; stty -echo; $P -daten $D -passwort; stty echo; chown steinheid:steinheid $D/leiter.txt 2>/dev/null || true;;
  schluessel) echo "Diese Zeile kopieren und an Claude schicken (sie ist nicht geheim):"; echo; grep -v -- '-----' $D/oeffentlich.txt | tr -d '\n'; echo;;
  neustart) systemctl restart steinheid; sleep 1; exec "$0" status;;
  log) journalctl -u steinheid -n 40 --no-pager -o cat;;
  weg) systemctl disable --now steinheid; nft delete table inet steinheid 2>/dev/null; rm -rf /etc/systemd/system/steinheid.service /usr/local/lib/steinheid /usr/local/bin/steinheid; systemctl daemon-reload; echo "Server entfernt. Passwort und Sperrliste liegen noch in $D.";;
  *) echo "sudo steinheid status | spieler | passwort | schluessel | neustart | log | weg";;
esac
N
chmod 755 /usr/local/bin/steinheid
systemctl daemon-reload; systemctl enable --quiet steinheid; systemctl restart steinheid; sleep 3
echo "5/5  Pruefe ..."
systemctl is-active --quiet steinheid || { journalctl -u steinheid -n 15 --no-pager -o cat; fehler "Der Server startet nicht."; }
if [ -n "$(systemctl list-unit-files 'pihole-FTL*' --no-legend 2>/dev/null)" ]; then
  if systemctl is-active --quiet pihole-FTL; then echo "     Pi-hole laeuft weiter."; else echo "     ACHTUNG: Pi-hole laeuft gerade nicht."; fi
fi
echo; echo "FERTIG. Der Steinheid-Server laeuft auf Port $PORT (UDP)."
if [ -s /var/lib/steinheid/leiter.txt ]; then echo "Dein Admin-Passwort gilt weiter."; else echo "Als Naechstes dein Admin-Passwort festlegen:   sudo steinheid passwort"; fi
exit 0
}
