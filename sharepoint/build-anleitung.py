#!/usr/bin/env python3
"""Erzeugt sharepoint/M365-SharePoint-Anleitung.pdf (Inhalt wie sharepoint/ANLEITUNG.md).

Aufruf:  .venv/bin/python sharepoint/build-anleitung.py
Einmalig: python3 -m venv .venv && .venv/bin/pip install reportlab
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "setup"))

from reportlab.graphics.shapes import Drawing, Line, Polygon, Rect, String  # noqa: E402
from reportlab.platypus import KeepTogether  # noqa: E402

from anleitung_stil import (ACCENT, GRID, HEAD_BG, INK, MUTED, W, b, build, c,  # noqa: E402
                            code, h1, h2, note, p, steps, table)

STAND = "11.12.2026"
OUT = Path(__file__).with_name("M365-SharePoint-Anleitung.pdf")


def flow():
    """Ablauf: Runbook > Graph > SharePoint < Webpart, als Kästchen mit Pfeilen."""
    boxes = [
        ("Azure Automation", "Runbook, Zeitplan täglich 06:00"),
        ("Microsoft Graph", "Usage-Reports, Lizenzen, Websites"),
        ("SharePoint-Bibliothek «Speicher-Dashboard»", "config.json, dashboard.json, snapshots/"),
        ("SharePoint-Webpart", "auf einer Seite der Website"),
    ]
    arrows = [
        ("Anmeldung mit Managed Identity, kein Secret", "down"),
        ("schreibt die Daten (nur diese Website)", "down"),
        ("liest mit den Rechten des Betrachters", "up"),
    ]
    bw, bh, gap = 0.5 * W, 34, 26
    height = len(boxes) * bh + (len(boxes) - 1) * gap + 2
    d = Drawing(W, height)
    x = 0
    for i, (title, sub) in enumerate(boxes):
        y = height - 1 - (i + 1) * bh - i * gap
        d.add(Rect(x, y, bw, bh, fillColor=HEAD_BG, strokeColor=GRID, strokeWidth=0.8, rx=3, ry=3))
        d.add(String(x + 10, y + bh - 14, title, fontName="Helvetica-Bold", fontSize=9, fillColor=INK))
        d.add(String(x + 10, y + 8, sub, fontName="Helvetica", fontSize=8, fillColor=MUTED))
        if i < len(arrows):
            label, direction = arrows[i]
            ax = x + bw / 2
            top, bottom = y, y - gap
            d.add(Line(ax, top, ax, bottom, strokeColor=ACCENT, strokeWidth=1.2))
            tip, base = (bottom, bottom + 6) if direction == "down" else (top, top - 6)
            d.add(Polygon([ax - 4, base, ax + 4, base, ax, tip], fillColor=ACCENT, strokeColor=ACCENT))
            d.add(String(ax + 10, (top + bottom) / 2 - 3, label, fontName="Helvetica", fontSize=8,
                         fillColor=INK))
    return d


story = [
    p("M365 Speicher-Dashboard", "title"),
    p(f"Einrichtung in Azure und SharePoint, ohne eigenen Server · Stand {STAND}", "subtitle"),
    note(b("Stand:") + " Die Datenerfassung (Azure-Runbook) und das Einrichtungsscript sind fertig. "
         "Das SharePoint-Webpart, das die Daten anzeigt, ist in Arbeit. Bis dahin liegen die Daten als "
         + c("dashboard.json") + " in der Bibliothek und lassen sich dort prüfen."),

    h1("1  Überblick"),
    flow(),
    p(""),
    p("Was das für den Betrieb bedeutet:"),
    steps([
        b("Kein Server, kein Secret.") + " Es läuft nichts beim Kunden vor Ort, und es gibt kein "
        "Client-Secret, das nach 24 Monaten abläuft.",
        b("Wer die Zahlen sieht, regeln die Berechtigungen der SharePoint-Website.") + " Wer die "
        "Website lesen darf, sieht das Dashboard.",
        b("Minimale Rechte.") + " Die Managed Identity darf Berichte lesen, aber nur auf diese eine "
        "Website schreiben.",
    ], bullet=True),
    p("Dateien in der Bibliothek:"),
    table([
        ["Datei", "Inhalt"],
        [c("config.json"), "Aktualisierungsintervall und Sprache"],
        [c("dashboard.json"), "aktuelle Daten und Verlauf für das Webpart"],
        [c("snapshots/&lt;datum&gt;.json"), "vollständiger Stand jeder Erfassung (Archiv)"],
    ], [0.35 * W, 0.65 * W]),

    KeepTogether([h2("1.1  Aktualisierung"),
    p("Das Runbook läuft jeden Tag und entscheidet selbst, ob erfasst wird:"),
    table([
        ["Einstellung", "Erfasst wird"],
        [c("daily") + " (täglich)", "jeden Tag"],
        [c("weekly") + " (wöchentlich, Standard)", "wenn die letzte Erfassung mindestens 7 Tage her ist"],
        [c("biweekly") + " (zweiwöchentlich)", "wenn sie mindestens 14 Tage her ist"],
        [c("monthly") + " (monatlich)", "beim ersten Lauf in einem neuen Kalendermonat"],
    ], [0.38 * W, 0.62 * W])]),
    p("Scheitert ein Lauf, holt der Lauf am nächsten Tag die Erfassung automatisch nach."),
    note("Microsoft erzeugt die Berichte mit 24 bis 48 Stunden Verzögerung. Auch bei täglicher "
         "Erfassung zeigen die Zahlen immer den Stand von vorgestern."),

    h1("2  Lizenzen und Kosten"),
    table([
        ["Was", "Nötig", "Bemerkung"],
        [b("Microsoft 365"), "jeder Plan mit SharePoint Online",
         "Business Basic, Standard, Premium, E3, E5 usw. Die Usage-Reports sind in allen Plänen enthalten."],
        [b("Lizenz für Betrachter"), "SharePoint-Lizenz",
         "Wer das Dashboard ansehen soll, braucht Zugriff auf die Website. Eine Zusatzlizenz ist nicht nötig."],
        [b("Azure-Abonnement"), "ja",
         "Ein bestehendes Abo des Kunden genügt. Sonst ein Abo mit nutzungsbasierter Bezahlung "
         "(Kreditkarte) oder über den CSP-Partner."],
        [b("Microsoft Entra ID"), "Free genügt",
         "Managed Identities gibt es in allen Entra-Stufen. P1 oder P2 ist nicht nötig."],
        [b("Power BI, Power Automate Premium"), "nein", "wird nicht verwendet"],
    ], [0.27 * W, 0.25 * W, 0.48 * W]),
    p(b("Laufende Kosten:") + " Azure Automation enthält pro Abo und Monat 500 Minuten Laufzeit gratis. "
      "Ein Lauf dauert ein bis zwei Minuten, an Tagen ohne Erfassung wenige Sekunden. Auch bei "
      "täglicher Erfassung bleibt man weit unter der Gratisgrenze. Die Dateien in SharePoint belegen "
      "pro Erfassung einige 100 KB."),

    h1("3  Benötigte Rollen"),
    table([
        ["Schritt", "Rolle"],
        ["Automation-Konto erstellen", "im Azure-Abo " + b("Mitwirkender") + " (Contributor) oder "
         + b("Besitzer") + " auf der Ressourcengruppe"],
        [c("setup-sharepoint.ps1") + " ausführen", b("Globaler Administrator") + " (alternativ "
         "Administrator für privilegierte Rollen plus SharePoint-Administrator)"],
        ["Berichtseinstellung ändern", "Globaler Administrator"],
        ["Webpart im App-Katalog freigeben", b("SharePoint-Administrator")],
        ["Webpart auf die Seite setzen", "Besitzer der SharePoint-Website"],
    ], [0.38 * W, 0.62 * W]),
    p("Wird die Rolle per PIM vergeben, vorher unter Entra > Privileged Identity Management > "
      "Meine Rollen aktivieren."),

    h1("4  Einrichtung"),
    h2("4.1  SharePoint-Website festlegen"),
    p("Das Dashboard enthält Speicherdaten pro Person. Es gehört deshalb auf eine Website, die nur "
      "berechtigte Personen sehen, zum Beispiel die IT- oder GL-Website."),
    p("Soll es eine neue Website sein: SharePoint Admin Center > Websites > Aktive Websites > Erstellen > "
      + b("Teamwebsite") + " (ohne Microsoft 365-Gruppe reicht), Name z. B. «Speicher-Dashboard». Die "
      "URL notieren, etwa " + c("https://kunde.sharepoint.com/sites/Speicher-Dashboard") + "."),

    h2("4.2  Automation-Konto erstellen"),
    steps([
        c("https://portal.azure.com") + " öffnen und " + b("Automation-Konten") + " suchen.",
        b("Erstellen") + " klicken.",
        "Reiter " + b("Grundlagen") + ": Abonnement wählen. Ressourcengruppe " + b("Neu erstellen")
        + ", z. B. " + c("rg-m365-dashboard") + ". Name z. B. " + c("aa-m365-speicher") + ". Region "
        + b("Switzerland North") + ", damit die Verarbeitung in der Schweiz läuft.",
        "Reiter " + b("Erweitert") + ": " + b("Systemseitig zugewiesen") + " muss angehakt sein (Standard).",
        "Reiter " + b("Netzwerk") + ": Öffentlicher Zugriff (Standard) lassen.",
        b("Überprüfen + erstellen") + ", dann " + b("Erstellen") + ". Nach etwa einer Minute ist das "
        "Konto bereit.",
        "Im neuen Konto: " + b("Kontoeinstellungen > Identität") + ", Reiter " + b("Systemseitig zugewiesen")
        + ". Status muss " + b("Ein") + " sein. Die " + b("Objekt-ID (Prinzipal)") + " kopieren.",
    ]),

    h2("4.3  Berechtigungen, Bibliothek und Freigabe einrichten"),
    p("Die Rechte einer Managed Identity lassen sich im Portal nicht per Klick vergeben. Das übernimmt "
      "das Script " + c("setup-sharepoint.ps1") + ". Es braucht kein PowerShell-Modul und meldet sich "
      "per Gerätecode an, mit 15 Minuten Zeit für die Eingabe."),
    p(b("Variante A: Azure Cloud Shell (empfohlen, nichts zu installieren)")),
    steps([
        "Im Azure-Portal oben auf das Cloud-Shell-Symbol " + c("&gt;_") + " klicken und "
        + b("PowerShell") + " wählen. Beim ersten Mal «Kein Speicherkonto erforderlich» wählen.",
        b("Dateien verwalten > Hochladen") + " und " + c("setup-sharepoint.ps1") + " hochladen.",
        "Ausführen, mit eigener Website-URL und der Objekt-ID aus 4.2:",
    ]),
    code("""
./setup-sharepoint.ps1 `
    -SiteUrl https://kunde.sharepoint.com/sites/Speicher-Dashboard `
    -ManagedIdentityObjectId <Objekt-ID> `
    -Interval weekly
"""),
    p(b("Variante B: lokal") + " in PowerShell 7 unter Windows oder macOS mit demselben Befehl. Unter "
      "Windows bei einer Sicherheitswarnung zuerst " + c("Unblock-File ./setup-sharepoint.ps1")
      + " ausführen."),
    p("Das Script zeigt einen Code an. " + c("https://login.microsoft.com/device") + " öffnen (auch am "
      "Handy), Code eingeben und mit dem Global Administrator anmelden. Erscheint eine "
      "Zustimmungsseite, den Haken bei " + b("Im Namen Ihrer Organisation zustimmen") + " setzen und "
      + b("Akzeptieren") + "."),
    p("Das Script weist der Managed Identity diese Graph-Anwendungsberechtigungen zu:"),
    table([
        ["Berechtigung", "Wofür"],
        [c("Reports.Read.All"), "Speicher-Berichte (Pflicht)"],
        [c("User.Read.All"), "Lizenzen pro Person, freigegebene Postfächer"],
        [c("Organization.Read.All"), "Namen der Lizenzen"],
        [c("Sites.Read.All"), "Namen der SharePoint-Websites"],
        [c("Sites.Selected"), "Schreiben, aber nur auf die freigegebene Website"],
    ], [0.35 * W, 0.65 * W]),
    p("Danach legt es auf der Website die Bibliothek " + b("Speicher-Dashboard") + " an, gibt der "
      "Managed Identity Schreibrecht auf genau diese Website und legt " + c("config.json") + " mit "
      "Intervall und Sprache an. Das Script kann gefahrlos erneut laufen, etwa um das Intervall zu "
      "ändern (siehe 5.1)."),

    h2("4.4  Klarnamen in den Berichten einschalten"),
    p("Viele Tenants pseudonymisieren die Berichte. Dann stehen statt Namen nur Kennungen im Dashboard."),
    steps([
        c("https://admin.microsoft.com/#/Settings/Services/:/Settings/L1/Reports") + " öffnen.",
        "Den Haken bei " + b("Benutzer-, Gruppen- und Websitenamen in allen Berichten verbergen")
        + " entfernen und speichern.",
    ]),
    p("Die Klarnamen erscheinen nach 24 bis 48 Stunden."),

    h2("4.5  Runbook importieren"),
    steps([
        "Im Automation-Konto: " + b("Prozessautomatisierung > Runbooks > Runbook importieren") + ".",
        "Datei: " + c("M365-Speicher-Runbook.ps1") + " aus dem Ordner " + c("sharepoint") + ".",
        "Name " + c("M365-Speicher-Erfassung") + ", Typ " + b("PowerShell") + ", Laufzeitversion "
        + b("7.4") + " (oder neuer).",
        b("Importieren") + ". Danach im Runbook " + b("Bearbeiten > Veröffentlichen") + " und bestätigen.",
    ]),
    note(b("Wichtig:") + " Hochgeladen wird " + c("M365-Speicher-Runbook.ps1") + ", nicht "
         + c("runbook/Collect-M365Usage.ps1") + ". Nur die erste Datei enthält allen nötigen Code."),

    h2("4.6  Variable für die Website anlegen"),
    steps([
        "Im Automation-Konto: " + b("Freigegebene Ressourcen > Variablen > Variable hinzufügen") + ".",
        "Name " + c("DashboardSiteUrl") + ", Typ " + b("Zeichenfolge") + ", Wert: die URL der Website "
        "aus 4.1, Verschlüsselt " + b("Nein") + ".",
        b("Erstellen") + ".",
    ]),

    h2("4.7  Testlauf"),
    steps([
        "Runbook " + c("M365-Speicher-Erfassung") + " öffnen und " + b("Starten") + " klicken.",
        "Parameter " + b("FORCE") + " auf " + b("True") + " setzen, alle anderen leer lassen, " + b("OK") + ".",
        "Nach ein bis zwei Minuten unter " + b("Ausgabe") + " prüfen. Erwartet wird eine Zeile wie "
        + c("Fertig: 25 Benutzer, 12 Websites, Report-Datum 2026-12-09."),
        "In der Bibliothek «Speicher-Dashboard» liegen jetzt " + c("dashboard.json") + " und der Ordner "
        + c("snapshots") + ".",
    ]),
    p("Kommt ein Fehler 403: Neue Rechte einer Managed Identity brauchen manchmal bis zu einer Stunde. "
      "Später erneut versuchen. Siehe auch Kapitel 7."),

    h2("4.8  Zeitplan anlegen"),
    steps([
        "Im Runbook: " + b("Ressourcen > Zeitpläne > Zeitplan hinzufügen") + ".",
        b("Zeitplan mit Runbook verknüpfen > Neuen Zeitplan hinzufügen") + ": Name " + c("täglich 06:00")
        + ", Start morgen 06:00, Zeitzone " + b("Schweiz") + " (bzw. «(UTC+01:00) Amsterdam, Berlin, "
        "Bern …»), " + b("Wiederkehrend") + ", alle " + b("1 Tag") + ", kein Ablauf.",
        b("Erstellen") + ". Unter " + b("Parameter und Ausführungseinstellungen") + " nichts ändern "
        "(FORCE bleibt False).",
        b("OK") + ".",
    ]),
    note("Der Zeitplan ist immer täglich, auch bei wöchentlicher oder monatlicher Erfassung. Ob "
         "tatsächlich erfasst wird, entscheidet das Runbook anhand von " + c("config.json") + "."),

    h2("4.9  Webpart einbinden (sobald verfügbar)"),
    steps([
        "SharePoint Admin Center > " + b("Weitere Features > Apps > Öffnen") + ". Beim ersten Aufruf "
        "wird der App-Katalog automatisch angelegt.",
        b("Hochladen") + " und die Datei " + c("m365-speicher-dashboard.sppkg") + " wählen.",
        b("Diese App für alle Websites verfügbar machen") + " anhaken und " + b("Bereitstellen") + ".",
        "Auf der Website aus 4.1 eine Seite öffnen, " + b("Bearbeiten") + ", " + b("+") + " und Webpart "
        + b("Speicher-Dashboard") + " einfügen. " + b("Erneut veröffentlichen") + ".",
    ]),
    p("Das Webpart braucht keine eigenen API-Berechtigungen. Es liest nur die Dateien der Bibliothek, "
      "mit den Rechten der Person, die die Seite ansieht."),

    h1("5  Betrieb"),
    h2("5.1  Intervall ändern"),
    steps([
        c("setup-sharepoint.ps1") + " erneut ausführen, mit " + c("-Interval daily") + ", "
        + c("weekly") + ", " + c("biweekly") + " oder " + c("monthly") + ".",
        "Im Webpart unter den Einstellungen (sobald verfügbar, nur für Website-Besitzer).",
        "Von Hand: eine Datei " + c("config.json") + " mit folgendem Inhalt in die Bibliothek hochladen "
        "und die bestehende ersetzen.",
    ], bullet=True),
    code('{"interval":"monthly","language":"de"}'),
    p("Die Änderung gilt ab dem nächsten täglichen Lauf."),
    h2("5.2  Sofort erfassen"),
    p("Runbook öffnen, " + b("Starten") + ", Parameter " + b("FORCE = True") + "."),
    h2("5.3  Überwachung"),
    p("Im Runbook unter " + b("Aufträge") + " stehen alle Läufe mit Status und Ausgabe, 30 Tage lang. "
      "Wer bei Fehlern eine E-Mail möchte: Automation-Konto > " + b("Überwachung > Warnungen > "
      "Warnungsregel erstellen") + ", Signal «Gesamtzahl der Aufträge», gefiltert auf Status "
      "«Fehlgeschlagen»."),
    h2("5.4  Runbook aktualisieren"),
    p("Bei einer neuen Version: im Runbook " + b("Bearbeiten") + ", Inhalt durch die neue "
      + c("M365-Speicher-Runbook.ps1") + " ersetzen, " + b("Veröffentlichen") + ". Zeitplan, Variable "
      "und Daten bleiben erhalten."),

    h1("6  Sicherheit und Datenschutz"),
    steps([
        b("Keine Zugangsdaten gespeichert.") + " Die Managed Identity ist an das Automation-Konto "
        "gebunden und kann ausserhalb davon nicht verwendet werden.",
        b("Lesen tenantweit, schreiben nur auf einer Website.") + " Durch " + c("Sites.Selected")
        + " kann die Identität keine anderen Websites verändern.",
        b("Personenbezogene Daten.") + " Die Dateien enthalten Namen, Anmeldenamen und Speicherwerte "
        "pro Person. Die Website entsprechend einschränken und im Verarbeitungsverzeichnis aufführen.",
        b("Datenstandort.") + " Automation-Konto in Switzerland North, die Dateien liegen im "
        "SharePoint des Kunden.",
        b("Optional weniger Rechte.") + " Ohne " + c("User.Read.All") + " und "
        + c("Organization.Read.All") + " fehlen die Lizenzangaben, ohne " + c("Sites.Read.All")
        + " die Namen der Websites. Die Speicherwerte funktionieren trotzdem.",
    ], bullet=True),

    h1("7  Fehlerbehebung"),
    table([
        ["Meldung im Runbook", "Ursache und Lösung"],
        ["«Keine Managed Identity gefunden»",
         "Automation-Konto > Identität > Systemseitig zugewiesen auf " + b("Ein") + " stellen."],
        ["«SiteUrl fehlt»", "Variable " + c("DashboardSiteUrl") + " fehlt oder ist falsch geschrieben (4.6)."],
        ["«Bibliothek … nicht gefunden»",
         c("setup-sharepoint.ps1") + " wurde nicht ausgeführt, oder die Bibliothek wurde umbenannt."],
        ["403 beim Lesen oder Schreiben der Bibliothek",
         "Website-Freigabe fehlt oder wirkt noch nicht. Script erneut laufen lassen und bis zu einer "
         "Stunde warten."],
        ["403 beim Abruf der Berichte", c("Reports.Read.All") + " fehlt. Script erneut laufen lassen."],
        ["Warnung «pseudonymisiert»", "Berichtseinstellung aus 4.4 noch aktiv."],
        ["Warnung «Lizenzen nicht abrufbar»",
         c("User.Read.All") + " oder " + c("Organization.Read.All") + " fehlt. Optional, die "
         "Speicherwerte stimmen trotzdem."],
        ["«Report war leer»", "Neuer Tenant, die Berichte sind noch nicht erzeugt. 48 Stunden warten."],
        ["«heute nicht fällig»", "Kein Fehler. Das Intervall ist noch nicht erreicht."],
        ["Script: «Anmeldung fehlgeschlagen»",
         "Konto ohne passende Rolle oder Zustimmung abgelehnt. Mit Global Administrator wiederholen."],
    ], [0.38 * W, 0.62 * W], keep=False),
    p("Vorübergehende Störungen bei Microsoft Graph (Fehler 429 oder 5xx) wiederholt das Runbook "
      "selbst bis zu viermal."),
]

build(OUT, story, "SharePoint-Anleitung")
