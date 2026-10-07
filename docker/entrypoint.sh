#!/bin/sh
# Startet das Dashboard. Läuft der Container als root, wird /data dem
# Benutzer PUID:PGID übergeben und der Server ohne root-Rechte gestartet.
# Jeder Wert funktioniert, auf einer Synology ohne SSH einfach den Standard lassen.
set -e

mkdir -p "$DASHBOARD_DATA_DIR"

if [ "$(id -u)" = "0" ]; then
    chown -R "$PUID:$PGID" "$DASHBOARD_DATA_DIR"
    exec setpriv --reuid="$PUID" --regid="$PGID" --clear-groups \
        pwsh -NoProfile -File /app/server.ps1
fi

exec pwsh -NoProfile -File /app/server.ps1
