#Requires -Version 7.2
<#
.SYNOPSIS
    Richtet die SharePoint-Variante ein: Rechte der Managed Identity, Bibliothek, Website-Freigabe.

.DESCRIPTION
    Erledigt die Schritte, die im Azure-Portal nicht per Klick gehen:
    1. Weist der Managed Identity des Automation-Kontos die Graph-Berechtigungen zu
       (Reports.Read.All, User.Read.All, Organization.Read.All, Sites.Read.All, Sites.Selected).
    2. Legt auf der SharePoint-Website die Dokumentbibliothek an (falls nicht vorhanden).
    3. Gibt der Managed Identity Schreibrecht auf genau diese Website (Sites.Selected).
    4. Legt config.json mit Aktualisierungsintervall und Sprache an.

    Anmeldung per Gerätecode direkt über die Microsoft-Schnittstelle: kein Graph-Modul nötig,
    kein Browserfenster, 15 Minuten Zeit für die Eingabe. Läuft unter Windows, macOS und in
    der Azure Cloud Shell. Kann gefahrlos erneut laufen.

.PARAMETER SiteUrl
    URL der SharePoint-Website, auf der das Dashboard erscheinen soll.

.PARAMETER ManagedIdentityObjectId
    Objekt-ID (Prinzipal-ID) der Managed Identity. Steht im Automation-Konto unter
    Kontoeinstellungen > Identität.

.PARAMETER Interval
    daily, weekly (Standard), biweekly oder monthly. Ändert bei erneutem Lauf das Intervall.

.EXAMPLE
    ./setup-sharepoint.ps1 -SiteUrl https://kunde.sharepoint.com/sites/IT -ManagedIdentityObjectId 1234... -Interval weekly
#>
param(
    [Parameter(Mandatory)][string] $SiteUrl,
    [Parameter(Mandatory)][string] $ManagedIdentityObjectId,
    [ValidateSet('daily', 'weekly', 'biweekly', 'monthly')][string] $Interval = 'weekly',
    [ValidateSet('de', 'en')][string] $Language = 'de',
    [string] $Library = 'Speicher-Dashboard',
    [string] $TenantId = 'organizations'
)

$ErrorActionPreference = 'Stop'
$graphAppId = '00000003-0000-0000-c000-000000000000'
# Öffentliche Microsoft-App «Microsoft Graph Command Line Tools», dieselbe wie bei Connect-MgGraph
$cliClientId = '14d82eec-204b-4c2f-b7e8-296a70dab67e'
$roleNames = 'Reports.Read.All', 'User.Read.All', 'Organization.Read.All', 'Sites.Read.All', 'Sites.Selected'

function Write-Step([string] $Text) { Write-Host ''; Write-Host "==> $Text" -ForegroundColor Cyan }
function Write-Ok([string] $Text)   { Write-Host "    [OK] $Text" -ForegroundColor Green }
function Write-Info([string] $Text) { Write-Host "         $Text" }

# ===========================================================================
# Anmeldung per Gerätecode
# ===========================================================================
function Get-DeviceCodeToken {
    $scope = @('Application.Read.All', 'AppRoleAssignment.ReadWrite.All', 'Sites.FullControl.All' |
        ForEach-Object { "https://graph.microsoft.com/$_" }) -join ' '
    $base = "https://login.microsoftonline.com/$TenantId/oauth2/v2.0"
    $dc = Invoke-RestMethod -Method Post -Uri "$base/devicecode" -Body @{ client_id = $cliClientId; scope = $scope }

    Write-Host ''
    Write-Host "    Im Browser (auch am Handy) öffnen:  $($dc.verification_uri)" -ForegroundColor Yellow
    Write-Host "    Code eingeben:                      $($dc.user_code)" -ForegroundColor Yellow
    Write-Info "Mit einem Konto mit Rolle Global Administrator anmelden. Zeit: $([int]($dc.expires_in / 60)) Minuten."
    try { Set-Clipboard -Value $dc.user_code; Write-Info '(Code ist in der Zwischenablage.)' } catch { }

    $deadline = (Get-Date).AddSeconds($dc.expires_in)
    $wait = [int]$dc.interval
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds $wait
        try {
            $t = Invoke-RestMethod -Method Post -Uri "$base/token" -Body @{
                grant_type  = 'urn:ietf:params:oauth:grant-type:device_code'
                client_id   = $cliClientId
                device_code = $dc.device_code
            }
            return $t.access_token
        }
        catch {
            $err = try { ($_.ErrorDetails.Message | ConvertFrom-Json) } catch { $null }
            switch ($err.error) {
                'authorization_pending' { continue }
                'slow_down' { $wait += 5; continue }
                default { throw "Anmeldung fehlgeschlagen: $($err.error_description)" }
            }
        }
    }
    throw 'Der Code ist abgelaufen. Script erneut starten.'
}

function Invoke-Graph {
    param([string]$Method = 'Get', [string]$Path, $Body)
    $p = @{ Method = $Method; Uri = "https://graph.microsoft.com/v1.0$Path"; Headers = @{ Authorization = "Bearer $script:Token" } }
    if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 6); $p.ContentType = 'application/json' }
    Invoke-RestMethod @p
}

Write-Step 'Anmeldung bei Microsoft 365'
$script:Token = Get-DeviceCodeToken
$me = Invoke-Graph -Path '/me?$select=userPrincipalName'
Write-Ok "Angemeldet als $($me.userPrincipalName)"

# ===========================================================================
# 1. Berechtigungen der Managed Identity
# ===========================================================================
Write-Step 'Managed Identity'
$mi = Invoke-Graph -Path "/servicePrincipals/$ManagedIdentityObjectId"
if ($mi.servicePrincipalType -ne 'ManagedIdentity') {
    throw "Objekt $ManagedIdentityObjectId ist keine Managed Identity (Typ $($mi.servicePrincipalType)). Bitte die Objekt-ID unter Automation-Konto > Identität verwenden."
}
Write-Ok "$($mi.displayName) (App-ID $($mi.appId))"

Write-Step 'Graph-Berechtigungen zuweisen'
$graphSp = (Invoke-Graph -Path "/servicePrincipals?`$filter=appId eq '$graphAppId'&`$select=id,appRoles").value[0]
$existing = @((Invoke-Graph -Path "/servicePrincipals/$($mi.id)/appRoleAssignments").value |
    Where-Object { $_.resourceId -eq $graphSp.id } | ForEach-Object { $_.appRoleId })
foreach ($name in $roleNames) {
    $role = $graphSp.appRoles | Where-Object { $_.value -eq $name -and $_.allowedMemberTypes -contains 'Application' }
    if ($existing -contains $role.id) { Write-Ok "$name (vorhanden)"; continue }
    Invoke-Graph -Method Post -Path "/servicePrincipals/$($mi.id)/appRoleAssignments" -Body @{
        principalId = $mi.id; resourceId = $graphSp.id; appRoleId = $role.id
    } | Out-Null
    Write-Ok "$name (zugewiesen)"
}

# ===========================================================================
# 2. Website und Bibliothek
# ===========================================================================
Write-Step 'SharePoint-Website'
$u = [Uri]$SiteUrl
$path = $u.AbsolutePath.TrimEnd('/')
$siteRef = if ($path) { "$($u.Host):$path" } else { $u.Host }
$site = Invoke-Graph -Path "/sites/$siteRef"
Write-Ok "$($site.displayName) ($($site.webUrl))"

$drive = (Invoke-Graph -Path "/sites/$($site.id)/drives?`$select=id,name").value | Where-Object { $_.name -eq $Library }
if ($drive) {
    Write-Ok "Bibliothek «$Library» vorhanden"
}
else {
    Invoke-Graph -Method Post -Path "/sites/$($site.id)/lists" -Body @{
        displayName = $Library
        description = 'Daten des M365 Speicher-Dashboards (vom Azure-Runbook geschrieben)'
        list        = @{ template = 'documentLibrary' }
    } | Out-Null
    $drive = (Invoke-Graph -Path "/sites/$($site.id)/drives?`$select=id,name").value | Where-Object { $_.name -eq $Library }
    Write-Ok "Bibliothek «$Library» angelegt"
}

# ===========================================================================
# 3. Schreibrecht der Managed Identity auf genau diese Website
# ===========================================================================
Write-Step 'Website-Freigabe für die Managed Identity (Sites.Selected)'
$perms = (Invoke-Graph -Path "/sites/$($site.id)/permissions").value
$has = $perms | Where-Object { $_.grantedToIdentitiesV2.application.id -contains $mi.appId -or $_.grantedToIdentities.application.id -contains $mi.appId }
if ($has) {
    Write-Ok "vorhanden ($($has.roles -join ', '))"
}
else {
    Invoke-Graph -Method Post -Path "/sites/$($site.id)/permissions" -Body @{
        roles               = @('write')
        grantedToIdentities = @(@{ application = @{ id = $mi.appId; displayName = $mi.displayName } })
    } | Out-Null
    Write-Ok 'Schreibrecht erteilt'
}

# ===========================================================================
# 4. config.json
# ===========================================================================
Write-Step 'Einstellungen (config.json)'
$cfgUri = "/drives/$($drive.id)/root:/config.json:/content"
$config = [ordered]@{ interval = $Interval; language = $Language }
try {
    $old = Invoke-Graph -Path $cfgUri
    if ($old -is [string]) { $old = $old.TrimStart([char]0xFEFF) | ConvertFrom-Json }
    if (-not $PSBoundParameters.ContainsKey('Interval') -and $old.interval) { $config.interval = $old.interval }
    if (-not $PSBoundParameters.ContainsKey('Language') -and $old.language) { $config.language = $old.language }
}
catch { }
$bytes = [Text.Encoding]::UTF8.GetBytes(($config | ConvertTo-Json -Compress))
Invoke-RestMethod -Method Put -Uri "https://graph.microsoft.com/v1.0$cfgUri" -Headers @{ Authorization = "Bearer $script:Token" } `
    -ContentType 'application/json; charset=utf-8' -Body $bytes | Out-Null
Write-Ok "Intervall $($config.interval), Sprache $($config.language)"

Write-Step 'Fertig. Im Automation-Konto noch eintragen:'
Write-Info "Variable  DashboardSiteUrl = $($site.webUrl)"
if ($Library -ne 'Speicher-Dashboard') { Write-Info "Runbook-Parameter Library = $Library" }
Write-Info 'Neue Berechtigungen der Managed Identity wirken nach einigen Minuten bis zu einer Stunde.'
