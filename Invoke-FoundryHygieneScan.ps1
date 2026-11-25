#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $SubscriptionId,
    [string] $OutputPath = './reports'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'HygieneCommon.ps1')

$armScope = 'https://management.azure.com/'
$connScript = Join-Path $PSScriptRoot 'Get-FoundryConnectionInventory.ps1'
$searchScript = Join-Path $PSScriptRoot 'Get-SearchKnowledgeLeftovers.ps1'

$scanDir = Join-Path $OutputPath ("scan-{0}" -f [datetime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'))
[void](New-Item -ItemType Directory -Path $scanDir -Force)

$cogAccounts = @(Get-HygienePagedList -Uri "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/accounts?api-version=2025-06-01" -ResourceUrl $armScope)
$searchServices = @(Get-HygienePagedList -Uri "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.Search/searchServices?api-version=2025-05-01" -ResourceUrl $armScope)

$accountLines = [System.Collections.Generic.List[string]]::new()
$searchLines = [System.Collections.Generic.List[string]]::new()
$skippedOrFailed = [System.Collections.Generic.List[string]]::new()

foreach ($acct in $cogAccounts) {
    $acctName = [string]$acct.name
    $kind = if ($acct.PSObject.Properties['kind'] -and $acct.kind) { [string]$acct.kind } else { '' }
    if ($kind -ine 'AIServices') {
        $skippedOrFailed.Add("- $acctName (Skipped): kind is '$kind' (only AIServices accounts are scanned).")
        continue
    }
    $rg = if ([string]$acct.id -match '/resourceGroups/([^/]+)/') { [string]$Matches[1] } else { '' }
    try {
        & $connScript -SubscriptionId $SubscriptionId -ResourceGroup $rg -AccountName $acctName -OutputPath $scanDir
        $latestFolder = Get-ChildItem -Directory -Path $scanDir -Filter "foundry-connections-$acctName-*" | Sort-Object Name -Descending | Select-Object -First 1
        $inv = Get-Content -LiteralPath (Join-Path $latestFolder.FullName 'inventory.json') -Raw | ConvertFrom-Json
        $h = $inv.headroom
        $accountLines.Add("- ${acctName}: $($h.current)/$($h.limit) logical connections ($($h.percentOfLimit)%, raw: $($h.currentRaw)) -> $($h.afterRetire) after Retire, $($h.afterRetireAndConsolidate) after Retire+Consolidate.")
    } catch {
        $skippedOrFailed.Add("- $acctName (Failed): $($_.Exception.Message)")
    }
}

foreach ($srch in $searchServices) {
    $srchName = [string]$srch.name
    try {
        & $searchScript -SearchServiceName $srchName -OutputPath $scanDir
        $latestFolder = Get-ChildItem -Directory -Path $scanDir -Filter "search-leftovers-$srchName-*" | Sort-Object Name -Descending | Select-Object -First 1
        $rep = Get-Content -LiteralPath (Join-Path $latestFolder.FullName 'leftovers.json') -Raw | ConvertFrom-Json
        $s = $rep.summary
        $searchLines.Add("- ${srchName}: $($s.leftoverKnowledgeSources) leftover knowledge sources, $($s.leftoverGeneratedObjects) leftover generated objects (InUse=$($s.inUse), Leftover=$($s.leftover), Review=$($s.review)).")
    } catch {
        $skippedOrFailed.Add("- $srchName (Failed): $($_.Exception.Message)")
    }
}

if (-not $accountLines.Count) {
    $accountLines.Add('- _None_')
}
if (-not $searchLines.Count) {
    $searchLines.Add('- _None_')
}
if (-not $skippedOrFailed.Count) {
    $skippedOrFailed.Add('- _None_')
}

$summaryLines = @(
    "# Foundry hygiene subscription scan: $SubscriptionId",
    '## Foundry accounts (per-account headroom)'
) + $accountLines + @(
    '## Search services (per-service leftovers)'
) + $searchLines + @(
    '## Skipped or failed resources'
) + $skippedOrFailed

$summaryLines | Set-Content -LiteralPath (Join-Path $scanDir 'scan-summary.md') -Encoding utf8
