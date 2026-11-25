#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $SubscriptionId,
    [string] $OutputPath = './reports'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-HygieneRest ([Parameter(Mandatory)][string]$Uri, [Parameter(Mandatory)][string]$ResourceUrl) {
    for ($attempt = 0; $attempt -le 3; $attempt++) {
        $rawTok = (Get-AzAccessToken -ResourceUrl $ResourceUrl -AsSecureString).Token
        $tok = if ($rawTok -is [securestring]) { $rawTok } else { ConvertTo-SecureString ([string]$rawTok) -AsPlainText -Force }
        try { return Invoke-RestMethod -Uri $Uri -Method Get -Authentication Bearer -Token $tok -TimeoutSec 60 -ErrorAction Stop }
        catch {
            $status = if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
            if ($status -in @(429, 500, 502, 503, 504) -and $attempt -lt 3) { Start-Sleep -Seconds ([math]::Pow(2, $attempt + 1)); continue }
            throw
        }
    }
}

function Get-HygienePagedList ([string]$Uri, [string]$ResourceUrl) {
    $items = [System.Collections.Generic.List[object]]::new(); $next = $Uri
    while ($next) {
        $page = Invoke-HygieneRest -Uri $next -ResourceUrl $ResourceUrl
        foreach ($it in @(if ($page.PSObject.Properties['value']) { $page.value } else { @() })) { if ($null -ne $it) { $items.Add($it) } }
        $next = if ($page.PSObject.Properties['nextLink'] -and $page.nextLink) { [uri]::new([uri]$Uri, [string]$page.nextLink).AbsoluteUri } else { $null }
    }
    return $items.ToArray()
}

$armScope = 'https://management.azure.com/'
$connScript   = Join-Path $PSScriptRoot 'Get-FoundryConnectionInventory.ps1'
$searchScript = Join-Path $PSScriptRoot 'Get-SearchKnowledgeLeftovers.ps1'

$scanDir = Join-Path $OutputPath ("scan-{0}" -f [datetime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'))
[void](New-Item -ItemType Directory -Path $scanDir -Force)

$cogAccounts    = @(Get-HygienePagedList -Uri "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/accounts?api-version=2025-06-01" -ResourceUrl $armScope)
$searchServices = @(Get-HygienePagedList -Uri "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.Search/searchServices?api-version=2025-05-01" -ResourceUrl $armScope)

$accountLines    = [System.Collections.Generic.List[string]]::new()
$searchLines     = [System.Collections.Generic.List[string]]::new()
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

if (-not $accountLines.Count)    { $accountLines.Add('- _None_') }
if (-not $searchLines.Count)     { $searchLines.Add('- _None_') }
if (-not $skippedOrFailed.Count) { $skippedOrFailed.Add('- _None_') }

$summaryLines = @(
    "# Foundry hygiene subscription scan: $SubscriptionId",
    '## Foundry accounts (per-account headroom)'
) + $accountLines + @(
    '## Search services (per-service leftovers)'
) + $searchLines + @(
    '## Skipped or failed resources'
) + $skippedOrFailed

$summaryLines | Set-Content -LiteralPath (Join-Path $scanDir 'scan-summary.md') -Encoding utf8
