#Requires -Version 7.2
<#
.SYNOPSIS
    Richtet das Speicher-Dashboard in einem Schritt ein.

.DESCRIPTION
    1. Installiert fehlende PowerShell-Module.
    2. Meldet sich bei Microsoft 365 an (Global Administrator).
    3. Legt die App-Registrierung an (oder verwendet die vorhandene), setzt die
       Graph-Berechtigungen samt Administratorzustimmung und erstellt ein
       Client-Secret (24 Monate).
    4. Schaltet die Pseudonymisierung der Microsoft-365-Berichte ab.
    5. Trägt Tenant-ID, Client-ID und Secret im Dashboard ein. Läuft der Server,
       gehen die Werte über seine API, damit er das Secret unter seinem eigenen
       Konto verschlüsselt (wichtig, wenn er als Dienst unter SYSTEM läuft).
    6. Testet die Verbindung und startet die erste Erfassung.

    Das Script kann gefahrlos erneut laufen. Es verwendet dann die vorhandene
    App, ergänzt fehlende Berechtigungen und erstellt ein neues Secret.

.PARAMETER AppName
    Name der App-Registrierung (Standard: Speicher-Dashboard).

.PARAMETER KeepConcealedNames
    Berichtseinstellung nicht anfassen (Namen bleiben pseudonymisiert).

.PARAMETER DeviceCode
    Anmeldung direkt per Gerätecode statt Browserfenster. Schlägt die
    Browser-Anmeldung fehl, wechselt das Script ohnehin dorthin.

.PARAMETER TenantId
    Tenant fest vorgeben (Tenant-ID oder Domain), etwa wenn das Konto in
    mehreren Tenants ist.

.EXAMPLE
    pwsh ./setup.ps1

.EXAMPLE
    pwsh ./setup.ps1 -DeviceCode -TenantId kunde.onmicrosoft.com
#>
param(
    [string] $AppName = 'Speicher-Dashboard',
    [switch] $KeepConcealedNames,
    [switch] $DeviceCode,
    [string] $TenantId
)

$ErrorActionPreference = 'Stop'
# Die Graph-Module erben $ErrorActionPreference nicht. Ohne das liefen
# Fehler (z. B. fehlende Rechte) still weiter und das Script meldete Erfolg.
$PSDefaultParameterValues['*-Mg*:ErrorAction'] = 'Stop'
$root = $PSScriptRoot

function Write-Step([string] $Text) { Write-Host ''; Write-Host "==> $Text" -ForegroundColor Cyan }
function Write-Ok([string] $Text)   { Write-Host "    [OK] $Text" -ForegroundColor Green }
function Write-Info([string] $Text) { Write-Host "         $Text" }
function Write-Warn([string] $Text) { Write-Host "    [!!] $Text" -ForegroundColor Yellow }

# Neu angelegte Objekte sind in Entra ID nicht sofort überall sichtbar
function Invoke-WithRetry([scriptblock] $Action, [int] $Tries = 6, [int] $DelaySeconds = 5) {
    for ($i = 1; ; $i++) {
        try { return & $Action }
        catch {
            if ($i -ge $Tries) { throw }
            Start-Sleep -Seconds $DelaySeconds
        }
    }
}

# Microsoft-Graph-Anwendungsberechtigungen (App-Rollen, IDs sind global fix)
$graphAppId = '00000003-0000-0000-c000-000000000000'
$roles = [ordered]@{
    'Reports.Read.All'      = '230c1aed-a721-4c5d-9cb4-a90514e508ef'  # Pflicht: Usage-Reports
    'User.Read.All'         = 'df021288-bdef-4463-88db-98f22de89214'  # Lizenzen, freigegebene Postfächer
    'Organization.Read.All' = '498476ce-e0fe-48b0-b801-37ba7e2685c6'  # SKU-Namen
    'Sites.Read.All'        = '332a536c-c7ef-4017-ab91-336970924f0d'  # Website-Namen
}

# ===========================================================================
# 1. Module
# ===========================================================================
Write-Step 'PowerShell-Module'
$modules = @('Microsoft.Graph.Authentication', 'Microsoft.Graph.Applications', 'Microsoft.Graph.Reports', 'Pode')
if ($IsWindows) { $modules += 'PSSQLite' }
foreach ($m in $modules) {
    if (Get-Module -ListAvailable -Name $m) { Write-Ok $m; continue }
    Write-Info "Installiere $m ..."
    Install-Module -Name $m -Scope CurrentUser -Force -AllowClobber
    Write-Ok "$m installiert"
}

# ===========================================================================
# 2. Anmeldung
# ===========================================================================
Write-Step 'Anmeldung bei Microsoft 365 (Konto mit Rolle Global Administrator)'
Import-Module Microsoft.Graph.Applications, Microsoft.Graph.Reports
$connect = @{
    NoWelcome = $true
    Scopes    = 'Application.ReadWrite.All', 'AppRoleAssignment.ReadWrite.All', 'ReportSettings.ReadWrite.All'
}
if ($TenantId) { $connect.TenantId = $TenantId }
if ($DeviceCode) {
    Connect-MgGraph @connect -UseDeviceCode
}
else {
    try {
        Connect-MgGraph @connect
    }
    catch {
        # Die Browser-Anmeldung über WAM scheitert unter Windows oft, etwa in einer
        # Admin-PowerShell unter einem anderen Konto oder per Remotedesktop.
        Write-Info "Browser-Anmeldung fehlgeschlagen: $($_.Exception.Message)"
        Write-Info 'Weiter mit Gerätecode: Code unter https://microsoft.com/devicelogin eingeben.'
        Connect-MgGraph @connect -UseDeviceCode
    }
}
$ctx = Get-MgContext
$tenantId = $ctx.TenantId
Write-Ok "Angemeldet als $($ctx.Account)"
Write-Info "Tenant-ID $tenantId"

# ===========================================================================
# 3. App-Registrierung, Berechtigungen, Secret
# ===========================================================================
Write-Step "App-Registrierung '$AppName'"
$filterName = $AppName -replace "'", "''"
$app = Get-MgApplication -Filter "displayName eq '$filterName'" | Select-Object -First 1
if ($app) {
    Write-Ok 'vorhanden, wird weiterverwendet'
}
else {
    $access = @{
        resourceAppId  = $graphAppId
        resourceAccess = @($roles.Values | ForEach-Object { @{ id = $_; type = 'Role' } })
    }
    $app = New-MgApplication -DisplayName $AppName -SignInAudience 'AzureADMyOrg' -RequiredResourceAccess @($access)
    Write-Ok 'angelegt'
}
Write-Info "Client-ID $($app.AppId)"

$sp = Get-MgServicePrincipal -Filter "appId eq '$($app.AppId)'" | Select-Object -First 1
if (-not $sp) {
    $sp = Invoke-WithRetry { New-MgServicePrincipal -AppId $app.AppId }
}

Write-Step 'Berechtigungen und Administratorzustimmung'
# Direkt als App-Rollen zuweisen: zuverlässiger als der Consent-Knopf im Portal,
# der bestehende Zuweisungen zurücksetzen kann.
$graphSp  = Get-MgServicePrincipal -Filter "appId eq '$graphAppId'"
$assigned = @(Get-MgServicePrincipalAppRoleAssignment -ServicePrincipalId $sp.Id -All |
    Where-Object ResourceId -eq $graphSp.Id | ForEach-Object AppRoleId)
foreach ($name in $roles.Keys) {
    if ($assigned -contains $roles[$name]) { Write-Ok "$name (bereits erteilt)"; continue }
    Invoke-WithRetry {
        New-MgServicePrincipalAppRoleAssignment -ServicePrincipalId $sp.Id `
            -PrincipalId $sp.Id -ResourceId $graphSp.Id -AppRoleId $roles[$name] | Out-Null
    }
    Write-Ok $name
}

Write-Step 'Client-Secret'
$secret = Add-MgApplicationPassword -ApplicationId $app.Id -PasswordCredential @{
    displayName = "Dashboard $(Get-Date -Format 'yyyy-MM-dd')"
    endDateTime = (Get-Date).AddMonths(24)
}
$secretUntil = $secret.EndDateTime.ToString('dd.MM.yyyy')
Write-Ok "erstellt, gültig bis $secretUntil"

# ===========================================================================
# 4. Klarnamen in Berichten
# ===========================================================================
Write-Step 'Berichtseinstellung (Klarnamen statt Pseudonyme)'
if ($KeepConcealedNames) {
    Write-Warn 'übersprungen (-KeepConcealedNames). Das Dashboard zeigt dann nur Pseudonyme.'
}
else {
    $rs = Get-MgAdminReportSetting
    if ($rs.DisplayConcealedNames) {
        Update-MgAdminReportSetting -BodyParameter @{ displayConcealedNames = $false }
        Write-Ok 'Pseudonymisierung abgeschaltet'
        Write-Info 'Wirkt ab dem nächsten Report von Microsoft, meist innert eines Tages.'
    }
    else {
        Write-Ok 'Berichte zeigen bereits Klarnamen'
    }
}

Disconnect-MgGraph | Out-Null

# ===========================================================================
# 5. Werte im Dashboard eintragen
# ===========================================================================
Write-Step 'Dashboard konfigurieren'
Import-Module (Join-Path $root 'src/Settings.psm1') -Force
$port = (Get-AppSettings).port
$base = "http://localhost:$port"

$serverUp = $true
try { $null = Invoke-RestMethod -Uri "$base/api/settings" -TimeoutSec 3 } catch { $serverUp = $false }

try {
    if ($serverUp) {
        $body = @{
            tenantId     = $tenantId
            clientId     = $app.AppId
            clientSecret = $secret.SecretText
            demoMode     = $false
        } | ConvertTo-Json
        $null = Invoke-RestMethod -Method Post -Uri "$base/api/settings" -ContentType 'application/json' -Body $body
        Write-Ok "an den laufenden Server übergeben ($base)"
    }
    else {
        $s = Get-AppSettings
        $s.tenantId = $tenantId
        $s.clientId = $app.AppId
        $s.demoMode = $false
        $prot = Protect-ClientSecret -PlainSecret $secret.SecretText
        $s.clientSecretEnc  = $prot.value
        $s.secretProtection = $prot.protection
        Save-AppSettings -Settings $s
        Write-Ok 'in settings.json gespeichert'
        if ($IsWindows) {
            Write-Warn "Das Secret ist für das Konto '$env:USERNAME' verschlüsselt."
            Write-Info 'Läuft der Server später unter einem anderen Konto (z. B. als Dienst unter SYSTEM),'
            Write-Info 'setup.ps1 einfach nochmals ausführen, während der Server läuft.'
        }
    }
}
catch {
    # Secret ist nur jetzt bekannt: lieber anzeigen als verlieren
    Write-Warn "Eintragen fehlgeschlagen: $($_.Exception.Message)"
    Write-Host ''
    Write-Host '    Bitte von Hand unter Einstellungen eintragen:' -ForegroundColor Yellow
    Write-Host "      Tenant-ID     $tenantId"
    Write-Host "      Client-ID     $($app.AppId)"
    Write-Host "      Client-Secret $($secret.SecretText)"
    exit 1
}

# ===========================================================================
# 6. Verbindung testen und erste Erfassung
# ===========================================================================
if (-not $serverUp) {
    Write-Step 'Fertig'
    Write-Info 'Der Dashboard-Server läuft noch nicht. Starten mit:'
    Write-Info '  pwsh ./start.ps1'
    Write-Info "Danach $base öffnen und «Jetzt erfassen» klicken."
    return
}

Write-Step 'Verbindung testen'
# Ein neues Secret braucht oft bis zu einer Minute, bis Entra ID es annimmt
$connected = $false
for ($i = 1; $i -le 12; $i++) {
    $r = Invoke-RestMethod -Method Post -Uri "$base/api/test" -SkipHttpErrorCheck -StatusCodeVariable code
    if ($code -eq 200) { $connected = $true; break }
    if ($i -eq 1) { Write-Info 'Secret noch nicht aktiv, warte (max. 2 Minuten) ...' }
    Start-Sleep -Seconds 10
}
if (-not $connected) {
    # Entra-Fehler kommen als JSON-Block: nur die AADSTS-Meldung zeigen
    $msg = "$($r.error)" -replace '\\u0027', "'"
    if ($msg -match '(AADSTS\d+:[^.]+\.)') { $msg = $Matches[1] }
    Write-Warn "Verbindung noch nicht möglich: $msg"
    Write-Info "In ein paar Minuten in $base unter Einstellungen «Verbindung testen» klicken."
    return
}
Write-Ok 'Token erhalten'

Write-Step 'Erste Erfassung'
# Neue Berechtigungen kommen erst nach einigen Minuten in den Tokens an.
# Solange Lizenzen oder Website-Namen fehlen, erneut versuchen.
$maxTries = 6
for ($i = 1; $i -le $maxTries; $i++) {
    $c = Invoke-RestMethod -Method Post -Uri "$base/api/collect" -SkipHttpErrorCheck -StatusCodeVariable code -TimeoutSec 600
    $status = (Invoke-RestMethod -Uri "$base/api/data").status
    $complete = $code -eq 200 -and -not $status.licenseWarning -and -not $status.siteWarning
    if ($complete) { break }
    if ($i -lt $maxTries) {
        Write-Info "Berechtigungen noch nicht vollständig aktiv, neuer Versuch in 2 Minuten ($i/$($maxTries - 1)) ..."
        Start-Sleep -Seconds 120
    }
}

if ($code -eq 200) {
    $what = "$($c.users) Benutzer"
    if ($null -ne $c.sites) { $what += " und $($c.sites) Websites" }
    Write-Ok "$what erfasst (Stand $($c.date))"
    if (-not $complete) {
        Write-Warn 'Einzelne Berechtigungen sind noch nicht aktiv (Lizenzen oder Website-Namen fehlen).'
        Write-Info 'In 15 Minuten im Dashboard «Jetzt erfassen» klicken.'
    }
    if ($c.concealed) {
        Write-Info 'Namen sind noch pseudonymisiert. Microsoft liefert Klarnamen meist ab dem Folgetag,'
        Write-Info 'die Wochen-Erfassung am Montag holt sie automatisch.'
    }
}
else {
    Write-Warn "Erfassung fehlgeschlagen: $($c.error)"
    Write-Info "In 15 Minuten im Dashboard «Jetzt erfassen» klicken."
}

Write-Step 'Fertig'
Write-Info "Dashboard: $base"
Write-Info "Secret gültig bis $secretUntil. Danach setup.ps1 erneut ausführen."
