[CmdletBinding()]
param(
    [string] $SubscriptionId,
    [string] $OutputPath = './reports',
    [int] $ConnectionLimit = 120,
    [ValidateSet('Connections', 'KnowledgeBase')]
    [string[]] $Report = @('Connections', 'KnowledgeBase')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'HygieneCommon.ps1')

if ((Get-HygienePSMajorVersion) -lt 7) {
    Write-Output 'PowerShell 7 or later is required to run this scan.'
    Write-Output 'winget install --id Microsoft.PowerShell --source winget'
    $global:LASTEXITCODE = 1
    exit 1
}
if (-not (Get-Module -ListAvailable -Name Az.Accounts)) {
    Write-Output 'The Az.Accounts PowerShell module is not installed.'
    Write-Output 'Install-Module -Name Az.Accounts -Scope CurrentUser'
    $global:LASTEXITCODE = 1
    exit 1
}
$azContext = Get-AzContext -ErrorAction SilentlyContinue
if (-not $azContext -or -not $azContext.PSObject.Properties['Account'] -or -not $azContext.Account) {
    Write-Output 'You are not signed in to Azure.'
    Write-Output 'Connect-AzAccount'
    $global:LASTEXITCODE = 1
    exit 1
}

Write-Output 'This scan only reads. It does not change or delete anything.'

$subProvided = $PSBoundParameters.ContainsKey('SubscriptionId') -and -not [string]::IsNullOrWhiteSpace($SubscriptionId)
$reportProvided = $PSBoundParameters.ContainsKey('Report')
$subscriptionName = ''
if (-not $subProvided) {
    $subs = @(Get-AzSubscription -ErrorAction SilentlyContinue)
    if ($subs.Count -eq 0) {
        Write-Output 'No Azure subscriptions are visible to the signed-in account.'
        Write-Output 'Connect-AzAccount'
        $global:LASTEXITCODE = 1
        exit 1
    } elseif ($subs.Count -eq 1) {
        $SubscriptionId = [string]$subs[0].Id
        $subscriptionName = [string]$subs[0].Name
        Write-Output "Using only available subscription: $subscriptionName ($SubscriptionId)."
    } else {
        foreach ($idx in 0..($subs.Count - 1)) {
            Write-Output "$($idx + 1)) $($subs[$idx].Name) ($($subs[$idx].Id))"
        }
        $pickedSub = Read-Host 'Pick a subscription number'
        $pickedIdx = [int]$pickedSub - 1
        $SubscriptionId = [string]$subs[$pickedIdx].Id
        $subscriptionName = [string]$subs[$pickedIdx].Name
    }
    if (-not $reportProvided) {
        $repChoice = Read-Host 'What do you want to scan? 1) Both  2) Connections only  3) Knowledge base only'
        if ($repChoice -eq '2') {
            $Report = @('Connections')
        } elseif ($repChoice -eq '3') {
            $Report = @('KnowledgeBase')
        } else {
            $Report = @('Connections', 'KnowledgeBase')
        }
    }
} else {
    $matchedSubs = @(Get-AzSubscription -ErrorAction SilentlyContinue | Where-Object { [string]$_.Id -eq $SubscriptionId })
    if ($matchedSubs.Count -gt 0 -and $matchedSubs[0].Name) {
        $subscriptionName = [string]$matchedSubs[0].Name
    } elseif ($azContext.PSObject.Properties['Subscription'] -and $azContext.Subscription -and [string]$azContext.Subscription.Id -eq $SubscriptionId -and $azContext.Subscription.Name) {
        $subscriptionName = [string]$azContext.Subscription.Name
    } else {
        $subscriptionName = $SubscriptionId
    }
}

$armScope = 'https://management.azure.com/'
$connScript = Join-Path $PSScriptRoot 'Get-FoundryConnectionInventory.ps1'
$searchScript = Join-Path $PSScriptRoot 'Get-SearchKnowledgeLeftovers.ps1'

$scanUtc = [datetime]::UtcNow
$scanDir = Join-Path $OutputPath ("scan-{0}" -f $scanUtc.ToString('yyyyMMddTHHmmssfffZ'))
[void](New-Item -ItemType Directory -Path $scanDir -Force)

$runConnections = $Report -contains 'Connections'
$runKnowledgeBase = $Report -contains 'KnowledgeBase'

$accountLines = [System.Collections.Generic.List[string]]::new()
$searchLines = [System.Collections.Generic.List[string]]::new()
$skippedOrFailed = [System.Collections.Generic.List[string]]::new()

if ($runConnections) {
    $cogAccounts = @(Get-HygienePagedList -Uri "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/accounts?api-version=2025-06-01" -ResourceUrl $armScope)
    if ($cogAccounts.Count -gt 0) {
        foreach ($acctIdx in 0..($cogAccounts.Count - 1)) {
            $acct = $cogAccounts[$acctIdx]
            $acctName = [string]$acct.name
            $kind = if ($acct.PSObject.Properties['kind'] -and $acct.kind) { [string]$acct.kind } else { '' }
            if ($kind -ine 'AIServices') {
                $skippedOrFailed.Add("- $acctName (Skipped): kind is '$kind' (only AIServices accounts are scanned). Next step: none required.")
                continue
            }
            Write-Output "Scanning account $($acctIdx + 1) of $($cogAccounts.Count): $acctName"
            $rg = if ([string]$acct.id -match '/resourceGroups/([^/]+)/') { [string]$Matches[1] } else { '' }
            try {
                $acctReportFolder = Join-Path (Join-Path $scanDir 'connections') $acctName
                & $connScript -SubscriptionId $SubscriptionId -ResourceGroup $rg -AccountName $acctName -ReportFolder $acctReportFolder -ConnectionLimit $ConnectionLimit
                $inv = Get-Content -LiteralPath (Join-Path $acctReportFolder 'inventory.json') -Raw | ConvertFrom-Json
                $h = $inv.headroom
                $accountLines.Add("- ${acctName}: $($h.current) connections now (limit $($h.limit)), $($h.afterRetire) after retiring unused, $($h.afterRetireAndConsolidate) after cleanup.")
                $acctPna = if ($acct.PSObject.Properties['properties'] -and $acct.properties -and $acct.properties.PSObject.Properties['publicNetworkAccess']) { [string]$acct.properties.publicNetworkAccess } else { '' }
                $invFailures = if ($inv.PSObject.Properties['failures'] -and $inv.failures) { @($inv.failures) } else { @() }
                foreach ($f in $invFailures) {
                    $projSentence = ''
                    if ([string]$f.kind -eq 'script' -and $inv.PSObject.Properties['warnings'] -and $inv.warnings) {
                        $scriptPrefix = "Project '$($f.project)': script error during $($f.step) (line "
                        $matchedWarn = @($inv.warnings | Where-Object { ([string]$_).StartsWith($scriptPrefix) })
                        if ($matchedWarn.Count -gt 0) {
                            $projSentence = [string]$matchedWarn[0]
                        }
                    }
                    if ([string]::IsNullOrWhiteSpace($projSentence)) {
                        $projSentence = Format-HygieneProjectFailure -Failure $f -PublicNetworkAccess $acctPna
                    }
                    Write-Output $projSentence
                    $skippedOrFailed.Add("- $acctName (Partial): $projSentence")
                }
            } catch {
                $errMsg = (Remove-HygieneSecrets -Text ([string]$_.Exception.Message)).TrimEnd('.')
                $restFail = if ($_.Exception -and $_.Exception.Data -and $_.Exception.Data.Contains('HygieneRestFailure')) { $_.Exception.Data['HygieneRestFailure'] } else { $null }
                $pna = if ($acct.PSObject.Properties['properties'] -and $acct.properties -and $acct.properties.PSObject.Properties['publicNetworkAccess']) { [string]$acct.properties.publicNetworkAccess } else { '' }
                if ($null -ne $restFail -and [string]$restFail.kind -eq 'http' -and [int]$restFail.status -eq 403 -and $pna -eq 'Disabled') {
                    Write-Output "Could not read $acctName ($errMsg). Next step: run the scan from inside that network."
                    $skippedOrFailed.Add("- $acctName (Failed): $errMsg. Next step: run the scan from inside that network.")
                } else {
                    Write-Output "Could not read $acctName ($errMsg). Next step: check your Azure role assignments and network access for this resource."
                    $skippedOrFailed.Add("- $acctName (Failed): $errMsg. Next step: check your Azure role assignments and network access for this resource.")
                }
            }
        }
    }
    if (-not $accountLines.Count) {
        $accountLines.Add('- _None_')
    }
} else {
    $accountLines.Add('Connections: not run (not selected).')
}

if ($runKnowledgeBase) {
    $searchServices = @(Get-HygienePagedList -Uri "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.Search/searchServices?api-version=2025-05-01" -ResourceUrl $armScope)
    if ($searchServices.Count -gt 0) {
        foreach ($srchIdx in 0..($searchServices.Count - 1)) {
            $srch = $searchServices[$srchIdx]
            $srchName = [string]$srch.name
            Write-Output "Scanning search service $($srchIdx + 1) of $($searchServices.Count): $srchName"
            try {
                $srchReportFolder = Join-Path (Join-Path $scanDir 'knowledge-base') $srchName
                & $searchScript -SearchServiceName $srchName -ReportFolder $srchReportFolder
                $rep = Get-Content -LiteralPath (Join-Path $srchReportFolder 'leftovers.json') -Raw | ConvertFrom-Json
                $s = $rep.summary
                $searchLines.Add("- ${srchName}: $($s.leftoverKnowledgeSources) leftover knowledge sources, $($s.leftoverGeneratedObjects) leftover generated objects (InUse=$($s.inUse), Leftover=$($s.leftover), Review=$($s.review)).")
            } catch {
                $errMsg = (Remove-HygieneSecrets -Text ([string]$_.Exception.Message)).TrimEnd('.')
                $restFail = if ($_.Exception -and $_.Exception.Data -and $_.Exception.Data.Contains('HygieneRestFailure')) { $_.Exception.Data['HygieneRestFailure'] } else { $null }
                $pna = if ($srch.PSObject.Properties['properties'] -and $srch.properties -and $srch.properties.PSObject.Properties['publicNetworkAccess']) { [string]$srch.properties.publicNetworkAccess } else { '' }
                if ($null -ne $restFail -and [string]$restFail.kind -eq 'http' -and [int]$restFail.status -eq 403 -and $pna -eq 'Disabled') {
                    Write-Output "Could not read $srchName ($errMsg). Next step: run the scan from inside that network."
                    $skippedOrFailed.Add("- $srchName (Failed): $errMsg. Next step: run the scan from inside that network.")
                } else {
                    Write-Output "Could not read $srchName ($errMsg). Next step: check your Azure role assignments and network access for this resource."
                    $skippedOrFailed.Add("- $srchName (Failed): $errMsg. Next step: check your Azure role assignments and network access for this resource.")
                }
            }
        }
    }
    if (-not $searchLines.Count) {
        $searchLines.Add('- _None_')
    }
} else {
    $searchLines.Add('Knowledge base: not run (not selected).')
}

if (-not $skippedOrFailed.Count) {
    $skippedOrFailed.Add('- _None_')
}

$allReports = @('Connections', 'KnowledgeBase')
$reportsRunList = @($allReports | Where-Object { $Report -contains $_ })
$reportsNotRunList = @($allReports | Where-Object { $Report -notcontains $_ })
$runDisplay = $reportsRunList -join ', '
$notRunDisplay = if ($reportsNotRunList.Count -gt 0) { $reportsNotRunList -join ', ' } else { 'none' }

$summaryLines = @(
    "# Foundry hygiene scan: $subscriptionName",
    "Reports run: $runDisplay. Not run: $notRunDisplay.",
    "Scan time (UTC): $($scanUtc.ToString('yyyy-MM-ddTHH:mm:ssZ'))",
    "Subscription: $subscriptionName ($SubscriptionId)",
    '## How to read this report',
    '- Keep: used by a current agent or toolbox, or a platform default.',
    '- Consolidate: duplicates another connection to the same target. The report names the one to keep.',
    '- Retire: nothing current uses it, or the connection was never completed.',
    '- Review: the scan could not read enough to decide.',
    '- In use: the knowledge source is attached to a knowledge base.',
    '- Leftover: the knowledge source is not attached to any knowledge base. This does not prove that nothing else queries its index.',
    '## Foundry accounts'
) + $accountLines + @(
    '## Search services'
) + $searchLines + @(
    '## Resources skipped or failed'
) + $skippedOrFailed

$summaryPath = Join-Path $scanDir 'scan-summary.md'
$summaryLines | Set-Content -LiteralPath $summaryPath -Encoding utf8
$fullSummaryPath = [System.IO.Path]::GetFullPath($summaryPath)
Write-Output "$fullSummaryPath - Open this file first."
$global:LASTEXITCODE = 0
