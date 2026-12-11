#!/usr/bin/env python3
"""Erzeugt setup/M365-Setup-Anleitung.pdf.

Aufruf:  .venv/bin/python setup/build-anleitung.py
Einmalig: python3 -m venv .venv && .venv/bin/pip install reportlab
"""
from pathlib import Path

from anleitung_stil import W, b, build, c, code, h1, h2, note, p, steps, table

STAND = "07.10.2026"
OUT = Path(__file__).with_name("M365-Setup-Anleitung.pdf")

story = [
    p("M365 Speicher-Dashboard", "title"),
    p(f"Setup-Anleitung Microsoft 365 / Entra ID · Stand {STAND}", "subtitle"),

    h1("1  Übersicht"),
    p("Das Dashboard liest die Speicherbelegung aller Postfächer, OneDrives und SharePoint-Websites "
      "über die Microsoft-Graph-Reports-API aus. Dafür braucht es eine App-Registrierung im "
      "Entra-ID-Tenant des Kunden. Die Einrichtung erledigt das Script " + c("setup.ps1") +
      " in einem Durchgang und dauert rund 5 Minuten."),
    p("Dabei entstehen drei Werte, die das Script direkt im Dashboard einträgt:"),
    table([
        ["Wert", "Entspricht in Entra ID", "Beispiel"],
        ["Tenant-ID", "Verzeichnis-ID (Mandant)", "f6a2…9c1b (GUID)"],
        ["Client-ID", "Anwendungs-ID der App-Registrierung", "3d84…77e2 (GUID)"],
        ["Client-Secret", "Geheimer Clientschlüssel (Wert, nicht ID)", "nur einmal sichtbar"],
    ], [0.22 * W, 0.48 * W, 0.30 * W]),
    p("Benötigte Graph-Berechtigungen (Typ: Anwendung, mit Administratorzustimmung):"),
    table([
        ["Berechtigung", "Zweck", "Pflicht?"],
        ["Reports.Read.All", "Usage-Reports: Postfach-, OneDrive- und SharePoint-Belegung", "ja"],
        ["User.Read.All", "Lizenzzuweisungen pro Benutzer, Erkennung freigegebener Postfächer", "empfohlen"],
        ["Organization.Read.All", "Lizenz-Stammdaten (SKU-Namen)", "empfohlen"],
        ["Sites.Read.All", "Anzeigenamen und URLs der SharePoint-Websites (der Usage-Report liefert "
                           "die Site-URL in vielen Tenants nicht mehr)", "empfohlen"],
    ], [0.27 * W, 0.56 * W, 0.17 * W]),
    note("Ohne die empfohlenen Berechtigungen läuft die Speicher-Erfassung trotzdem. Das Dashboard zeigt "
         "dann einen Hinweis, und je nach Berechtigung fehlen Lizenzspalte, Aufschlüsselung oder "
         "Website-Namen."),

    h1("2  Voraussetzungen"),
    steps([
        "Konto mit der Rolle " + b("Globaler Administrator") + " im Kunden-Tenant.",
        b("PowerShell 7") + " auf dem Rechner, auf dem das Dashboard läuft. Unter Windows: " +
        c("winget install Microsoft.PowerShell"),
        "Der Projektordner des Dashboards, z. B. " + c("C:\\Apps\\m365-usage-dashboard") + ".",
        "Alle PowerShell-Module (Microsoft Graph, Pode, PSSQLite) installiert " + c("setup.ps1") +
        " bei Bedarf selbst.",
    ], bullet=True),

    h1("3  Einrichtung mit setup.ps1 (empfohlen)"),
    h2("3.1  Ablauf"),
    steps([
        "PowerShell 7 im Projektordner öffnen.",
        "Dashboard-Server starten: " + c("pwsh ./start.ps1") + ". Läuft er bereits als Dienst, "
        "entfällt dieser Schritt.",
        "Setup starten: " + c("pwsh ./setup.ps1"),
        "Im Browserfenster mit dem Administratorkonto des Kunden-Tenants anmelden und die "
        "angefragten Berechtigungen bestätigen.",
        "Warten, bis das Script " + b("Fertig") + " meldet. Danach " + c("http://localhost:8080") +
        " öffnen. Die Daten sind bereits erfasst.",
    ]),
    h2("3.2  Was das Script erledigt"),
    steps([
        "Fehlende PowerShell-Module installieren.",
        "App-Registrierung " + b("Speicher-Dashboard") + " anlegen oder eine vorhandene weiterverwenden.",
        "Die vier Graph-Berechtigungen direkt als App-Rollen zuweisen (entspricht der "
        "Administratorzustimmung) und fehlende Rollen ergänzen.",
        "Ein Client-Secret mit 24 Monaten Laufzeit erstellen.",
        "Die Pseudonymisierung der Microsoft-365-Berichte abschalten, damit Klarnamen statt Hashes "
        "erscheinen (siehe 5.4).",
        "Tenant-ID, Client-ID und Secret im Dashboard eintragen. Läuft der Server, gehen die Werte über "
        "seine Schnittstelle, und der Server verschlüsselt das Secret unter seinem eigenen Konto.",
        "Verbindung testen und die erste Erfassung starten. Solange neue Berechtigungen noch nicht "
        "aktiv sind, versucht es das Script bis zu 10 Minuten lang erneut.",
    ]),
    h2("3.3  Beispielausgabe"),
    code("""
==> App-Registrierung 'Speicher-Dashboard'
    [OK] angelegt
         Client-ID 3d84a1f0-5c2e-4b7a-9e11-0f6c2d4b77e2

==> Berechtigungen und Administratorzustimmung
    [OK] Reports.Read.All
    [OK] User.Read.All
    [OK] Organization.Read.All
    [OK] Sites.Read.All

==> Client-Secret
    [OK] erstellt, gültig bis 07.10.2028

==> Berichtseinstellung (Klarnamen statt Pseudonyme)
    [OK] Pseudonymisierung abgeschaltet

==> Dashboard konfigurieren
    [OK] an den laufenden Server übergeben (http://localhost:8080)

==> Verbindung testen
    [OK] Token erhalten

==> Erste Erfassung
    [OK] 35 Benutzer und 22 Websites erfasst (Stand 05.10.2026)
"""),
    h2("3.4  Optionen"),
    table([
        ["Aufruf", "Wirkung"],
        [c("pwsh ./setup.ps1"), "Standard: alles in einem Lauf."],
        [c("pwsh ./setup.ps1 -AppName 'Name'"), "Anderer Name für die App-Registrierung."],
        [c("pwsh ./setup.ps1 -KeepConcealedNames"),
         "Berichtseinstellung nicht ändern. Das Dashboard zeigt dann nur Pseudonyme."],
        [c("pwsh ./setup.ps1 -DeviceCode"),
         "Anmeldung per Gerätecode statt Browserfenster. Hilft, wenn die Anmeldung mit "
         "«InteractiveBrowserCredential authentication failed» scheitert (Admin-PowerShell "
         "unter anderem Konto, Remotedesktop). Das Script wechselt bei diesem Fehler auch selbst dorthin."],
        [c("pwsh ./setup.ps1 -TenantId kunde.onmicrosoft.com"),
         "Tenant fest vorgeben, wenn das Konto in mehreren Tenants ist."],
    ], [0.45 * W, 0.55 * W]),
    note(b("Secret erneuern:") + " Das Secret läuft nach 24 Monaten ab. Einfach " + c("setup.ps1") +
         " erneut ausführen. Das Script verwendet die vorhandene App, erstellt ein neues Secret und trägt "
         "es ein. Das Ablaufdatum steht am Ende der Ausgabe."),
    note(b("Server als Dienst unter Windows:") + " Das Script möglichst ausführen, während der Dienst "
         "läuft. Dann verschlüsselt der Dienst das Secret unter seinem eigenen Konto (z. B. SYSTEM). "
         "Läuft der Server nicht, speichert das Script das Secret für das angemeldete Konto. Ein Dienst "
         "unter einem anderen Konto kann es dann nicht lesen, und das Script muss bei laufendem Dienst "
         "nochmals laufen."),

    h1("4  Prüfen und reparieren"),
    p(c("setup/02-get-ids.ps1") + " liest Tenant-ID und Client-ID einer bestehenden Registrierung aus, "
      "listet die Laufzeiten der Secrets und prüft alle vier Berechtigungen:"),
    code("""
pwsh ./setup/02-get-ids.ps1          # nur prüfen
pwsh ./setup/02-get-ids.ps1 -Fix     # fehlende Berechtigungen direkt zuweisen
"""),
    note("Fehlende Berechtigungen immer mit " + c("-Fix") + " oder " + c("setup.ps1") + " ergänzen, nicht "
         "mit dem Knopf «Administratorzustimmung erteilen» im Portal. Dieser Knopf kann bestehende "
         "Zuweisungen still zurücksetzen."),
    p("Die Tenant-ID lässt sich zur Not auch ohne Anmeldung über die Domain des Kunden ermitteln:"),
    code("""
$domain = "kunde.ch"
$url = "https://login.microsoftonline.com/$domain/v2.0/.well-known/openid-configuration"
(Invoke-RestMethod $url).issuer
# -> https://login.microsoftonline.com/<TENANT-ID>/v2.0
"""),

    h1("5  Alternative: Einrichtung von Hand im Portal"),
    p("Nur nötig, wenn " + c("setup.ps1") + " nicht ausgeführt werden kann oder darf. Die Einzelschritte "
      "gibt es zusätzlich als Scripts in " + c("setup/") + ": " + c("01-register-app.ps1") +
      " (App, Berechtigungen, Secret) und " + c("03-report-settings.ps1") + " (Berichtseinstellung)."),
    h2("5.1  App registrieren"),
    steps([
        c("https://entra.microsoft.com") + " öffnen und als Administrator anmelden.",
        "Navigation: Identität > Anwendungen > App-Registrierungen > Neue Registrierung.",
        "Name: z. B. " + b("Speicher-Dashboard") + ". Kontotyp: " + b("Nur Konten in diesem "
        "Organisationsverzeichnis") + " (einzelner Mandant). Umleitungs-URI leer lassen.",
        b("Registrieren") + " klicken. Auf der Übersichtsseite stehen jetzt Anwendungs-ID (Client) und "
        "Verzeichnis-ID (Mandant). Beide notieren.",
    ]),
    h2("5.2  Berechtigungen erteilen"),
    steps([
        "In der App-Registrierung: API-Berechtigungen > Berechtigung hinzufügen > Microsoft Graph.",
        b("Anwendungsberechtigungen") + " wählen, nicht «Delegierte Berechtigungen».",
        "Suchen und anhaken: Reports.Read.All, User.Read.All, Organization.Read.All, Sites.Read.All. "
        "Dann " + b("Berechtigungen hinzufügen") + ".",
        b("Administratorzustimmung für &lt;Organisation&gt; erteilen") + " klicken und bestätigen. Alle "
        "vier Zeilen müssen danach den Status «Gewährt» zeigen.",
    ]),
    h2("5.3  Client-Secret erstellen"),
    steps([
        "Zertifikate &amp; Geheimnisse > Neuer geheimer Clientschlüssel.",
        "Beschreibung z. B. " + b("Dashboard") + ", Gültigkeit 24 Monate, " + b("Hinzufügen") + ".",
        "Die Spalte " + b("Wert") + " sofort kopieren, nicht die «Geheimnis-ID». Der Wert ist nur direkt "
        "nach dem Erstellen sichtbar.",
        "Ablaufdatum vormerken. Danach schlägt die Erfassung fehl, bis ein neues Secret hinterlegt ist.",
    ]),
    h2("5.4  Klarnamen in Berichten aktivieren"),
    p("Microsoft pseudonymisiert die Usage-Reports in vielen Tenants standardmässig. Statt Namen, UPNs "
      "und Site-URLs liefern sie dann nur Hashes, und das Dashboard zeigt eine rote Warnung."),
    steps([
        c("https://admin.microsoft.com") + " > Einstellungen > Organisationseinstellungen > Reiter "
        "Dienste > Berichte.",
        "Den Haken bei «Benutzer-, Gruppen- und Websitenamen in allen Berichten verbergen» entfernen "
        "und speichern. In älteren Fassungen heisst die Option «Verborgene … anzeigen» und muss "
        "angehakt werden.",
        "Direktlink: " + c("https://admin.microsoft.com/#/Settings/Services/:/Settings/L1/Reports"),
    ]),
    note("Die Änderung wirkt erst auf neu erzeugte Reports. Microsoft aktualisiert sie mit rund 24 bis "
         "48 Stunden Verzögerung, Klarnamen erscheinen also meist ab dem Folgetag."),
    h2("5.5  Werte im Dashboard eintragen"),
    steps([
        "Dashboard starten (" + c("pwsh ./start.ps1") + ") und " + c("http://localhost:8080") + " öffnen.",
        "Oben rechts " + b("Einstellungen") + " öffnen, Tenant-ID, Client-ID und Client-Secret eintragen. "
        "Falls der Demo-Modus aktiv ist, den Haken entfernen.",
        b("Verbindung testen") + " klicken. Es muss «Verbindung erfolgreich» erscheinen.",
        b("Speichern") + ", dann " + b("Jetzt erfassen") + ".",
    ]),
    note("Vorher im Demo-Modus getestet? Für einen sauberen Start ohne Demodaten den Server stoppen ("
         + c("pwsh ./stop.ps1") + "), die Datei " + c("data/usage.db") + " löschen und neu starten."),

    h1("6  Betrieb in Docker (z. B. Synology)"),
    p("Statt auf einem Windows-Server kann das Dashboard als Container laufen, etwa im Synology "
      "Container Manager (DSM 7.2 oder neuer). Das Image " + c("ghcr.io/aussiech/m365-usage-dashboard") +
      " gibt es für amd64 und arm64. Die App-Registrierung erfolgt wie in Kapitel 5 im Portal, "
      + c("setup.ps1") + " wird dafür nicht gebraucht."),
    h2("6.1  Einrichtung auf der Synology"),
    steps([
        "In der File Station einen Ordner anlegen, z. B. " + c("docker/m365-dashboard") + ".",
        "Container Manager > Projekt > Erstellen. Als Pfad den Ordner wählen, als Quelle "
        "«docker-compose.yml erstellen» und den Inhalt der Datei " + c("docker-compose.yml") +
        " aus dem Repository einfügen.",
        "Darin " + c("DASHBOARD_PASSWORD") + " und " + c("DASHBOARD_SECRET_KEY") + " durch eigene, "
        "lange Zufallstexte ersetzen. Mit den Beispielwerten startet der Container nicht.",
        "Projekt erstellen und starten. Danach " + c("http://&lt;NAS&gt;:8080") + " öffnen, mit "
        + c("admin") + " und dem Passwort anmelden und die Werte wie in Abschnitt 5.5 eintragen.",
    ]),
    h2("6.2  Umgebungsvariablen"),
    table([
        ["Variable", "Bedeutung"],
        [c("DASHBOARD_PASSWORD"), "Pflicht. Passwort für die Anmeldung am Dashboard."],
        [c("DASHBOARD_USER"), "Benutzername für die Anmeldung, Standard admin."],
        [c("DASHBOARD_SECRET_KEY"), "Langer Zufallstext. Verschlüsselt das Client-Secret in "
         + c("settings.json") + ". Nach dem ersten Speichern nicht mehr ändern, sonst das Secret "
         "neu eintragen."],
        [c("PUID") + ", " + c("PGID"), "Benutzer-ID, unter der der Server läuft (nicht als root). Der "
         "Container übergibt den Datenordner beim Start selbst an diese ID, die Standardwerte "
         "funktionieren also ohne Anpassung."],
        [c("TZ"), "Zeitzone für die Wochenerfassung, Standard Europe/Zurich."],
        [c("M365_TENANT_ID") + ", " + c("M365_CLIENT_ID") + ", " + c("M365_CLIENT_SECRET"),
         "Optional. Geben die Werte fest vor, die Felder in den Einstellungen sind dann gesperrt."],
    ], [0.38 * W, 0.62 * W]),
    note(b("Sicherheit:") + " Die Anmeldung läuft über HTTP Basic Auth. Im eigenen LAN ist das "
         "vertretbar. Soll das Dashboard über das Internet oder ein Gastnetz erreichbar sein, unbedingt "
         "HTTPS davorschalten, z. B. mit dem Reverse-Proxy der Synology (Systemsteuerung > "
         "Anmeldeportal > Erweitert > Reverse-Proxy) und einem Let's-Encrypt-Zertifikat."),
    note(b("Update:") + " Container Manager > Image > m365-usage-dashboard > Aktualisieren, oder im "
         "Projekt «Erstellen» erneut ausführen. Die Daten im Ordner " + c("data") + " bleiben erhalten."),

    h1("7  Fehlerbehebung"),
    table([
        ["Symptom", "Ursache und Lösung"],
        ["setup.ps1: «InteractiveBrowserCredential authentication failed»",
         "Die Windows-Anmeldung (WAM) scheitert, typisch in einer Admin-PowerShell unter einem anderen "
         "Konto. setup.ps1 wechselt dann auf Gerätecode. Ältere Fassung: " + c("pwsh ./setup.ps1 -DeviceCode") + "."],
        ["Gerätecode: «Authentication timed out after 120 seconds»",
         "Die Graph-PowerShell wartet nur 2 Minuten. Die Seite microsoft.com/device vorher öffnen und "
         "den Code sofort eingeben. Erscheinen zwei Codes, gilt der untere. Klappt es nicht, Einrichtung "
         "von Hand (Kapitel 5)."],
        ["Sicherheitswarnung «Nur Skripte ausführen, denen Sie vertrauen»",
         "Dateien stammen aus einem ZIP aus dem Internet. Im Ordner einmal "
         + c("Get-ChildItem -Recurse | Unblock-File") + " ausführen."],
        ["setup.ps1 startet nicht: «… is not digitally signed» oder «running scripts is disabled»",
         "Ausführungsrichtlinie von Windows. Einmalig " + c("Unblock-File ./setup.ps1") + " ausführen "
         "oder das Script mit " + c("pwsh -ExecutionPolicy Bypass -File ./setup.ps1") + " starten."],
        ["setup.ps1 bricht ab: «Authorization_RequestDenied» oder «Insufficient privileges»",
         "Das angemeldete Konto ist kein Globaler Administrator. Mit einem passenden Konto erneut "
         "ausführen."],
        ["setup.ps1: «Verbindung noch nicht möglich»",
         "Ein neues Secret braucht manchmal länger, bis Entra ID es annimmt. Einige Minuten warten und "
         "im Dashboard unter Einstellungen «Verbindung testen» klicken."],
        ["setup.ps1: «Einzelne Berechtigungen sind noch nicht aktiv»",
         "Neue Berechtigungen brauchen bis zu 15 Minuten. Danach im Dashboard «Jetzt erfassen» klicken."],
        ["«Verbindung fehlgeschlagen … AADSTS7000215»",
         "Ungültiges oder abgelaufenes Secret, oder bei Handeinrichtung die «Geheimnis-ID» statt des "
         "«Werts» kopiert. " + c("setup.ps1") + " erneut ausführen."],
        ["«Verbindung fehlgeschlagen … AADSTS700016»",
         "Client-ID falsch oder App im falschen Tenant angelegt. Mit " + c("02-get-ids.ps1") + " prüfen."],
        ["«Verbindung fehlgeschlagen … AADSTS90002»",
         "Tenant-ID falsch (Tippfehler oder GUID eines anderen Tenants)."],
        ["Erfassung: Fehler 403 (Forbidden)",
         "Berechtigung fehlt oder wurde als «Delegiert» statt «Anwendung» angelegt. "
         + c("02-get-ids.ps1 -Fix") + " ausführen."],
        ["Erfassung: «S2SUnauthorized» oder «Invalid permission»",
         "Administratorzustimmung fehlt. Unter API-Berechtigungen steht dann «Für … nicht erteilt». "
         "«Administratorzustimmung erteilen» klicken (Rolle Global Administrator, ggf. per PIM "
         "aktivieren), danach den Server neu starten."],
        ["Docker: Browser fragt immer wieder nach dem Passwort",
         "Benutzername oder Passwort stimmen nicht mit " + c("DASHBOARD_USER") + " und "
         + c("DASHBOARD_PASSWORD") + " überein."],
        ["Docker: Container startet nicht, Log nennt DASHBOARD_PASSWORD",
         "Passwort fehlt oder steht noch auf dem Beispielwert. In der Compose-Datei setzen."],
        ["Docker: Fehler oder Startgrund unklar",
         "Container Manager > Container > m365-usage-dashboard > Protokoll. Dort steht der Grund im "
         "Klartext."],
        ["Rote Warnung «Benutzernamen sind pseudonymisiert»",
         "Berichtseinstellung noch aktiv (Abschnitt 5.4). Nach dem Umstellen bis zum Folgetag warten "
         "und neu erfassen."],
        ["Banner «Lizenzinformationen fehlen»",
         "User.Read.All oder Organization.Read.All fehlt. Optional, die Speicherdaten funktionieren "
         "trotzdem. " + c("02-get-ids.ps1 -Fix") + " ergänzt sie."],
        ["Erfassung leer, 0 Benutzer",
         "Frisch eingerichteter Tenant oder Reports noch nicht erzeugt. Microsoft erzeugt sie mit bis zu "
         "48 Stunden Verzug."],
        ["Werte wirken 1 bis 2 Tage alt",
         "Normal. Die Reports-API liefert immer den Stand von vor rund 24 bis 48 Stunden "
         "(Report Refresh Date)."],
    ], [0.38 * W, 0.62 * W], keep=False),

    h1("Anhang: Feste Microsoft-GUIDs"),
    p("Diese IDs sind von Microsoft global festgelegt und in jedem Tenant gleich. Sie stehen so auch in "
      "den Scripts."),
    table([
        ["Objekt", "GUID"],
        ["Microsoft Graph (Resource-App)", c("00000003-0000-0000-c000-000000000000")],
        ["App-Rolle Reports.Read.All", c("230c1aed-a721-4c5d-9cb4-a90514e508ef")],
        ["App-Rolle User.Read.All", c("df021288-bdef-4463-88db-98f22de89214")],
        ["App-Rolle Organization.Read.All", c("498476ce-e0fe-48b0-b801-37ba7e2685c6")],
        ["App-Rolle Sites.Read.All", c("332a536c-c7ef-4017-ab91-336970924f0d")],
    ], [0.42 * W, 0.58 * W]),
]

build(OUT, story, "Setup-Anleitung")
