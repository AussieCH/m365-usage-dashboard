<#
.SYNOPSIS
    Erfasst den M365-Speicherverbrauch und legt ihn als JSON in einer SharePoint-Bibliothek ab.

.DESCRIPTION
    Runbook für Azure Automation (PowerShell 7.4). Läuft täglich per Zeitplan und
    entscheidet anhand von config.json in der Bibliothek, ob heute erfasst wird:
      daily      jeden Tag
      weekly     wenn die letzte Erfassung mindestens 7 Tage zurückliegt
      biweekly   wenn sie mindestens 14 Tage zurückliegt
      monthly    beim ersten Lauf in einem neuen Kalendermonat
    Scheitert ein Lauf, holt der nächste tägliche Lauf die Erfassung nach.

    Dateien in der Bibliothek:
      config.json                 Intervall und Sprache (vom Setup bzw. vom Webpart geschrieben)
      dashboard.json              Daten für den Webpart, gleiches Format wie /api/data der Serverversion
      snapshots/<datum>.json      vollständiger Stand jeder Erfassung (Archiv)

    Anmeldung: in Azure über die Managed Identity des Automation-Kontos (kein Secret).
    Für Tests am eigenen Rechner per -TenantId/-ClientId/-ClientSecret und -OutputFolder.

    Diese Datei ist die Quelle. Hochgeladen wird die von build-runbook.ps1 erzeugte
    M365-Speicher-Runbook.ps1, die den Graph-Code aus src/Graph.psm1 bereits enthält.

.PARAMETER SiteUrl
    URL der SharePoint-Website, z. B. https://kunde.sharepoint.com/sites/IT.
    Leer: Automation-Variable «DashboardSiteUrl».

.PARAMETER Library
    Name der Dokumentbibliothek (Standard Speicher-Dashboard).

.PARAMETER Force
    Unabhängig vom Intervall sofort erfassen.
#>
param(
    [string] $SiteUrl,
    [string] $Library = 'Speicher-Dashboard',
    [switch] $Force,
    # Nur für lokale Tests
    [string] $TenantId,
    [string] $ClientId,
    [string] $ClientSecret,
    [string] $OutputFolder,
    [string] $Today
)

$ErrorActionPreference = 'Stop'

# @@GRAPH@@ build-runbook.ps1 ersetzt diese Zeile durch den Inhalt von src/Graph.psm1
if (-not (Get-Command Get-UsageSnapshot -ErrorAction SilentlyContinue)) {
    Import-Module (Join-Path $PSScriptRoot '../../src/Graph.psm1') -Force
}

$Intervals = 'daily', 'weekly', 'biweekly', 'monthly'

# ---------------------------------------------------------------------------
# Anmeldung
# ---------------------------------------------------------------------------
function Get-RunbookToken {
    if ($ClientSecret) {
        return Get-GraphToken -TenantId $TenantId -ClientId $ClientId -ClientSecret $ClientSecret
    }
    if (-not $env:IDENTITY_ENDPOINT) {
        throw 'Keine Managed Identity gefunden. Im Automation-Konto unter «Identität» die systemseitig zugewiesene Identität einschalten.'
    }
    $uri = "$($env:IDENTITY_ENDPOINT)?resource=https://graph.microsoft.com/&api-version=2019-08-01"
    $r = Invoke-RestMethod -Uri $uri -Headers @{ 'X-IDENTITY-HEADER' = $env:IDENTITY_HEADER; Metadata = 'True' }
    $r.access_token
}

# ---------------------------------------------------------------------------
# Ablage: SharePoint-Bibliothek oder lokaler Ordner (Test)
# ---------------------------------------------------------------------------
function Resolve-Drive {
    param([string]$Token)
    $u = [Uri]$SiteUrl
    $path = $u.AbsolutePath.TrimEnd('/')
    $siteRef = if ($path) { "$($u.Host):$path" } else { $u.Host }
    $h = @{ Authorization = "Bearer $Token" }
    $site = Invoke-GraphRetry { Invoke-RestMethod -Uri "https://graph.microsoft.com/v1.0/sites/$siteRef" -Headers $h }
    $drives = Invoke-GraphRetry { Invoke-RestMethod -Uri "https://graph.microsoft.com/v1.0/sites/$($site.id)/drives?`$select=id,name" -Headers $h }
    $drive = $drives.value | Where-Object { $_.name -eq $Library } | Select-Object -First 1
    if (-not $drive) {
        throw "Bibliothek «$Library» auf $SiteUrl nicht gefunden. Wurde setup-sharepoint.ps1 ausgeführt?"
    }
    $drive.id
}

function Read-StoreJson {
    param([string]$Name)
    if ($OutputFolder) {
        $p = Join-Path $OutputFolder $Name
        if (Test-Path $p) { return Get-Content $p -Raw -Encoding utf8 | ConvertFrom-Json }
        return $null
    }
    $uri = "https://graph.microsoft.com/v1.0/drives/$script:DriveId/root:/$($Name):/content"
    try {
        $resp = Invoke-GraphRetry { Invoke-WebRequest -Uri $uri -Headers @{ Authorization = "Bearer $script:Token" } }
    }
    catch {
        if ($_.Exception.Response.StatusCode.value__ -eq 404) { return $null }
        throw
    }
    [Text.Encoding]::UTF8.GetString($resp.Content).TrimStart([char]0xFEFF) | ConvertFrom-Json
}

function Write-StoreJson {
    param([string]$Name, $Value)
    $json = $Value | ConvertTo-Json -Depth 8 -Compress
    if ($OutputFolder) {
        $p = Join-Path $OutputFolder $Name
        $dir = Split-Path $p -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
        Set-Content -Path $p -Value $json -Encoding utf8NoBOM
        return
    }
    $uri = "https://graph.microsoft.com/v1.0/drives/$script:DriveId/root:/$($Name):/content"
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    Invoke-GraphRetry {
        Invoke-RestMethod -Method Put -Uri $uri -Headers @{ Authorization = "Bearer $script:Token" } `
            -ContentType 'application/json; charset=utf-8' -Body $bytes
    } | Out-Null
}

# ---------------------------------------------------------------------------
# Fälligkeit
# ---------------------------------------------------------------------------
function Get-LocalToday {
    if ($Today) { return [datetime]::ParseExact($Today, 'yyyy-MM-dd', $null) }
    # Datum in Schweizer Zeit, damit «heute» nicht vom UTC-Datum der Sandbox abhängt
    $tz = try { [TimeZoneInfo]::FindSystemTimeZoneById('Europe/Zurich') }
          catch { [TimeZoneInfo]::FindSystemTimeZoneById('W. Europe Standard Time') }
    [TimeZoneInfo]::ConvertTimeFromUtc([datetime]::UtcNow, $tz).Date
}

function Test-CollectionDue {
    param([string]$Interval, [string]$LastDate, [datetime]$TodayDate)
    if (-not $LastDate) { return $true }
    $last = [datetime]::ParseExact($LastDate, 'yyyy-MM-dd', $null)
    $days = ($TodayDate - $last).Days
    switch ($Interval) {
        'daily'    { return $days -ge 1 }
        'weekly'   { return $days -ge 7 }
        'biweekly' { return $days -ge 14 }
        'monthly'  { return ($TodayDate.Year * 12 + $TodayDate.Month) -gt ($last.Year * 12 + $last.Month) }
    }
    $days -ge 7
}

# ---------------------------------------------------------------------------
# Aufbereitung im Format der Serverversion (/api/data)
# ---------------------------------------------------------------------------
function ConvertTo-UserRow {
    param($U, [string]$Date)
    [ordered]@{
        snapshot_date        = $Date
        upn                  = $U.upn
        display_name         = $U.displayName
        mailbox_bytes        = [long]$U.mailboxBytes
        mailbox_quota_bytes  = [long]$U.mailboxQuotaBytes
        mailbox_items        = [long]$U.mailboxItems
        onedrive_bytes       = [long]$U.onedriveBytes
        onedrive_quota_bytes = [long]$U.onedriveQuotaBytes
        onedrive_files       = [long]$U.onedriveFiles
        licenses             = [string]$U.licenses
        is_shared            = [int]$U.isShared
    }
}

function ConvertTo-SiteRow {
    param($S, [string]$Date)
    [ordered]@{
        snapshot_date = $Date
        site_id       = $S.siteId
        url           = [string]$S.url
        name          = [string]$S.name
        owner         = [string]$S.owner
        template      = [string]$S.template
        last_activity = [string]$S.lastActivity
        files         = [long]$S.files
        active_files  = [long]$S.activeFiles
        page_views    = [long]$S.pageViews
        storage_bytes = [long]$S.storageBytes
        quota_bytes   = [long]$S.quotaBytes
    }
}

function Merge-History {
    <# Ersetzt den Eintrag des Datums oder hängt ihn an, sortiert nach Datum. #>
    param($Existing, $Entry)
    $list = @($Existing | Where-Object { $_ -and $_.snapshot_date -ne $Entry.snapshot_date })
    @($list + [pscustomobject]$Entry | Sort-Object snapshot_date)
}

# ---------------------------------------------------------------------------
# Ablauf
# ---------------------------------------------------------------------------
if (-not $SiteUrl -and -not $OutputFolder) {
    if (Get-Command Get-AutomationVariable -ErrorAction SilentlyContinue) {
        $SiteUrl = Get-AutomationVariable -Name 'DashboardSiteUrl'
    }
    if (-not $SiteUrl) { throw 'SiteUrl fehlt: als Parameter oder als Automation-Variable «DashboardSiteUrl» angeben.' }
}

$script:Token = Get-RunbookToken
if (-not $OutputFolder) { $script:DriveId = Resolve-Drive -Token $script:Token }

$config = Read-StoreJson -Name 'config.json'
$interval = if ($config.interval -in $Intervals) { [string]$config.interval } else { 'weekly' }
$language = if ($config.language -eq 'en') { 'en' } else { 'de' }
$previous = Read-StoreJson -Name 'dashboard.json'
$todayDate = Get-LocalToday
$lastRun = [string]$previous.status.lastRunDate

if (-not $Force -and -not (Test-CollectionDue -Interval $interval -LastDate $lastRun -TodayDate $todayDate)) {
    Write-Output "Intervall $interval, letzte Erfassung ${lastRun}: heute nicht fällig."
    return
}

Write-Output "Erfasse (Intervall $interval) ..."
$snap = Get-UsageSnapshot -Token $script:Token
if ($snap.users.Count -eq 0) { throw 'Report war leer, keine Benutzerdaten erhalten.' }

# Fehlen Site-Namen (z. B. ohne Sites.Read.All), die bekannten Namen der letzten Erfassung übernehmen
if ($snap.siteWarning -and $previous.sites) {
    $prev = @{}
    foreach ($p in $previous.sites) { $prev[[string]$p.site_id] = $p }
    foreach ($s in $snap.sites) {
        $old = $prev[[string]$s.siteId]
        if ($old) {
            if (-not $s.name -and $old.name) { $s.name = [string]$old.name }
            if (-not $s.url -and $old.url) { $s.url = [string]$old.url }
        }
    }
}

$date = [string]$snap.reportDate
$users = @($snap.users | ForEach-Object { [pscustomobject](ConvertTo-UserRow -U $_ -Date $date) } | Sort-Object upn)
$sites = @($snap.sites | ForEach-Object { [pscustomobject](ConvertTo-SiteRow -S $_ -Date $date) } | Sort-Object url)

$history = Merge-History -Existing $previous.history -Entry ([ordered]@{
        snapshot_date  = $date
        user_count     = $users.Count
        mailbox_total  = [long](($users | Measure-Object mailbox_bytes -Sum).Sum)
        onedrive_total = [long](($users | Measure-Object onedrive_bytes -Sum).Sum)
    })
$siteHistory = Merge-History -Existing $previous.siteHistory -Entry ([ordered]@{
        snapshot_date = $date
        site_count    = $sites.Count
        storage_total = [long](($sites | Measure-Object storage_bytes -Sum).Sum)
    })

$now = (Get-Date).ToUniversalTime().ToString('o')
$dashboard = [ordered]@{
    status      = [ordered]@{
        configured     = $true
        demoMode       = $false
        lastCollection = $now
        lastRunDate    = $todayDate.ToString('yyyy-MM-dd')
        snapshotDate   = ($history | Select-Object -Last 1).snapshot_date
        interval       = $interval
        concealed      = [bool]$snap.concealed
        language       = $language
        theme          = 'dark'
        colors         = [ordered]@{ dark = @{}; light = @{} }
        licenseWarning = [string]$snap.licenseWarning
        siteWarning    = [string]$snap.siteWarning
    }
    history     = $history
    users       = $users
    siteHistory = $siteHistory
    sites       = $sites
}

Write-StoreJson -Name "snapshots/$date.json" -Value ([ordered]@{
        reportDate = $date; collected = $now; concealed = [bool]$snap.concealed
        users = $users; sites = $sites
    })
Write-StoreJson -Name 'dashboard.json' -Value $dashboard

Write-Output "Fertig: $($users.Count) Benutzer, $($sites.Count) Websites, Report-Datum $date."
if ($snap.concealed) { Write-Warning 'Die Berichte sind pseudonymisiert. Im M365 Admin Center unter Einstellungen > Organisationseinstellungen > Berichte abschalten.' }
if ($snap.licenseWarning) { Write-Warning "Lizenzen nicht abrufbar: $($snap.licenseWarning)" }
if ($snap.siteWarning) { Write-Warning "Website-Namen nicht abrufbar: $($snap.siteWarning)" }
