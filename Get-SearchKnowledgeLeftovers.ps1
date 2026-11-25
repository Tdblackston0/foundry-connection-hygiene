#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $SearchServiceName,
    [string] $OutputPath = './reports',
    [string] $ApiVersion = '2026-04-01',
    [switch] $DryRun
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-HygieneRest ([Parameter(Mandatory)][string]$Uri, [Parameter(Mandatory)][string]$ResourceUrl) {
    for ($attempt = 0; $attempt -le 3; $attempt++) {
        $rawTok = (Get-AzAccessToken -ResourceUrl $ResourceUrl -AsSecureString).Token; $tok = if ($rawTok -is [securestring]) { $rawTok } else { ConvertTo-SecureString ([string]$rawTok) -AsPlainText -Force }
        try { return Invoke-RestMethod -Uri $Uri -Method Get -Authentication Bearer -Token $tok -TimeoutSec 60 -ErrorAction Stop }
        catch {
            $status = if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
            if ($status -in @(429, 500, 502, 503, 504) -and $attempt -lt 3) { Start-Sleep -Seconds ([math]::Pow(2, $attempt + 1)); continue }; throw
        }
    }
}

function Get-HygienePagedList ([string]$Uri, [string]$ResourceUrl, [string]$Field = 'value') {
    $items = [System.Collections.Generic.List[object]]::new(); $next = $Uri
    while ($next) {
        $page = Invoke-HygieneRest -Uri $next -ResourceUrl $ResourceUrl; foreach ($it in @(if ($page.PSObject.Properties[$Field]) { $page.$Field } else { @() })) { if ($null -ne $it) { $items.Add($it) } }
        $next = if ($Field -eq 'value' -and $page.PSObject.Properties['nextLink'] -and $page.nextLink) { [uri]::new([uri]$Uri, [string]$page.nextLink).AbsoluteUri }
            elseif ($Field -eq 'value' -and $page.PSObject.Properties['@odata.nextLink'] -and $page.'@odata.nextLink') { [uri]::new([uri]$Uri, [string]$page.'@odata.nextLink').AbsoluteUri }
            elseif ($Field -eq 'data' -and $page.PSObject.Properties['has_more'] -and $page.has_more -and $page.PSObject.Properties['last_id'] -and $page.last_id) { "$Uri&after=$([uri]::EscapeDataString([string]$page.last_id))" } else { $null }
    }
    return $items.ToArray()
}

function Resolve-SearchKnowledgeLeftovers {
    param(
        [AllowEmptyCollection()][object[]] $KnowledgeBases = @(),
        [AllowEmptyCollection()][object[]] $KnowledgeSources = @(),
        [AllowEmptyCollection()][object[]] $Indexes = @(),
        [AllowEmptyCollection()][object[]] $Indexers = @(),
        [AllowEmptyCollection()][object[]] $DataSources = @(),
        [AllowEmptyCollection()][object[]] $Skillsets = @(),
        [AllowEmptyCollection()][string[]] $FailedLists = @()
    )
    $kbRefsByKs = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($kb in $KnowledgeBases) {
        if ($null -eq $kb -or -not $kb.PSObject.Properties['name']) { continue }
        $kbName = [string]$kb.name
        foreach ($ksRef in @(if ($kb.PSObject.Properties['knowledgeSources'] -and $kb.knowledgeSources) { $kb.knowledgeSources } else { @() })) {
            $refName = if ($ksRef -is [string]) { $ksRef } elseif ($ksRef.PSObject.Properties['name']) { [string]$ksRef.name } else { '' }
            if (-not $refName) { continue }
            if (-not $kbRefsByKs.ContainsKey($refName)) { $kbRefsByKs[$refName] = [System.Collections.Generic.List[string]]::new() }
            if ($kbName -notin $kbRefsByKs[$refName]) { $kbRefsByKs[$refName].Add($kbName) }
        }
    }

    $claims = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ks in $KnowledgeSources) {
        if ($null -eq $ks -or -not $ks.PSObject.Properties['name']) { continue }
        $ksName = [string]$ks.name
        $ksKind = if ($ks.PSObject.Properties['kind'] -and $ks.kind) { [string]$ks.kind } else { '' }
        $refs = [string[]]@(if ($kbRefsByKs.ContainsKey($ksName)) { $kbRefsByKs[$ksName] } else { @() })

        foreach ($prop in $ks.PSObject.Properties) {
            $cr = if ($prop.Name -eq 'createdResources' -and $prop.Value) { $prop.Value }
                elseif ($prop.Value -is [pscustomobject] -and $prop.Value.PSObject.Properties['createdResources'] -and $prop.Value.createdResources) { $prop.Value.createdResources }
                else { $null }
            if ($cr) {
                foreach ($resType in @('index', 'indexer', 'datasource', 'skillset')) {
                    if ($cr.PSObject.Properties[$resType] -and $cr.$resType) {
                        $resName = [string]$cr.$resType
                        $claims["$resType|$resName"] = [pscustomobject]@{ Owner = $ksName; Refs = $refs; IsWrappedIndex = [bool]($ksKind -ieq 'searchIndex' -and $resType -eq 'index') }
                    }
                }
            }
        }
        if ($ksKind -ieq 'searchIndex' -and $ks.PSObject.Properties['searchIndexParameters'] -and $ks.searchIndexParameters) {
            $sip = $ks.searchIndexParameters
            $wrappedIdx = if ($sip.PSObject.Properties['searchIndexName'] -and $sip.searchIndexName) { [string]$sip.searchIndexName }
                elseif ($sip.PSObject.Properties['indexName'] -and $sip.indexName) { [string]$sip.indexName } else { '' }
            if ($wrappedIdx) { $claims["index|$wrappedIdx"] = [pscustomobject]@{ Owner = $ksName; Refs = $refs; IsWrappedIndex = $true } }
        }
    }

    $rows = [System.Collections.Generic.List[object]]::new()
    $kbOrKsFailed = ('knowledgebases' -in $FailedLists) -or ('knowledgesources' -in $FailedLists)
    $leftoverAction = 'Confirm it is no longer needed, then delete the knowledge source. Its generated objects are removed with it.'
    foreach ($ks in $KnowledgeSources) {
        if ($null -eq $ks -or -not $ks.PSObject.Properties['name']) { continue }
        $ksName = [string]$ks.name
        $refs = [string[]]@(if ($kbRefsByKs.ContainsKey($ksName)) { $kbRefsByKs[$ksName] } else { @() })
        if ($kbOrKsFailed) {
            $failedNames = (@($FailedLists | Where-Object { $_ -in @('knowledgebases', 'knowledgesources') }) -join ', ')
            $disp = 'Review'; $reason = "List call failed ($failedNames); linkage is not available."; $action = 'Retry after resolving the failed list call.'
        } elseif ($refs.Count -gt 0) {
            $disp = 'InUse'; $reason = "Referenced by knowledge base(s): $($refs -join ', ')."; $action = 'None; knowledge source is in use.'
        } else {
            $disp = 'Leftover'; $reason = 'Referenced by no knowledge base.'; $action = $leftoverAction
        }
        $rows.Add([pscustomobject]@{ type = 'knowledgeSource'; name = $ksName; ownerKnowledgeSource = $ksName; referencedByKnowledgeBases = $refs; disposition = $disp; reason = $reason; recommendedAction = $action })
    }

    $groups = @(
        @{ Type = 'index'; ListName = 'indexes'; Items = $Indexes },
        @{ Type = 'indexer'; ListName = 'indexers'; Items = $Indexers },
        @{ Type = 'datasource'; ListName = 'datasources'; Items = $DataSources },
        @{ Type = 'skillset'; ListName = 'skillsets'; Items = $Skillsets }
    )
    foreach ($g in $groups) {
        $objType = $g.Type; $listName = $g.ListName; $items = @($g.Items)
        if ($listName -in $FailedLists -and $items.Count -eq 0) {
            $items = @($claims.Keys | Where-Object { $_ -like "$objType|*" } | ForEach-Object { [pscustomobject]@{ name = ($_ -split '\|', 2)[1] } })
        }
        foreach ($it in $items) {
            if ($null -eq $it -or -not $it.PSObject.Properties['name']) { continue }
            $objName = [string]$it.name
            $claim = if ($claims.ContainsKey("$objType|$objName")) { $claims["$objType|$objName"] } else { $null }
            $owner = if ($claim) { [string]$claim.Owner } else { $null }
            $refs = [string[]]@(if ($claim) { $claim.Refs } else { @() })
            if ($kbOrKsFailed -or ($listName -in $FailedLists)) {
                $failedNames = (@($FailedLists | Where-Object { $_ -in @('knowledgebases', 'knowledgesources', $listName) }) -join ', ')
                $disp = 'Review'; $reason = "List call failed ($failedNames); linkage is not available."; $action = 'Retry after resolving the failed list call.'
            } elseif ($claim -and $refs.Count -gt 0) {
                $disp = 'InUse'; $reason = "Generated by knowledge source $owner (referenced by $($refs -join ', '))."; $action = 'None; owner knowledge source is in use.'
            } elseif ($claim -and $claim.IsWrappedIndex) {
                $disp = 'Review'; $reason = "Existing index wrapped by searchIndex knowledge source $owner is not generated by it."; $action = 'Check whether the existing index is still needed before deleting it.'
            } elseif ($claim) {
                $disp = 'Leftover'; $reason = "Generated by leftover knowledge source $owner."; $action = $leftoverAction
            } else {
                $disp = 'Review'
                $pat = if ($objName -like 'ks-*') { 'matches knowledge-source pattern (ks-*)' } else { 'does not match knowledge-source pattern (ks-*)' }
                $reason = "No knowledge source claims this $objType; name $pat."
                $action = 'Verify object ownership before deleting.'
            }
            $rows.Add([pscustomobject]@{ type = $objType; name = $objName; ownerKnowledgeSource = $owner; referencedByKnowledgeBases = $refs; disposition = $disp; reason = $reason; recommendedAction = $action })
        }
    }
    return $rows.ToArray()
}

$baseUri = "https://$SearchServiceName.search.windows.net"
$endpoints = [ordered]@{
    knowledgebases   = "$baseUri/knowledgebases?api-version=$ApiVersion"
    knowledgesources = "$baseUri/knowledgesources?api-version=$ApiVersion"
    indexes          = "$baseUri/indexes?`$select=name&api-version=$ApiVersion"
    indexers         = "$baseUri/indexers?api-version=$ApiVersion"
    datasources      = "$baseUri/datasources?api-version=$ApiVersion"
    skillsets        = "$baseUri/skillsets?api-version=$ApiVersion"
}

if ($DryRun) {
    $endpoints.Values | ForEach-Object { Write-Output "GET $_" }
    return
}

$searchScope = 'https://search.azure.com'
$fetched = @{}; $failedLists = [System.Collections.Generic.List[string]]::new()
foreach ($key in $endpoints.Keys) {
    try { $fetched[$key] = @(Get-HygienePagedList -Uri $endpoints[$key] -ResourceUrl $searchScope) }
    catch { $fetched[$key] = @(); $failedLists.Add($key); Write-Verbose "Search list '$key' failed: $($_.Exception.Message)" }
}

$rows = @(Resolve-SearchKnowledgeLeftovers `
    -KnowledgeBases   $fetched['knowledgebases'] `
    -KnowledgeSources $fetched['knowledgesources'] `
    -Indexes          $fetched['indexes'] `
    -Indexers         $fetched['indexers'] `
    -DataSources      $fetched['datasources'] `
    -Skillsets        $fetched['skillsets'] `
    -FailedLists      $failedLists.ToArray())

$leftoverKs  = @($rows | Where-Object { $_.type -eq 'knowledgeSource' -and $_.disposition -eq 'Leftover' }).Count
$leftoverGen = @($rows | Where-Object { $_.type -ne 'knowledgeSource' -and $_.disposition -eq 'Leftover' }).Count
$counts = @{}; foreach ($d in @('InUse', 'Leftover', 'Review')) { $counts[$d] = @($rows | Where-Object disposition -eq $d).Count }

$runDir = Join-Path $OutputPath ("search-leftovers-{0}-{1}" -f $SearchServiceName, [datetime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'))
[void](New-Item -ItemType Directory -Path $runDir -Force)

$payload = [ordered]@{
    searchServiceName = $SearchServiceName
    apiVersion        = $ApiVersion
    timestampUtc      = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    summary           = [ordered]@{
        leftoverKnowledgeSources = $leftoverKs
        leftoverGeneratedObjects = $leftoverGen
        inUse                    = $counts.InUse
        leftover                 = $counts.Leftover
        review                   = $counts.Review
        total                    = $rows.Count
    }
    objects           = $rows
}
$payload | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $runDir 'leftovers.json') -Encoding utf8

@($rows | ForEach-Object {
    [pscustomobject]@{
        type                       = $_.type
        name                       = $_.name
        ownerKnowledgeSource       = [string]$_.ownerKnowledgeSource
        referencedByKnowledgeBases = ($_.referencedByKnowledgeBases -join ';')
        disposition                = $_.disposition
        reason                     = $_.reason
        recommendedAction          = $_.recommendedAction
    }
}) | Export-Csv -LiteralPath (Join-Path $runDir 'leftovers.csv') -NoTypeInformation -Encoding utf8

$headerLines = @(
    "# Search leftover report: $SearchServiceName",
    "Leftover: $leftoverKs knowledge sources, $leftoverGen generated objects on $SearchServiceName.",
    "Dispositions: InUse=$($counts.InUse), Leftover=$($counts.Leftover), Review=$($counts.Review)",
    'Note: Search does not log query callers; confirm with the project owner before deleting any knowledge source or index.',
    '| Type | Name | OwnerKnowledgeSource | Disposition | RecommendedAction |',
    '| --- | --- | --- | --- | --- |'
)
$maxActionRows = [math]::Max(1, 20 - $headerLines.Count)
$actionItems = @($rows | Where-Object { $_.disposition -in @('Leftover', 'Review') } | ForEach-Object { "| $($_.type) | $($_.name) | $($_.ownerKnowledgeSource) | $($_.disposition) | $($_.recommendedAction) |" })
if (-not $actionItems.Count) { $actionItems = @('| _None_ | - | - | - | - |') }
elseif ($actionItems.Count -gt $maxActionRows) { $keep = $maxActionRows - 1; $actionItems = @($actionItems[0..($keep - 1)]) + @("| ... | +$($actionItems.Count - $keep) more in leftovers.csv | - | - | - |") }
$summaryLines = $headerLines + $actionItems
$summaryLines | Set-Content -LiteralPath (Join-Path $runDir 'summary.md') -Encoding utf8
