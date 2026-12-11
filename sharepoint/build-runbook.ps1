# build-runbook.ps1 — erzeugt M365-Speicher-Runbook.ps1 zum Hochladen in Azure Automation.
# Das Runbook muss eine einzelne Datei sein, deshalb wird src/Graph.psm1 an der
# Markierung @@GRAPH@@ eingesetzt. Nach jeder Änderung an Graph.psm1 oder am Runbook ausführen.

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$source = Get-Content (Join-Path $PSScriptRoot 'runbook/Collect-M365Usage.ps1') -Raw
$graph = Get-Content (Join-Path $root 'src/Graph.psm1') -Raw
$graph = $graph -replace '(?m)^Export-ModuleMember.*$', ''

$pattern = '(?ms)^# @@GRAPH@@.*?^}\r?\n'
if ($source -notmatch $pattern) { throw 'Markierung @@GRAPH@@ im Runbook nicht gefunden.' }
$inlined = "# ----- eingebettet aus src/Graph.psm1 -----`n$graph`n# ----- Ende src/Graph.psm1 -----`n"
$out = [regex]::new($pattern).Replace($source, { $inlined }, 1)
$out = "# ERZEUGT von sharepoint/build-runbook.ps1, nicht von Hand ändern.`n" + $out

$target = Join-Path $PSScriptRoot 'M365-Speicher-Runbook.ps1'
Set-Content -Path $target -Value $out -Encoding utf8BOM -NoNewline
Write-Host "geschrieben: $target"
