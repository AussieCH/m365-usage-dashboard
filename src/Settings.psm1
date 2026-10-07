# Settings.psm1 — Laden/Speichern der App-Einstellungen inkl. Client-Secret-Schutz.
# Unter Windows wird das Secret per DPAPI (benutzergebunden) verschlüsselt.
# Auf anderen Plattformen mit AES-GCM, wenn DASHBOARD_SECRET_KEY gesetzt ist
# (Docker), sonst nur Base64-kodiert (Entwicklung).
#
# Umgebungsvariablen (alle optional, vor allem für Docker):
#   DASHBOARD_DATA_DIR    Ordner für settings.json und usage.db (sonst ./data bzw. ./settings.json)
#   DASHBOARD_SECRET_KEY  Schlüssel für die AES-Verschlüsselung des Client-Secrets
#   M365_TENANT_ID, M365_CLIENT_ID, M365_CLIENT_SECRET  übersteuern die gespeicherten Werte

$script:SettingsPath = if ($env:DASHBOARD_DATA_DIR) {
    Join-Path $env:DASHBOARD_DATA_DIR 'settings.json'
}
else {
    Join-Path (Split-Path $PSScriptRoot -Parent) 'settings.json'
}

# Server-seitige Meldungen in der eingestellten Sprache
$script:Texts = @{
    de = @{
        demoActive    = 'Demo-Modus aktiv — kein Tenant-Zugriff nötig.'
        connOk        = 'Verbindung erfolgreich — Token erhalten.'
        connFail      = 'Verbindung fehlgeschlagen: '
        notConfigured = 'Tenant nicht konfiguriert. Bitte zuerst Tenant-ID, Client-ID und Client-Secret hinterlegen.'
        emptyReport   = 'Report war leer — keine Benutzerdaten erhalten.'
    }
    en = @{
        demoActive    = 'Demo mode active — no tenant access required.'
        connOk        = 'Connection successful — token received.'
        connFail      = 'Connection failed: '
        notConfigured = 'Tenant not configured. Please enter tenant ID, client ID and client secret first.'
        emptyReport   = 'Report was empty — no user data received.'
    }
}

function Get-Text {
    param([Parameter(Mandatory)][string]$Key)
    $lang = (Get-AppSettings).language
    if ($lang -ne 'en') { $lang = 'de' }
    $script:Texts[$lang][$Key]
}

function Get-AppSettings {
    $defaults = [ordered]@{
        tenantId         = ''
        clientId         = ''
        clientSecretEnc  = ''
        secretProtection = ''      # 'dpapi' | 'plain'
        demoMode         = $false
        language         = 'de'    # 'de' | 'en'
        port             = 8080
        scheduleCron     = '0 6 * * 1'  # montags 06:00
        theme            = 'dark'  # 'dark' | 'light'
        colors           = $null   # eigene Farben je Design, siehe ConvertTo-ThemeColors
    }
    if (Test-Path $script:SettingsPath) {
        $saved = Get-Content $script:SettingsPath -Raw | ConvertFrom-Json
        foreach ($p in $saved.PSObject.Properties) {
            if ($defaults.Contains($p.Name)) { $defaults[$p.Name] = $p.Value }
        }
    }
    if ($env:M365_TENANT_ID) { $defaults.tenantId = $env:M365_TENANT_ID }
    if ($env:M365_CLIENT_ID) { $defaults.clientId = $env:M365_CLIENT_ID }
    if ($defaults.theme -notin 'dark', 'light') { $defaults.theme = 'dark' }
    $defaults.colors = ConvertTo-ThemeColors -InputObject $defaults.colors
    [pscustomobject]$defaults
}

# Erlaubte Farbschlüssel (Frontend bildet sie auf CSS-Variablen ab)
$script:ColorKeys = 'accent', 'mailbox', 'onedrive', 'sharepoint', 'page', 'surface'

function ConvertTo-ThemeColors {
    <# Bereinigt eigene Farben: nur bekannte Schlüssel, nur #rrggbb. Fehlende Werte = Standardfarbe. #>
    param($InputObject)
    $out = [ordered]@{ dark = [ordered]@{}; light = [ordered]@{} }
    if ($null -eq $InputObject) { return $out }
    foreach ($theme in 'dark', 'light') {
        $src = $InputObject.$theme
        if ($null -eq $src) { continue }
        foreach ($key in $script:ColorKeys) {
            $v = [string]$src.$key
            if ($v -match '^#[0-9a-fA-F]{6}$') { $out[$theme][$key] = $v.ToLower() }
        }
    }
    $out
}

function Get-EnvOverrides {
    <# Welche Werte aus Umgebungsvariablen kommen (die Oberfläche sperrt diese Felder). #>
    [pscustomobject]@{
        tenantId     = [bool]$env:M365_TENANT_ID
        clientId     = [bool]$env:M365_CLIENT_ID
        clientSecret = [bool]$env:M365_CLIENT_SECRET
    }
}

function Save-AppSettings {
    param([Parameter(Mandatory)][pscustomobject]$Settings)
    $dir = Split-Path $script:SettingsPath -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $Settings | ConvertTo-Json -Depth 5 | Set-Content $script:SettingsPath -Encoding utf8
    if ($IsWindows) {
        # Datei nur für den ausführenden Benutzer lesbar machen
        icacls $script:SettingsPath /inheritance:r /grant:r "$($env:USERNAME):(F)" | Out-Null
    }
    else {
        chmod 600 $script:SettingsPath
    }
}

function Protect-ClientSecret {
    param([Parameter(Mandatory)][string]$PlainSecret)
    if ($IsWindows) {
        $sec = ConvertTo-SecureString $PlainSecret -AsPlainText -Force
        return @{ value = ($sec | ConvertFrom-SecureString); protection = 'dpapi' }
    }
    $plainBytes = [Text.Encoding]::UTF8.GetBytes($PlainSecret)
    if ($env:DASHBOARD_SECRET_KEY) {
        # Docker: AES-GCM, gespeichert als Base64(Nonce | Tag | Chiffrat)
        $nonce = [byte[]]::new(12)
        [Security.Cryptography.RandomNumberGenerator]::Fill($nonce)
        $tag = [byte[]]::new(16)
        $cipher = [byte[]]::new($plainBytes.Length)
        $aes = [Security.Cryptography.AesGcm]::new((Get-SecretKeyBytes), 16)
        try { $aes.Encrypt($nonce, $plainBytes, $cipher, $tag) } finally { $aes.Dispose() }
        return @{ value = [Convert]::ToBase64String($nonce + $tag + $cipher); protection = 'aes' }
    }
    # Entwicklung auf macOS/Linux: kein DPAPI verfügbar
    return @{ value = [Convert]::ToBase64String($plainBytes); protection = 'plain' }
}

function Get-SecretKeyBytes {
    # Beliebig langer Schlüsseltext, auf 256 Bit abgeleitet
    [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($env:DASHBOARD_SECRET_KEY))
}

function Unprotect-ClientSecret {
    param([Parameter(Mandatory)][pscustomobject]$Settings)
    if ($env:M365_CLIENT_SECRET) { return $env:M365_CLIENT_SECRET }
    if (-not $Settings.clientSecretEnc) { return '' }
    switch ($Settings.secretProtection) {
        'dpapi' {
            $sec = $Settings.clientSecretEnc | ConvertTo-SecureString
            return [System.Net.NetworkCredential]::new('', $sec).Password
        }
        'aes' {
            if (-not $env:DASHBOARD_SECRET_KEY) {
                throw 'Das Client-Secret ist verschlüsselt, aber DASHBOARD_SECRET_KEY ist nicht gesetzt.'
            }
            $blob = [Convert]::FromBase64String($Settings.clientSecretEnc)
            $plain = [byte[]]::new($blob.Length - 28)
            $aes = [Security.Cryptography.AesGcm]::new((Get-SecretKeyBytes), 16)
            try {
                $aes.Decrypt([byte[]]$blob[0..11], [byte[]]$blob[28..($blob.Length - 1)], [byte[]]$blob[12..27], $plain)
            }
            catch {
                throw 'Client-Secret lässt sich nicht entschlüsseln. Wurde DASHBOARD_SECRET_KEY geändert? Dann das Secret in den Einstellungen neu speichern.'
            }
            finally { $aes.Dispose() }
            return [Text.Encoding]::UTF8.GetString($plain)
        }
        'plain' {
            return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Settings.clientSecretEnc))
        }
        default { return '' }
    }
}

Export-ModuleMember -Function Get-AppSettings, Save-AppSettings, Protect-ClientSecret, Unprotect-ClientSecret, Get-Text, ConvertTo-ThemeColors, Get-EnvOverrides
