# ERZEUGT von sharepoint/build-runbook.ps1, nicht von Hand ändern.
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

# ----- eingebettet aus src/Graph.psm1 -----
# Graph.psm1 — Microsoft Graph: Token holen und Usage-Reports (CSV) abrufen.
# Benötigte App-Berechtigungen (Application, mit Admin-Consent):
#   Reports.Read.All                       — Usage-Reports (Pflicht)
#   User.Read.All + Organization.Read.All  — Lizenzen & freigegebene Postfächer (optional)

# Gängige SKU-Teilenummern → lesbare Produktnamen (Rest fällt auf die Teilenummer zurück)
$script:SkuNames = @{
    'O365_BUSINESS_ESSENTIALS' = 'Microsoft 365 Business Basic'
    'O365_BUSINESS_PREMIUM'    = 'Microsoft 365 Business Standard'
    'SPB'                      = 'Microsoft 365 Business Premium'
    'O365_BUSINESS'            = 'Microsoft 365 Apps for Business'
    'OFFICESUBSCRIPTION'       = 'Microsoft 365 Apps for Enterprise'
    'SPE_E3'                   = 'Microsoft 365 E3'
    'SPE_E5'                   = 'Microsoft 365 E5'
    'SPE_F1'                   = 'Microsoft 365 F3'
    'M365_F1'                  = 'Microsoft 365 F1'
    'STANDARDPACK'             = 'Office 365 E1'
    'ENTERPRISEPACK'           = 'Office 365 E3'
    'ENTERPRISEPREMIUM'        = 'Office 365 E5'
    'EXCHANGESTANDARD'         = 'Exchange Online (Plan 1)'
    'EXCHANGEENTERPRISE'       = 'Exchange Online (Plan 2)'
    'EXCHANGEDESKLESS'         = 'Exchange Online Kiosk'
}

# Kostenlose Zusatz-SKUs, die die Lizenz-Aufschlüsselung nur verrauschen würden
$script:IgnoredSkus = @(
    'FLOW_FREE'                # Power Automate Free
    'TEAMS_EXPLORATORY'
    'TEAMS_COMMERCIAL_TRIAL'
    'POWER_BI_STANDARD'        # Power BI (kostenlos)
    'POWERAPPS_VIRAL'
    'CCIBOTS_PRIVPREV_VIRAL'
    'RIGHTSMANAGEMENT_ADHOC'
    'WINDOWS_STORE'
)

function Get-GraphToken {
    param(
        [Parameter(Mandatory)][string]$TenantId,
        [Parameter(Mandatory)][string]$ClientId,
        [Parameter(Mandatory)][string]$ClientSecret
    )
    $body = @{
        grant_type    = 'client_credentials'
        client_id     = $ClientId
        client_secret = $ClientSecret
        scope         = 'https://graph.microsoft.com/.default'
    }
    $resp = Invoke-RestMethod -Method Post `
        -Uri "https://login.microsoftonline.com/$TenantId/oauth2/v2.0/token" `
        -Body $body -ErrorAction Stop
    $resp.access_token
}

function Invoke-GraphRetry {
    <# Führt einen Graph-Aufruf aus und wiederholt ihn bei 429 und 5xx (Graph liefert gelegentlich 502). #>
    param([Parameter(Mandatory)][scriptblock]$Call, [int]$Attempts = 4)
    for ($i = 1; ; $i++) {
        try { return & $Call }
        catch {
            $code = [int]$_.Exception.Response.StatusCode
            if ($i -ge $Attempts -or -not ($code -eq 429 -or $code -ge 500)) { throw }
            Start-Sleep -Seconds (5 * $i)
        }
    }
}

function Get-GraphReportCsv {
    param(
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$ReportName   # z.B. getMailboxUsageDetail
    )
    $uri = "https://graph.microsoft.com/v1.0/reports/$ReportName(period='D7')"
    # Graph antwortet mit 302 auf eine CSV-Download-URL; Invoke-WebRequest folgt automatisch.
    $resp = Invoke-GraphRetry { Invoke-WebRequest -Uri $uri -Headers @{ Authorization = "Bearer $Token" } -ErrorAction Stop }
    $text = [Text.Encoding]::UTF8.GetString($resp.Content)
    # BOM entfernen, dann CSV parsen
    $text.TrimStart([char]0xFEFF) | ConvertFrom-Csv
}

function Get-GraphJsonPaged {
    param(
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$Uri
    )
    $items = @()
    while ($Uri) {
        $r = Invoke-GraphRetry { Invoke-RestMethod -Uri $Uri -Headers @{ Authorization = "Bearer $Token" } -ErrorAction Stop }
        $items += $r.value
        $Uri = $r.'@odata.nextLink'
    }
    $items
}

function Get-UsageSnapshot {
    <#
      Ruft Mailbox- und OneDrive-Report ab und liefert pro Benutzer einen
      zusammengeführten Datensatz plus Metadaten (Report-Datum, Pseudonymisierung).
    #>
    [CmdletBinding(DefaultParameterSetName = 'Secret')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Secret')][string]$TenantId,
        [Parameter(Mandatory, ParameterSetName = 'Secret')][string]$ClientId,
        [Parameter(Mandatory, ParameterSetName = 'Secret')][string]$ClientSecret,
        # Fertiges Token, z. B. von einer Managed Identity (SharePoint-Variante)
        [Parameter(Mandatory, ParameterSetName = 'Token')][string]$Token
    )
    $token = if ($PSCmdlet.ParameterSetName -eq 'Token') { $Token }
             else { Get-GraphToken -TenantId $TenantId -ClientId $ClientId -ClientSecret $ClientSecret }

    $mbx = Get-GraphReportCsv -Token $token -ReportName 'getMailboxUsageDetail'
    $od  = Get-GraphReportCsv -Token $token -ReportName 'getOneDriveUsageAccountDetail'
    $sp  = Get-GraphReportCsv -Token $token -ReportName 'getSharePointSiteUsageDetail'

    $users = @{}
    foreach ($row in $mbx) {
        if ($row.'Is Deleted' -eq 'True') { continue }
        $upn = $row.'User Principal Name'
        if (-not $upn) { continue }
        $users[$upn.ToLowerInvariant()] = [ordered]@{
            upn                = $upn
            displayName        = $row.'Display Name'
            mailboxBytes       = [long]($row.'Storage Used (Byte)' | ForEach-Object { if ($_) { $_ } else { 0 } })
            mailboxQuotaBytes  = [long]($row.'Prohibit Send/Receive Quota (Byte)' | ForEach-Object { if ($_) { $_ } else { 0 } })
            mailboxItems       = [long]($row.'Item Count' | ForEach-Object { if ($_) { $_ } else { 0 } })
            onedriveBytes      = 0L
            onedriveQuotaBytes = 0L
            onedriveFiles      = 0L
            licenses           = ''
            isShared           = 0
            hasMailbox         = $true
        }
    }
    foreach ($row in $od) {
        if ($row.'Is Deleted' -eq 'True') { continue }
        $upn = $row.'Owner Principal Name'
        if (-not $upn) { continue }
        $key = $upn.ToLowerInvariant()
        if (-not $users.Contains($key)) {
            $users[$key] = [ordered]@{
                upn = $upn; displayName = $row.'Owner Display Name'
                mailboxBytes = 0L; mailboxQuotaBytes = 0L; mailboxItems = 0L
                onedriveBytes = 0L; onedriveQuotaBytes = 0L; onedriveFiles = 0L
                licenses = ''; isShared = 0; hasMailbox = $false
            }
        }
        $u = $users[$key]
        $u.onedriveBytes      = [long]($row.'Storage Used (Byte)'      | ForEach-Object { if ($_) { $_ } else { 0 } })
        $u.onedriveQuotaBytes = [long]($row.'Storage Allocated (Byte)' | ForEach-Object { if ($_) { $_ } else { 0 } })
        $u.onedriveFiles      = [long]($row.'File Count'               | ForEach-Object { if ($_) { $_ } else { 0 } })
        if (-not $u.displayName) { $u.displayName = $row.'Owner Display Name' }
    }

    # SharePoint-Sites aufbereiten
    $sites = foreach ($row in $sp) {
        if ($row.'Is Deleted' -eq 'True') { continue }
        if (-not $row.'Site Id') { continue }
        [pscustomobject]@{
            siteId       = $row.'Site Id'
            url          = $row.'Site URL'
            name         = ''
            owner        = $row.'Owner Display Name'
            template     = $row.'Root Web Template'
            lastActivity = $row.'Last Activity Date'
            files        = [long]($row.'File Count'          | ForEach-Object { if ($_) { $_ } else { 0 } })
            activeFiles  = [long]($row.'Active File Count'   | ForEach-Object { if ($_) { $_ } else { 0 } })
            pageViews    = [long]($row.'Page View Count'     | ForEach-Object { if ($_) { $_ } else { 0 } })
            storageBytes = [long]($row.'Storage Used (Byte)' | ForEach-Object { if ($_) { $_ } else { 0 } })
            quotaBytes   = [long]($row.'Storage Allocated (Byte)' | ForEach-Object { if ($_) { $_ } else { 0 } })
        }
    }

    # Website-Namen und -URLs ergänzen (optional — braucht Sites.Read.All).
    # Hintergrund: Der Usage-Report liefert die Site-URL in vielen Tenants nicht mehr.
    $siteWarning = ''
    try {
        $allSites = Get-GraphJsonPaged -Token $token `
            -Uri 'https://graph.microsoft.com/v1.0/sites/getAllSites?$select=id,displayName,webUrl'
        # Site-ID im Report = mittlerer GUID-Teil der zusammengesetzten Graph-Site-ID
        $siteMap = @{}
        foreach ($s in $allSites) {
            $parts = ([string]$s.id).Split(',')
            if ($parts.Count -ge 2) { $siteMap[$parts[1].ToLowerInvariant()] = $s }
        }
        foreach ($site in $sites) {
            $info = $siteMap[$site.siteId.ToLowerInvariant()]
            if ($info) {
                if ($info.displayName) { $site.name = [string]$info.displayName }
                if (-not $site.url -and $info.webUrl) { $site.url = [string]$info.webUrl }
            }
        }
    }
    catch {
        # Sprachneutral speichern — der erklärende Satz kommt übersetzt aus dem Frontend
        $siteWarning = [string]$_.Exception.Message
    }

    # Lizenzen und freigegebene Postfächer ergänzen (optional — braucht
    # User.Read.All + Organization.Read.All; ohne diese Rechte läuft der Rest weiter)
    $licenseWarning = ''
    try {
        $skus = Get-GraphJsonPaged -Token $token -Uri 'https://graph.microsoft.com/v1.0/subscribedSkus'
        $skuMap = @{}
        foreach ($s in $skus) {
            if ($script:IgnoredSkus -contains $s.skuPartNumber) { continue }
            $name = $script:SkuNames[$s.skuPartNumber]
            $skuMap[$s.skuId] = if ($name) { $name } else { $s.skuPartNumber }
        }
        $adUsers = Get-GraphJsonPaged -Token $token `
            -Uri 'https://graph.microsoft.com/v1.0/users?$select=userPrincipalName,accountEnabled,assignedLicenses&$top=999'
        foreach ($au in $adUsers) {
            if (-not $au.userPrincipalName) { continue }
            $key = $au.userPrincipalName.ToLowerInvariant()
            if (-not $users.Contains($key)) { continue }
            $u = $users[$key]
            $lic = @($au.assignedLicenses | ForEach-Object { $skuMap[$_.skuId] } | Where-Object { $_ }) | Sort-Object -Unique
            if ($lic.Count -gt 0) {
                $u.licenses = $lic -join ' + '
            }
            elseif (-not $au.accountEnabled -and $u.hasMailbox) {
                # Kein Lizenz + Konto deaktiviert + Postfach vorhanden = freigegebenes Postfach
                $u.isShared = 1
            }
        }
    }
    catch {
        # Sprachneutral speichern — der erklärende Satz kommt übersetzt aus dem Frontend
        $licenseWarning = [string]$_.Exception.Message
    }

    # Pseudonymisierte Reports erkennen: UPNs sind dann Hashes ohne '@'
    $upns = @($users.Values | ForEach-Object { $_.upn })
    $concealed = $upns.Count -gt 0 -and (@($upns | Where-Object { $_ -notmatch '@' }).Count -gt ($upns.Count / 2))

    $refreshDate = ($mbx | Select-Object -First 1).'Report Refresh Date'
    if (-not $refreshDate) { $refreshDate = (Get-Date).ToString('yyyy-MM-dd') }

    [pscustomobject]@{
        reportDate     = $refreshDate
        concealed      = $concealed
        licenseWarning = $licenseWarning
        siteWarning    = $siteWarning
        users          = @($users.Values | ForEach-Object { [pscustomobject]$_ })
        sites          = @($sites)
    }
}

function Get-DemoSnapshot {
    <# Erzeugt Demodaten (25 Benutzer, reproduzierbar) für Tests ohne Tenant. #>
    param([int]$Seed = 42)
    $rand = [Random]::new($Seed)
    $names = 'Anna Meier','Beat Huber','Carla Steiner','Daniel Frey','Elena Widmer','Fabian Koch',
             'Gina Brunner','Hans Keller','Iris Baumann','Jonas Graf','Karin Suter','Luca Moser',
             'Mara Fischer','Nico Weber','Olivia Gerber','Pascal Roth','Regula Zbinden','Simon Wyss',
             'Tanja Hofer','Urs Schmid','Vera Lang','Walter Egli','Yvonne Marti','Reto Bühler','Sandra Vogel'
    $i = 0
    $users = foreach ($n in $names) {
        $upn = ($n.ToLower() -replace 'ä','ae' -replace 'ö','oe' -replace 'ü','ue' -replace ' ','.') + '@demo.example'
        $lic = if ($i -lt 14) { 'Microsoft 365 Business Standard' }
               elseif ($i -lt 20) { 'Microsoft 365 Business Premium' }
               else { 'Microsoft 365 E3' }
        $i++
        [pscustomobject]@{
            upn = $upn; displayName = $n
            mailboxBytes       = [long]($rand.NextDouble() * 40GB + 200MB)
            mailboxQuotaBytes  = 50GB
            mailboxItems       = [long]($rand.Next(2000, 90000))
            onedriveBytes      = [long]($rand.NextDouble() * 300GB + 1GB)
            onedriveQuotaBytes = 1TB
            onedriveFiles      = [long]($rand.Next(500, 40000))
            licenses           = $lic
            isShared           = 0
        }
    }
    $shared = foreach ($n in 'Info', 'Support', 'Buchhaltung') {
        [pscustomobject]@{
            upn = $n.ToLower() + '@demo.example'; displayName = $n
            mailboxBytes       = [long]($rand.NextDouble() * 15GB + 500MB)
            mailboxQuotaBytes  = 50GB
            mailboxItems       = [long]($rand.Next(5000, 60000))
            onedriveBytes      = 0L
            onedriveQuotaBytes = 0L
            onedriveFiles      = 0L
            licenses           = ''
            isShared           = 1
        }
    }
    $siteDefs = @(
        @{ n = 'Intranet';   t = 'SITEPAGEPUBLISHING#0'; gb = 18;  act = 2 },
        @{ n = 'Projekte';   t = 'GROUP#0';              gb = 260; act = 1 },
        @{ n = 'Vertrieb';   t = 'GROUP#0';              gb = 95;  act = 3 },
        @{ n = 'Marketing';  t = 'GROUP#0';              gb = 140; act = 5 },
        @{ n = 'IT';         t = 'GROUP#0';              gb = 75;  act = 2 },
        @{ n = 'GL';         t = 'GROUP#0';              gb = 22;  act = 8 },
        @{ n = 'Qualitaet';  t = 'GROUP#0';              gb = 48;  act = 12 },
        @{ n = 'Events';     t = 'GROUP#0';              gb = 34;  act = 60 },
        @{ n = 'Archiv';     t = 'STS#3';                gb = 410; act = 210 },
        @{ n = 'Altprojekte'; t = 'STS#3';               gb = 180; act = 130 }
    )
    $sites = foreach ($sd in $siteDefs) {
        [pscustomobject]@{
            siteId       = 'demo-site-' + $sd.n.ToLower()
            url          = 'https://demo.sharepoint.com/sites/' + $sd.n
            name         = $sd.n
            owner        = $names[$rand.Next(0, $names.Count)]
            template     = $sd.t
            lastActivity = (Get-Date).AddDays(-$sd.act).ToString('yyyy-MM-dd')
            files        = [long]($rand.Next(800, 60000))
            activeFiles  = [long]($rand.Next(0, 900))
            pageViews    = [long]($rand.Next(5, 4000))
            storageBytes = [long]($sd.gb * 1GB + $rand.NextDouble() * 5GB)
            quotaBytes   = 25TB
        }
    }
    [pscustomobject]@{
        reportDate     = (Get-Date).ToString('yyyy-MM-dd')
        concealed      = $false
        licenseWarning = ''
        siteWarning    = ''
        users          = @($users) + @($shared)
        sites          = @($sites)
    }
}



# ----- Ende src/Graph.psm1 -----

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
