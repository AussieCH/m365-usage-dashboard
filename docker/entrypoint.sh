#!/bin/sh
# Startet das Dashboard. Läuft der Container als root, wird /data dem
# Benutzer PUID:PGID übergeben und der Server ohne root-Rechte gestartet.
# Auf einer Synology passend zum Besitzer des freigegebenen Ordners setzen
# (id <benutzer> per SSH, meist 1026:100).
set -e

mkdir -p "$DASHBOARD_DATA_DIR"

if [ "$(id -u)" = "0" ]; then
    chown -R "$PUID:$PGID" "$DASHBOARD_DATA_DIR"
    exec setpriv --reuid="$PUID" --regid="$PGID" --clear-groups \
        pwsh -NoProfile -File /app/server.ps1
fi

exec pwsh -NoProfile -File /app/server.ps1
