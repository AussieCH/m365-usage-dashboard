# M365 Speicher-Dashboard in SharePoint

Anleitung für die Einrichtung in Azure und SharePoint, ohne eigenen Server.

> **Stand:** Die Datenerfassung (Azure-Runbook) und das Einrichtungsscript sind fertig und getestet.
> Das SharePoint-Webpart, das die Daten anzeigt, ist in Arbeit. Bis dahin liegen die Daten als
> `dashboard.json` in der Bibliothek und lassen sich prüfen.

## 1. Überblick

```
Azure Automation (Runbook, täglich 06:00)
   │  meldet sich mit seiner Managed Identity an, kein Secret
   │  prüft das Intervall in config.json, holt bei Fälligkeit die Daten
   ▼
Microsoft Graph (Usage-Reports, Lizenzen, Websites)
   │
   ▼
SharePoint-Website, Bibliothek «Speicher-Dashboard»
   ├─ config.json        Intervall und Sprache
   ├─ dashboard.json     aktuelle Daten und Verlauf für das Webpart
   └─ snapshots/         vollständiger Stand jeder Erfassung
   ▲
   │  liest die Dateien mit den Rechten des Betrachters
SharePoint-Webpart auf einer Seite der Website
```

Was das für den Betrieb bedeutet:

* **Kein Server, kein Secret.** Es läuft nichts beim Kunden vor Ort, und es gibt kein Client-Secret, das nach 24 Monaten abläuft.
* **Wer die Zahlen sieht, regeln die Berechtigungen der SharePoint-Website.** Wer die Website lesen darf, sieht das Dashboard.
* **Minimale Rechte.** Die Managed Identity darf Berichte lesen, aber nur auf diese eine Website schreiben.

### Aktualisierung

Das Runbook läuft jeden Tag und entscheidet selbst, ob erfasst wird:

| Einstellung | Erfasst wird |
|---|---|
| `daily` (täglich) | jeden Tag |
| `weekly` (wöchentlich, Standard) | wenn die letzte Erfassung mindestens 7 Tage her ist |
| `biweekly` (zweiwöchentlich) | wenn sie mindestens 14 Tage her ist |
| `monthly` (monatlich) | beim ersten Lauf in einem neuen Kalendermonat |

Scheitert ein Lauf, holt der Lauf am nächsten Tag die Erfassung automatisch nach.

Hinweis zur Aktualität: Microsoft erzeugt die Berichte mit 24 bis 48 Stunden Verzögerung. Auch bei täglicher Erfassung zeigen die Zahlen immer den Stand von vorgestern.

## 2. Lizenzen und Kosten

| Was | Nötig | Bemerkung |
|---|---|---|
| **Microsoft 365** | jeder Plan mit SharePoint Online | Business Basic, Standard, Premium, E3, E5 usw. Die Usage-Reports sind in allen Plänen enthalten. |
| **Lizenz für Betrachter** | SharePoint-Lizenz | Wer das Dashboard ansehen soll, braucht Zugriff auf die Website. Eine Zusatzlizenz ist nicht nötig. |
| **Azure-Abonnement** | ja | Ein bestehendes Abo des Kunden genügt. Sonst ein «Nutzungsbasierte Bezahlung»-Abo (Kreditkarte) oder über den CSP-Partner. |
| **Microsoft Entra ID** | Free genügt | Managed Identities gibt es in allen Entra-Stufen. P1 oder P2 ist nicht nötig. |
| **Power BI, Power Automate Premium** | nein | wird nicht verwendet |

**Laufende Kosten:** Azure Automation enthält pro Abo und Monat 500 Minuten Laufzeit gratis. Ein Lauf dauert ein bis zwei Minuten, an Tagen ohne Erfassung wenige Sekunden. Auch bei täglicher Erfassung bleibt man weit unter der Gratisgrenze. Die Dateien in SharePoint belegen pro Erfassung einige 100 KB.

## 3. Benötigte Rollen

| Schritt | Rolle |
|---|---|
| Automation-Konto erstellen | im Azure-Abo **Mitwirkender** (Contributor) oder **Besitzer** auf der Ressourcengruppe |
| `setup-sharepoint.ps1` ausführen | **Globaler Administrator** (alternativ Administrator für privilegierte Rollen plus SharePoint-Administrator) |
| Berichtseinstellung ändern | Globaler Administrator |
| Webpart im App-Katalog freigeben | **SharePoint-Administrator** |
| Webpart auf die Seite setzen | Besitzer der SharePoint-Website |

Wird die Rolle per PIM vergeben, vorher unter Entra > Privileged Identity Management > Meine Rollen aktivieren.

## 4. Einrichtung

### 4.1 SharePoint-Website festlegen

Das Dashboard enthält Speicherdaten pro Person. Es gehört deshalb auf eine Website, die nur berechtigte Personen sehen, zum Beispiel die IT- oder GL-Website.

Soll es eine neue Website sein: SharePoint Admin Center > Websites > Aktive Websites > Erstellen > **Teamwebsite** (ohne Microsoft 365-Gruppe reicht), Name z. B. «Speicher-Dashboard». Die URL notieren, etwa `https://kunde.sharepoint.com/sites/Speicher-Dashboard`.

### 4.2 Automation-Konto erstellen

1. <https://portal.azure.com> öffnen und **Automation-Konten** suchen.
2. **Erstellen** klicken.
3. Reiter **Grundlagen**:
   * Abonnement wählen.
   * Ressourcengruppe: **Neu erstellen**, z. B. `rg-m365-dashboard`.
   * Name: z. B. `aa-m365-speicher`.
   * Region: **Switzerland North**, damit die Verarbeitung in der Schweiz läuft.
4. Reiter **Erweitert**: **Systemseitig zugewiesen** muss angehakt sein (Standard).
5. Reiter **Netzwerk**: Öffentlicher Zugriff (Standard) lassen.
6. **Überprüfen + erstellen**, dann **Erstellen**. Nach etwa einer Minute ist das Konto bereit.
7. Im neuen Konto: **Kontoeinstellungen > Identität**, Reiter **Systemseitig zugewiesen**. Status muss **Ein** sein. Die **Objekt-ID (Prinzipal)** kopieren.

### 4.3 Berechtigungen, Bibliothek und Freigabe einrichten

Die Rechte einer Managed Identity lassen sich im Portal nicht per Klick vergeben. Das übernimmt das Script `setup-sharepoint.ps1`. Es braucht kein PowerShell-Modul und meldet sich per Gerätecode an, mit 15 Minuten Zeit für die Eingabe.

**Variante A: Azure Cloud Shell (empfohlen, nichts zu installieren)**

1. Im Azure-Portal oben auf das Cloud-Shell-Symbol `>_` klicken und **PowerShell** wählen. Beim ersten Mal «Kein Speicherkonto erforderlich» wählen.
2. **Dateien verwalten > Hochladen** und `setup-sharepoint.ps1` hochladen.
3. Ausführen, mit eigener Website-URL und der Objekt-ID aus 4.2:

```powershell
./setup-sharepoint.ps1 -SiteUrl https://kunde.sharepoint.com/sites/Speicher-Dashboard -ManagedIdentityObjectId <Objekt-ID> -Interval weekly
```

**Variante B: lokal** in PowerShell 7 unter Windows oder macOS mit demselben Befehl. Unter Windows bei einer Sicherheitswarnung zuerst `Unblock-File ./setup-sharepoint.ps1` ausführen.

Das Script zeigt einen Code an. <https://login.microsoft.com/device> öffnen (auch am Handy), Code eingeben und mit dem Global Administrator anmelden. Erscheint eine Zustimmungsseite, den Haken bei **Im Namen Ihrer Organisation zustimmen** setzen und **Akzeptieren**.

Was das Script erledigt:

1. Weist der Managed Identity die Graph-Anwendungsberechtigungen zu:

   | Berechtigung | Wofür |
   |---|---|
   | `Reports.Read.All` | Speicher-Berichte (Pflicht) |
   | `User.Read.All` | Lizenzen pro Person, freigegebene Postfächer |
   | `Organization.Read.All` | Namen der Lizenzen |
   | `Sites.Read.All` | Namen der SharePoint-Websites |
   | `Sites.Selected` | Schreiben, aber nur auf die freigegebene Website |

2. Legt auf der Website die Bibliothek **Speicher-Dashboard** an.
3. Gibt der Managed Identity Schreibrecht auf genau diese Website.
4. Legt `config.json` mit Intervall und Sprache an.

Das Script kann gefahrlos erneut laufen, etwa um das Intervall zu ändern (siehe 5.1).

### 4.4 Klarnamen in den Berichten einschalten

Viele Tenants pseudonymisieren die Berichte. Dann stehen statt Namen nur Kennungen im Dashboard.

<https://admin.microsoft.com/#/Settings/Services/:/Settings/L1/Reports> öffnen, den Haken bei **Benutzer-, Gruppen- und Websitenamen in allen Berichten verbergen** entfernen und speichern. Die Klarnamen erscheinen nach 24 bis 48 Stunden.

### 4.5 Runbook importieren

1. Im Automation-Konto: **Prozessautomatisierung > Runbooks > Runbook importieren**.
2. Datei: `M365-Speicher-Runbook.ps1` aus diesem Ordner.
3. Name: `M365-Speicher-Erfassung`. Typ: **PowerShell**. Laufzeitversion: **7.4** (oder neuer).
4. **Importieren**. Danach im Runbook **Bearbeiten > Veröffentlichen** und bestätigen.

Wichtig: Hochgeladen wird `M365-Speicher-Runbook.ps1`, nicht `runbook/Collect-M365Usage.ps1`. Nur die erste Datei enthält allen nötigen Code.

### 4.6 Variable für die Website anlegen

1. Im Automation-Konto: **Freigegebene Ressourcen > Variablen > Variable hinzufügen**.
2. Name: `DashboardSiteUrl`, Typ: **Zeichenfolge**, Wert: die URL der Website aus 4.1, Verschlüsselt: **Nein**.
3. **Erstellen**.

### 4.7 Testlauf

1. Runbook `M365-Speicher-Erfassung` öffnen und **Starten** klicken.
2. Parameter **FORCE** auf **True** setzen, alle anderen leer lassen, **OK**.
3. Nach ein bis zwei Minuten unter **Ausgabe** prüfen. Erwartet wird:
   `Fertig: 25 Benutzer, 12 Websites, Report-Datum 2026-12-09.`
4. In der Bibliothek «Speicher-Dashboard» liegen jetzt `dashboard.json` und der Ordner `snapshots`.

Kommt ein Fehler 403: Neue Rechte einer Managed Identity brauchen manchmal bis zu einer Stunde. Später erneut versuchen. Siehe auch Kapitel 7.

### 4.8 Zeitplan anlegen

1. Im Runbook: **Ressourcen > Zeitpläne > Zeitplan hinzufügen**.
2. **Zeitplan mit Runbook verknüpfen > Neuen Zeitplan hinzufügen**:
   * Name: `täglich 06:00`
   * Startet: morgen, 06:00
   * Zeitzone: **Schweiz** (bzw. «(UTC+01:00) Amsterdam, Berlin, Bern …»)
   * Wiederholung: **Wiederkehrend**, alle **1 Tag**, kein Ablauf
3. **Erstellen**. Unter **Parameter und Ausführungseinstellungen** nichts ändern (FORCE bleibt False).
4. **OK**.

Der Zeitplan ist immer täglich, auch bei wöchentlicher oder monatlicher Erfassung. Ob tatsächlich erfasst wird, entscheidet das Runbook anhand von `config.json`.

### 4.9 Webpart einbinden (sobald verfügbar)

1. SharePoint Admin Center > **Weitere Features > Apps > Öffnen**. Beim ersten Aufruf wird der App-Katalog automatisch angelegt.
2. **Hochladen** und die Datei `m365-speicher-dashboard.sppkg` wählen.
3. **Diese App für alle Websites verfügbar machen** anhaken und **Bereitstellen**.
4. Auf der Website aus 4.1 eine Seite öffnen, **Bearbeiten**, **+** und Webpart **Speicher-Dashboard** einfügen. **Erneut veröffentlichen**.

Das Webpart braucht keine eigenen API-Berechtigungen. Es liest nur die Dateien der Bibliothek, mit den Rechten der Person, die die Seite ansieht.

## 5. Betrieb

### 5.1 Intervall ändern

Eine der folgenden Möglichkeiten:

* `setup-sharepoint.ps1` erneut ausführen, mit `-Interval daily`, `weekly`, `biweekly` oder `monthly`.
* Im Webpart unter den Einstellungen (sobald verfügbar, nur für Website-Besitzer).
* Von Hand: eine Datei `config.json` mit diesem Inhalt in die Bibliothek hochladen und die bestehende ersetzen:

```json
{"interval":"monthly","language":"de"}
```

Die Änderung gilt ab dem nächsten täglichen Lauf.

### 5.2 Sofort erfassen

Runbook öffnen, **Starten**, Parameter **FORCE = True**.

### 5.3 Überwachung

Im Runbook unter **Aufträge** stehen alle Läufe mit Status und Ausgabe, 30 Tage lang. Wer bei Fehlern eine E-Mail möchte: Automation-Konto > **Überwachung > Warnungen > Warnungsregel erstellen**, Signal «Gesamtzahl der Aufträge», gefiltert auf Status «Fehlgeschlagen».

### 5.4 Runbook aktualisieren

Bei einer neuen Version: im Runbook **Bearbeiten**, Inhalt durch die neue `M365-Speicher-Runbook.ps1` ersetzen, **Veröffentlichen**. Zeitplan, Variable und Daten bleiben erhalten.

## 6. Sicherheit und Datenschutz

* **Keine Zugangsdaten gespeichert.** Die Managed Identity ist an das Automation-Konto gebunden und kann ausserhalb davon nicht verwendet werden.
* **Lesen tenantweit, schreiben nur auf einer Website.** Durch `Sites.Selected` kann die Identität keine anderen Websites verändern.
* **Personenbezogene Daten.** Die Dateien enthalten Namen, Anmeldenamen und Speicherwerte pro Person. Die Website entsprechend einschränken und im Verarbeitungsverzeichnis aufführen.
* **Datenstandort.** Automation-Konto in Switzerland North, die Dateien liegen im SharePoint des Kunden.
* **Optional weniger Rechte:** Ohne `User.Read.All` und `Organization.Read.All` fehlen die Lizenzangaben, ohne `Sites.Read.All` die Namen der Websites. Die Speicherwerte funktionieren trotzdem.

## 7. Fehlerbehebung

| Meldung im Runbook | Ursache und Lösung |
|---|---|
| «Keine Managed Identity gefunden» | Automation-Konto > Identität > Systemseitig zugewiesen auf **Ein** stellen. |
| «SiteUrl fehlt» | Variable `DashboardSiteUrl` fehlt oder ist falsch geschrieben (4.6). |
| «Bibliothek … nicht gefunden» | `setup-sharepoint.ps1` wurde nicht ausgeführt, oder die Bibliothek wurde umbenannt. |
| 403 beim Lesen oder Schreiben der Bibliothek | Website-Freigabe fehlt oder wirkt noch nicht. Script erneut laufen lassen und bis zu einer Stunde warten. |
| 403 beim Abruf der Berichte | `Reports.Read.All` fehlt. Script erneut laufen lassen. |
| Warnung «pseudonymisiert» | Berichtseinstellung aus 4.4 noch aktiv. |
| Warnung «Lizenzen nicht abrufbar» | `User.Read.All` oder `Organization.Read.All` fehlt. Optional, die Speicherwerte stimmen trotzdem. |
| «Report war leer» | Neuer Tenant, die Berichte sind noch nicht erzeugt. 48 Stunden warten. |
| Meldung «heute nicht fällig» | Kein Fehler. Das Intervall ist noch nicht erreicht. |
| Script: «Anmeldung fehlgeschlagen» | Konto ohne passende Rolle oder Zustimmung abgelehnt. Mit Global Administrator wiederholen. |

Vorübergehende Störungen bei Microsoft Graph (Fehler 429 oder 5xx) wiederholt das Runbook selbst bis zu viermal.
