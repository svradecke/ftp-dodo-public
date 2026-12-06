#!/bin/zsh
# Lokale Testserver für FTP (2121), FTPS (2122), WebDAV (8081) und S3 (5005) – nur auf 127.0.0.1.
# Braucht einmalig Python-Pakete in .build/test-servers/venv (werden beim ersten Start installiert).
#
#   Scripts/test-servers.sh start    Server starten, Testaufruf ausgeben
#   Scripts/test-servers.sh stop     Server beenden, Testdaten löschen
set -euo pipefail
ROOT="${0:A:h:h}"
DIR="$ROOT/.build/test-servers"
VENV="$DIR/venv"

case "${1:-start}" in
  start)
    mkdir -p "$DIR/data"
    if [[ ! -x "$VENV/bin/moto_server" ]]; then
      python3 -m venv "$VENV"
      "$VENV/bin/pip" install -q pyftpdlib pyOpenSSL wsgidav cheroot "moto[server,s3]"
    fi
    if [[ ! -f "$DIR/cert.pem" ]]; then
      openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=127.0.0.1" \
        -keyout "$DIR/key.pem" -out "$DIR/crt.pem" 2>/dev/null
      cat "$DIR/key.pem" "$DIR/crt.pem" > "$DIR/cert.pem"
    fi
    "$0" stop-quiet
    nohup "$VENV/bin/python" "$ROOT/Scripts/test-servers.py" "$DIR/data" "$DIR/cert.pem" > "$DIR/servers.log" 2>&1 &
    echo $! > "$DIR/servers.pid"
    nohup "$VENV/bin/moto_server" -H 127.0.0.1 -p 5005 > "$DIR/s3.log" 2>&1 &
    echo $! > "$DIR/s3.pid"
    sleep 3
    echo "Testserver laufen (FTP 2121, FTPS 2122, WebDAV 8081, S3 5005). Zugang: dodo / dodo-test"
    echo
    echo "  DODO_PROTOCOL_TESTS=1 swift test --filter ProtocolIntegrationTests"
    ;;
  stop|stop-quiet)
    # Die FTP-Server laufen als Kindprozesse; sie müssen ausdrücklich mit beendet werden.
    pkill -f "Scripts/test-servers.py" 2>/dev/null || true
    for name in servers s3; do
      if [[ -f "$DIR/$name.pid" ]]; then kill "$(cat "$DIR/$name.pid")" 2>/dev/null || true; rm -f "$DIR/$name.pid"; fi
    done
    if [[ "$1" == "stop" ]]; then rm -rf "$DIR/data"; echo "Testserver beendet, Testdaten gelöscht."; fi
    ;;
  *) echo "Aufruf: $0 start|stop"; exit 1 ;;
esac
