#!/bin/zsh
# Startet einen SFTP-Testserver ohne Docker: ein sshd des aktuellen Benutzers, nur auf 127.0.0.1:2222,
# mit frisch erzeugten Wegwerf-Schlüsseln. Nichts am System wird verändert ("Entfernte Anmeldung" bleibt aus).
#
#   Scripts/local-sftp-server.sh start    Server starten, Umgebungsvariablen für die Tests ausgeben
#   Scripts/local-sftp-server.sh stop     Server beenden und Schlüssel löschen
set -euo pipefail
setopt null_glob
DIR="${0:A:h:h}/.build/sftp-test"

case "${1:-start}" in
  start)
    mkdir -p "$DIR/root"
    if [[ -f "$DIR/sshd.pid" ]] && kill -0 "$(cat "$DIR/sshd.pid")" 2>/dev/null; then
      echo "Server läuft bereits (PID $(cat "$DIR/sshd.pid"))."
    else
      rm -f "$DIR"/host_key* "$DIR"/client*
      ssh-keygen -q -t ed25519 -N "" -f "$DIR/host_key"
      ssh-keygen -q -t ed25519 -N "" -f "$DIR/client"
      ssh-keygen -q -t ed25519 -N "dodo-passphrase" -f "$DIR/client_enc"
      ssh-keygen -q -t rsa -b 3072 -N "" -f "$DIR/client_rsa"
      cat "$DIR/client.pub" "$DIR/client_enc.pub" "$DIR/client_rsa.pub" > "$DIR/authorized_keys"
      chmod 600 "$DIR/authorized_keys"
      cat > "$DIR/sshd_config" <<CONF
Port 2222
ListenAddress 127.0.0.1
HostKey "$DIR/host_key"
AuthorizedKeysFile "$DIR/authorized_keys"
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no
PidFile "$DIR/sshd.pid"
Subsystem sftp /usr/libexec/sftp-server
# Die Tests melden sich absichtlich oft falsch an; ohne diese Zeilen sperrt OpenSSH die Quelle kurzzeitig.
PerSourcePenalties no
MaxStartups 100
CONF
      /usr/sbin/sshd -f "$DIR/sshd_config" -E "$DIR/sshd.log"
      sleep 1
      echo "Server gestartet (PID $(cat "$DIR/sshd.pid")), erreichbar nur von diesem Mac."
    fi
    echo
    echo "Integrationstests:"
    echo "  DODO_SFTP_TESTS=1 DODO_SFTP_USER=$USER DODO_SFTP_KEY=\"$DIR/client\" DODO_SFTP_KEYS_DIR=\"$DIR\" DODO_SFTP_DIR=\"$DIR/root\" swift test"
    echo
    echo "In der App: Server 127.0.0.1, Port 2222, Benutzer $USER, SSH-Schlüssel $DIR/client, Startordner $DIR/root"
    ;;
  stop)
    if [[ -f "$DIR/sshd.pid" ]]; then kill "$(cat "$DIR/sshd.pid")" 2>/dev/null || true; fi
    rm -rf "$DIR"
    echo "Server beendet, Testschlüssel und Testdaten gelöscht."
    ;;
  *) echo "Aufruf: $0 start|stop"; exit 1 ;;
esac
