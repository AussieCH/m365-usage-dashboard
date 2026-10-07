# server.ps1 — Einstiegspunkt: Pode-Webserver mit Dashboard, API und Wochen-Schedule.
# Start:  pwsh ./server.ps1        (Port aus settings.json, Standard 8080)
#
# Umgebungsvariablen für den Netzwerkbetrieb (z. B. Docker):
#   DASHBOARD_BIND      Adresse, auf der der Server lauscht (Standard localhost, Docker 0.0.0.0)
#   DASHBOARD_USER      Benutzername für das Login (Standard admin)
#   DASHBOARD_PASSWORD  Passwort; ist es gesetzt, verlangt das Dashboard eine Anmeldung.
#                       Pflicht, sobald DASHBOARD_BIND nicht lokal ist.

$ErrorActionPreference = 'Stop'
Import-Module Pode

$root = $PSScriptRoot
Import-Module (Join-Path $root 'src/Settings.psm1') -Force
$port = (Get-AppSettings).port

$bind = if ($env:DASHBOARD_BIND) { $env:DASHBOARD_BIND } else { 'localhost' }
$isLocal = $bind -in 'localhost', '127.0.0.1', '::1'
if (-not $isLocal -and -not $env:DASHBOARD_PASSWORD) {
    throw "DASHBOARD_BIND ist '$bind', aber DASHBOARD_PASSWORD ist nicht gesetzt. Im Netzwerk startet das Dashboard nur mit Login."
}
if ($env:DASHBOARD_PASSWORD -eq 'bitte-aendern' -or $env:DASHBOARD_SECRET_KEY -like 'bitte-*') {
    throw 'DASHBOARD_PASSWORD und DASHBOARD_SECRET_KEY noch auf den Beispielwerten aus docker-compose.yml. Bitte eigene Werte eintragen.'
}
# Alle Routen ausser /healthz hinter das Login legen, wenn ein Passwort gesetzt ist
$auth = if ($env:DASHBOARD_PASSWORD) { @{ Authentication = 'Login' } } else { @{} }

Start-PodeServer -RootPath $root {
    Add-PodeEndpoint -Address $bind -Port $port -Protocol Http

    if ($env:DASHBOARD_PASSWORD) {
        New-PodeAuthScheme -Basic -Realm 'M365 Speicher-Dashboard' | Add-PodeAuth -Name 'Login' -Sessionless -ScriptBlock {
            param($username, $password)
            $user = if ($env:DASHBOARD_USER) { $env:DASHBOARD_USER } else { 'admin' }
            # Hashes vergleichen, damit die Laufzeit nichts über das Passwort verrät
            $hash = { param($s) [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes([string]$s))) }
            $okUser = (& $hash $username) -ceq (& $hash $user)
            $okPass = (& $hash $password) -ceq (& $hash $env:DASHBOARD_PASSWORD)
            if ($okUser -and $okPass) { return @{ User = @{ Name = $username } } }
            return @{ Message = 'Anmeldung fehlgeschlagen' }
        }
    }

    # Module in allen Pode-Runspaces verfügbar machen
    Import-PodeModule -Path './src/Settings.psm1'
    Import-PodeModule -Path './src/Graph.psm1'
    Import-PodeModule -Path './src/Storage.psm1'
    Import-PodeModule -Path './src/App.psm1'

    Initialize-Database

    # ---------- Statisches Dashboard ----------
    Add-PodeStaticRoute -Path '/' -Source './public' -Defaults @('index.html') @auth

    # ---------- API ----------
    # Ohne Login, für den Docker-Healthcheck
    Add-PodeRoute -Method Get -Path '/healthz' -ScriptBlock {
        Write-PodeTextResponse -Value 'ok'
    }

    Add-PodeRoute -Method Get -Path '/api/data' @auth -ScriptBlock {
        try {
            Write-PodeJsonResponse -Value (Get-DashboardData) -Depth 6
        }
        catch {
            Write-PodeJsonResponse -StatusCode 500 -Value @{ error = "$_" }
        }
    }

    Add-PodeRoute -Method Get -Path '/api/settings' @auth -ScriptBlock {
        $s = Get-AppSettings
        # Secret nie zurückgeben, nur ob eines gesetzt ist
        Write-PodeJsonResponse -Value @{
            tenantId     = $s.tenantId
            clientId     = $s.clientId
            secretSet    = [bool]$s.clientSecretEnc -or [bool]$env:M365_CLIENT_SECRET
            fromEnv      = Get-EnvOverrides
            demoMode     = [bool]$s.demoMode
            language     = [string]$s.language
            port         = $s.port
            scheduleCron = $s.scheduleCron
            theme        = $s.theme
            colors       = $s.colors
        } -Depth 5
    }

    Add-PodeRoute -Method Post -Path '/api/settings' @auth -ScriptBlock {
        try {
            $in = $WebEvent.Data
            $s = Get-AppSettings
            if ($null -ne $in.tenantId) { $s.tenantId = [string]$in.tenantId }
            if ($null -ne $in.clientId) { $s.clientId = [string]$in.clientId }
            if ($null -ne $in.demoMode) { $s.demoMode = [bool]$in.demoMode }
            if ($in.language -in 'de', 'en') { $s.language = [string]$in.language }
            if ($in.theme -in 'dark', 'light') { $s.theme = [string]$in.theme }
            if ($null -ne $in.colors) { $s.colors = ConvertTo-ThemeColors -InputObject $in.colors }
            if ($in.clientSecret) {
                $prot = Protect-ClientSecret -PlainSecret ([string]$in.clientSecret)
                $s.clientSecretEnc  = $prot.value
                $s.secretProtection = $prot.protection
            }
            Save-AppSettings -Settings $s
            Write-PodeJsonResponse -Value @{ ok = $true }
        }
        catch {
            Write-PodeJsonResponse -StatusCode 500 -Value @{ error = "$_" }
        }
    }

    Add-PodeRoute -Method Post -Path '/api/test' @auth -ScriptBlock {
        try {
            $s = Get-AppSettings
            if ($s.demoMode) {
                Write-PodeJsonResponse -Value @{ ok = $true; message = (Get-Text 'demoActive') }
                return
            }
            $secret = Unprotect-ClientSecret -Settings $s
            $null = Get-GraphToken -TenantId $s.tenantId -ClientId $s.clientId -ClientSecret $secret
            Write-PodeJsonResponse -Value @{ ok = $true; message = (Get-Text 'connOk') }
        }
        catch {
            Write-PodeJsonResponse -StatusCode 500 -Value @{ error = "$(Get-Text 'connFail')$_" }
        }
    }

    Add-PodeRoute -Method Post -Path '/api/collect' @auth -ScriptBlock {
        try {
            # Erfassungen serialisieren — parallele Läufe würden sich gegenseitig überschreiben
            $result = Lock-PodeObject -Object $WebEvent.Lockable -Return -ScriptBlock {
                Invoke-UsageCollection
            }
            Write-PodeJsonResponse -Value $result
        }
        catch {
            Write-PodeJsonResponse -StatusCode 500 -Value @{ error = "$_" }
        }
    }

    # ---------- Wöchentliche Erfassung ----------
    $cron = (Get-AppSettings).scheduleCron
    Add-PodeSchedule -Name 'WeeklyCollection' -Cron $cron -ScriptBlock {
        try {
            $r = Lock-PodeObject -Object $Event.Lockable -Return -ScriptBlock {
                Invoke-UsageCollection
            }
            Write-PodeHost -Force "Geplante Erfassung ok: $($r.users) Benutzer, Snapshot $($r.date)"
        }
        catch {
            Write-PodeHost -Force "Geplante Erfassung fehlgeschlagen: $_"
        }
    }

    $shown = if ($isLocal) { 'localhost' } else { $bind }
    $login = if ($env:DASHBOARD_PASSWORD) { ' (mit Login)' } else { '' }
    Write-PodeHost -Force "M365 Usage Dashboard läuft auf http://${shown}:$port$login"
}
