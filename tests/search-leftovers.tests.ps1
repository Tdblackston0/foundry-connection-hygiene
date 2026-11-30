#Requires -Version 7.0

BeforeAll {
    $script:ScriptPath  = Join-Path $PSScriptRoot '..\Get-SearchKnowledgeLeftovers.ps1'
    $script:FixtureDir  = Join-Path $PSScriptRoot 'fixtures\search-leftovers'
    $script:ServiceName = 'manufacturing-operations-agent-srch-n3jw'

    . $script:ScriptPath -SearchServiceName $script:ServiceName -DryRun > $null

    if (-not (Get-Command Get-AzAccessToken -ErrorAction SilentlyContinue)) {
        function global:Get-AzAccessToken {
            param($ResourceUrl, [switch]$AsSecureString)
            return [pscustomobject]@{ Token = (ConvertTo-SecureString 'mock-token' -AsPlainText -Force) }
        }
    }

    $global:SearchFixtureJson = @{
        knowledgebases   = Get-Content -LiteralPath (Join-Path $script:FixtureDir 'knowledgebases.json') -Raw | ConvertFrom-Json
        knowledgesources = Get-Content -LiteralPath (Join-Path $script:FixtureDir 'knowledgesources.json') -Raw | ConvertFrom-Json
        indexes          = Get-Content -LiteralPath (Join-Path $script:FixtureDir 'indexes.json') -Raw | ConvertFrom-Json
        indexers         = Get-Content -LiteralPath (Join-Path $script:FixtureDir 'indexers.json') -Raw | ConvertFrom-Json
        datasources      = Get-Content -LiteralPath (Join-Path $script:FixtureDir 'datasources.json') -Raw | ConvertFrom-Json
        skillsets        = Get-Content -LiteralPath (Join-Path $script:FixtureDir 'skillsets.json') -Raw | ConvertFrom-Json
    }
}

AfterAll {
    Remove-Variable -Name SearchFixtureJson -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Acceptance test: Azure AI Search leftover knowledge objects' {
    BeforeEach {
        Mock Get-AzAccessToken {
            [pscustomobject]@{ Token = (ConvertTo-SecureString 'mock-token' -AsPlainText -Force) }
        }
        Mock Invoke-RestMethod {
            $fx = $global:SearchFixtureJson
            switch -Regex ($Uri) {
                '/knowledgebases\?api-version=2026-04-01$'             { return $fx.knowledgebases }
                '/knowledgesources\?api-version=2026-04-01$'           { return $fx.knowledgesources }
                '/indexes\?\$select=name&api-version=2026-04-01$'      { return $fx.indexes }
                '/indexers\?api-version=2026-04-01$'                   { return $fx.indexers }
                '/datasources\?api-version=2026-04-01$'                { return $fx.datasources }
                '/skillsets\?api-version=2026-04-01$'                  { return $fx.skillsets }
                default { throw "Unexpected URI in test: $Uri" }
            }
        }
    }

    It 'produces leftovers.json, leftovers.csv, and summary.md matching confirmed Step 1 fixture expectations' {
        $outDir = Join-Path $TestDrive 'reports-search'
        & $script:ScriptPath -SearchServiceName $script:ServiceName -OutputPath $outDir

        $kbDir = Join-Path $outDir 'knowledge-base'
        $runDirs = @(Get-ChildItem -Directory -Path $kbDir -Filter "$($script:ServiceName)-*" -ErrorAction SilentlyContinue)
        $runDirs.Count | Should -Be 1
        $runFolder = $runDirs[0].FullName

        $jsonPath = Join-Path $runFolder 'leftovers.json'
        $csvPath  = Join-Path $runFolder 'leftovers.csv'
        $sumPath  = Join-Path $runFolder 'summary.md'
        $jsonPath | Should -Exist
        $csvPath  | Should -Exist
        $sumPath  | Should -Exist

        @(Get-ChildItem -File -Path $runFolder).Count | Should -Be 3

        $report = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
        $rows = @($report.objects)
        $rows.Count | Should -Be 20

        $byKey = @{}
        foreach ($r in $rows) { $byKey["$($r.type)|$($r.name)"] = $r }

        # 3 leftover knowledge sources and their 12 generated objects
        foreach ($ksName in @('ks-azureblob-408', 'ks-azureblob-637', 'ks-azureblob-948')) {
            $ksRow = $byKey["knowledgeSource|$ksName"]
            $ksRow | Should -Not -BeNullOrEmpty
            $ksRow.PSObject.Properties.Name | Should -Not -Contain 'project'
            $ksRow.PSObject.Properties.Name | Should -Not -Contain 'sourceStorageAccount'
            $ksRow.PSObject.Properties.Name | Should -Not -Contain 'sourceContainer'
            $ksRow.ownerKnowledgeSource | Should -Be $ksName
            @($ksRow.referencedByKnowledgeBases).Count | Should -Be 0
            $ksRow.disposition | Should -Be 'Leftover'
            $ksRow.recommendedAction | Should -Be 'Confirm it is no longer needed, then delete the knowledge source. Its generated objects are removed with it.'

            foreach ($genType in @('index', 'indexer', 'datasource', 'skillset')) {
                $genName = "$ksName-$genType"
                $genRow = $byKey["$genType|$genName"]
                $genRow | Should -Not -BeNullOrEmpty
                $genRow.PSObject.Properties.Name | Should -Not -Contain 'project'
                $genRow.PSObject.Properties.Name | Should -Not -Contain 'sourceStorageAccount'
                $genRow.PSObject.Properties.Name | Should -Not -Contain 'sourceContainer'
                $genRow.ownerKnowledgeSource | Should -Be $ksName
                @($genRow.referencedByKnowledgeBases).Count | Should -Be 0
                $genRow.disposition | Should -Be 'Leftover'
                $genRow.recommendedAction | Should -Be 'Confirm it is no longer needed, then delete the knowledge source. Its generated objects are removed with it.'
            }
        }

        # 1 in-use knowledge source (ks-azureblob-998) referenced by knowledgebase476 and its 4 generated objects
        $activeKs = $byKey['knowledgeSource|ks-azureblob-998']
        $activeKs | Should -Not -BeNullOrEmpty
        $activeKs.PSObject.Properties.Name | Should -Not -Contain 'project'
        $activeKs.ownerKnowledgeSource | Should -Be 'ks-azureblob-998'
        @($activeKs.referencedByKnowledgeBases) | Should -Be @('knowledgebase476')
        $activeKs.disposition | Should -Be 'InUse'

        foreach ($genType in @('index', 'indexer', 'datasource', 'skillset')) {
            $genRow = $byKey["$genType|ks-azureblob-998-$genType"]
            $genRow | Should -Not -BeNullOrEmpty
            $genRow.PSObject.Properties.Name | Should -Not -Contain 'project'
            $genRow.ownerKnowledgeSource | Should -Be 'ks-azureblob-998'
            @($genRow.referencedByKnowledgeBases) | Should -Be @('knowledgebase476')
            $genRow.disposition | Should -Be 'InUse'
        }

        # CSV validation: no project, ownerSignOff, sourceStorageAccount, or sourceContainer columns, and no /docs calls
        $csvRows = @(Import-Csv -LiteralPath $csvPath)
        $csvRows.Count | Should -Be 20
        $csvCols = @($csvRows[0].PSObject.Properties.Name)
        $csvCols | Should -Not -Contain 'project'
        $csvCols | Should -Not -Contain 'ownerSignOff'
        $csvCols | Should -Not -Contain 'sourceStorageAccount'
        $csvCols | Should -Not -Contain 'sourceContainer'
        $csvCols | Should -Not -Contain 'lastUsed'
        $csvCols | Should -Be @(
            'type', 'name', 'ownerKnowledgeSource', 'referencedByKnowledgeBases',
            'disposition', 'reason', 'recommendedAction'
        )
        foreach ($r in $csvRows) {
            $r.recommendedAction | Should -Not -Match '^Delete'
        }
        Should -Invoke Invoke-RestMethod -ParameterFilter { $Uri -match '/docs' } -Times 0 -Exactly

        # summary.md validation (starts with title, first line after title is Leftover summary)
        $sumLines = @(Get-Content -LiteralPath $sumPath)
        $sumLines[0] | Should -Be "# Knowledge-base report: $($script:ServiceName)"
        $sumLines[1] | Should -Be 'Leftover: 3 knowledge sources, 12 generated objects on manufacturing-operations-agent-srch-n3jw.'
    }

    It 'assigns Review when a list call fails so linkage is unknown (Rule 1)' {
        $rows = @(Resolve-SearchKnowledgeLeftovers `
            -KnowledgeBases @() `
            -KnowledgeSources @($global:SearchFixtureJson.knowledgesources.value) `
            -Indexes @($global:SearchFixtureJson.indexes.value) `
            -Indexers @($global:SearchFixtureJson.indexers.value) `
            -DataSources @($global:SearchFixtureJson.datasources.value) `
            -Skillsets @($global:SearchFixtureJson.skillsets.value) `
            -FailedLists @('knowledgebases'))

        $rows.Count | Should -Be 20
        foreach ($r in $rows) {
            $r.disposition | Should -Be 'Review'
            $r.reason | Should -Match 'knowledgebases'
        }
    }

    It 'assigns Review (not Leftover) to an existing index wrapped by an unreferenced searchIndex knowledge source (Rule 3 exception)' {
        $ks = [pscustomobject]@{
            name                  = 'ks-wrapped-orders'
            kind                  = 'searchIndex'
            searchIndexParameters = [pscustomobject]@{ searchIndexName = 'orders-existing-index' }
        }
        $idx = [pscustomobject]@{ name = 'orders-existing-index' }
        $rows = @(Resolve-SearchKnowledgeLeftovers -KnowledgeBases @() -KnowledgeSources @($ks) -Indexes @($idx))
        $ksRow  = $rows | Where-Object { $_.type -eq 'knowledgeSource' -and $_.name -eq 'ks-wrapped-orders' }
        $idxRow = $rows | Where-Object { $_.type -eq 'index' -and $_.name -eq 'orders-existing-index' }

        $ksRow.disposition | Should -Be 'Leftover'
        $idxRow.ownerKnowledgeSource | Should -Be 'ks-wrapped-orders'
        $idxRow.disposition | Should -Be 'Review'
        $idxRow.reason | Should -Match 'searchIndex'
    }

    It 'assigns Review to unclaimed objects and states whether the name matches ks-* without assigning Leftover on name match alone (Rule 4)' {
        $unclaimedKsPattern = [pscustomobject]@{ name = 'ks-azureblob-111-indexer' }
        $unclaimedCustom    = [pscustomobject]@{ name = 'custom-app-index' }
        $rows = @(Resolve-SearchKnowledgeLeftovers -Indexes @($unclaimedCustom) -Indexers @($unclaimedKsPattern))

        $rKs = $rows | Where-Object { $_.type -eq 'indexer' -and $_.name -eq 'ks-azureblob-111-indexer' }
        $rCu = $rows | Where-Object { $_.type -eq 'index' -and $_.name -eq 'custom-app-index' }

        $rKs.ownerKnowledgeSource | Should -BeNullOrEmpty
        $rKs.disposition | Should -Be 'Review'
        $rKs.reason | Should -Match 'matches knowledge-source pattern \(ks-\*\)'

        $rCu.ownerKnowledgeSource | Should -BeNullOrEmpty
        $rCu.disposition | Should -Be 'Review'
        $rCu.reason | Should -Match 'does not match knowledge-source pattern \(ks-\*\)'
    }

    It 'prints GET endpoints and makes no REST calls when -DryRun is specified' {
        $output = & $script:ScriptPath -SearchServiceName $script:ServiceName -DryRun
        $output.Count | Should -Be 6
        $output[0] | Should -Be "GET https://$($script:ServiceName).search.windows.net/knowledgebases?api-version=2026-04-01"
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
    }

    It 'uses only GET requests, loads REST helpers from HygieneCommon.ps1, and declares only the allowed parameters' {
        $rawScript = Get-Content -LiteralPath $script:ScriptPath -Raw
        $rawScript | Should -Not -Match 'function\s+(Invoke-HygieneRest|Get-HygienePagedList)\b'
        $rawScript | Should -Match "\.\s*\(Join-Path\s+\`$PSScriptRoot\s+'HygieneCommon\.ps1'\)"
        $outDir = Join-Path $TestDrive 'reports-search-get-only'
        & $script:ScriptPath -SearchServiceName $script:ServiceName -OutputPath $outDir
        Should -Invoke Invoke-RestMethod -ParameterFilter { $Method -ne 'Get' } -Times 0 -Exactly

        $curFolder = (Get-ChildItem -Directory -Path (Join-Path $outDir 'knowledge-base') | Select-Object -First 1).FullName
        $getNormHash = {
            param([string]$p)
            $raw = (Get-Content -LiteralPath $p -Raw) -replace '"timestampUtc":\s*"[^"]+"', '"timestampUtc": "<ts>"' -replace "`r`n", "`n"
            ([System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($raw)))).Replace('-', '')
        }
        (& $getNormHash (Join-Path $curFolder 'leftovers.csv'))  | Should -Be '6AF077F6F0F891F9A48F88DE6D92F837F6C9336D6CB342B4D2DADE74933D9D43'
        (& $getNormHash (Join-Path $curFolder 'leftovers.json')) | Should -Be '8A4622A636FDB14CEA1B2B6109B48905FE7244E487C2D3A5AC6C80D6AC5F6705'

        $cmd = Get-Command $script:ScriptPath
        $declaredParams = @($cmd.Parameters.Keys | Where-Object { $_ -notin [System.Management.Automation.PSCmdlet]::CommonParameters -and $_ -notin [System.Management.Automation.PSCmdlet]::OptionalCommonParameters })
        $declaredParams | Should -Be @('SearchServiceName', 'OutputPath', 'ReportFolder', 'ApiVersion', 'DryRun')
    }

    It 'caps a 50-row knowledge-base action table at 20 rows followed by +30 more in the CSV' {
        $fiftyIdxs = @(foreach ($i in 1..50) { [pscustomobject]@{ name = ('ks-orphan-{0:D2}-index' -f $i) } })
        Mock Invoke-RestMethod {
            switch -Regex ($Uri) {
                '/knowledgebases\?api-version=2026-04-01$'        { return [pscustomobject]@{ value = @() } }
                '/knowledgesources\?api-version=2026-04-01$'      { return [pscustomobject]@{ value = @() } }
                '/indexes\?\$select=name&api-version=2026-04-01$' { return [pscustomobject]@{ value = $fiftyIdxs } }
                '/indexers\?api-version=2026-04-01$'              { return [pscustomobject]@{ value = @() } }
                '/datasources\?api-version=2026-04-01$'           { return [pscustomobject]@{ value = @() } }
                '/skillsets\?api-version=2026-04-01$'             { return [pscustomobject]@{ value = @() } }
                default { throw "Unexpected URI: $Uri" }
            }
        }
        $repDir = Join-Path $TestDrive 'cap-kb-50'
        & $script:ScriptPath -SearchServiceName $script:ServiceName -ReportFolder $repDir
        $sumLines = @(Get-Content -LiteralPath (Join-Path $repDir 'summary.md'))
        $sumLines[0] | Should -Be "# Knowledge-base report: $($script:ServiceName)"
        $tableDataRows = @($sumLines | Where-Object { $_ -match '^\|\s*index\s*\|' })
        $tableDataRows.Count | Should -Be 20
        $sumLines | Should -Contain '+30 more in the CSV'
    }

    It 'validates Step 1 amendment-2026-11-24 Search fixtures (no project/storage/ownerSignOff columns, no /docs calls, no Delete prefix)' {
        $amendDir = Join-Path $PSScriptRoot 'fixtures\amendment-2026-11-24'
        $aFx = @{
            knowledgebases   = Get-Content -LiteralPath (Join-Path $amendDir 'search-knowledgebases.json') -Raw | ConvertFrom-Json
            knowledgesources = Get-Content -LiteralPath (Join-Path $amendDir 'search-knowledgesources.json') -Raw | ConvertFrom-Json
            indexes          = Get-Content -LiteralPath (Join-Path $amendDir 'search-indexes.json') -Raw | ConvertFrom-Json
            indexers         = Get-Content -LiteralPath (Join-Path $amendDir 'search-indexers.json') -Raw | ConvertFrom-Json
            datasources      = Get-Content -LiteralPath (Join-Path $amendDir 'search-datasources.json') -Raw | ConvertFrom-Json
            skillsets        = Get-Content -LiteralPath (Join-Path $amendDir 'search-skillsets.json') -Raw | ConvertFrom-Json
        }
        Mock Invoke-RestMethod {
            switch -Regex ($Uri) {
                '/knowledgebases\?api-version=2026-04-01$'        { return $aFx.knowledgebases }
                '/knowledgesources\?api-version=2026-04-01$'      { return $aFx.knowledgesources }
                '/indexes\?\$select=name&api-version=2026-04-01$' { return $aFx.indexes }
                '/indexers\?api-version=2026-04-01$'              { return $aFx.indexers }
                '/datasources\?api-version=2026-04-01$'           { return $aFx.datasources }
                '/skillsets\?api-version=2026-04-01$'             { return $aFx.skillsets }
                default { throw "Unexpected URI: $Uri" }
            }
        }

        $outDir = Join-Path $TestDrive 'reports-amend-search'
        & $script:ScriptPath -SearchServiceName $script:ServiceName -OutputPath $outDir

        $folders = @(Get-ChildItem -Directory -Path (Join-Path $outDir 'knowledge-base') -Filter "$($script:ServiceName)-*" -ErrorAction SilentlyContinue)
        $folders.Count | Should -Be 1
        $folder = $folders[0].FullName

        $csvRows = @(Import-Csv -LiteralPath (Join-Path $folder 'leftovers.csv'))
        $csvRows.Count | Should -Be 15
        $csvCols = @($csvRows[0].PSObject.Properties.Name)
        $csvCols | Should -Not -Contain 'project'
        $csvCols | Should -Not -Contain 'ownerSignOff'
        $csvCols | Should -Not -Contain 'sourceStorageAccount'
        $csvCols | Should -Not -Contain 'sourceContainer'
        foreach ($row in $csvRows) {
            $row.recommendedAction | Should -Not -Match '^Delete'
        }

        $leftoverKs = @($csvRows | Where-Object { $_.type -eq 'knowledgeSource' -and $_.disposition -eq 'Leftover' })
        $leftoverKs.Count | Should -Be 2
        foreach ($lks in $leftoverKs) {
            $lks.recommendedAction | Should -Be 'Confirm it is no longer needed, then delete the knowledge source. Its generated objects are removed with it.'
        }
        Should -Invoke Invoke-RestMethod -ParameterFilter { $Uri -match '/docs' } -Times 0 -Exactly

        $getNormHash = {
            param([string]$p)
            $raw = (Get-Content -LiteralPath $p -Raw) -replace '"timestampUtc":\s*"[^"]+"', '"timestampUtc": "<ts>"' -replace "`r`n", "`n"
            ([System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($raw)))).Replace('-', '')
        }
        (& $getNormHash (Join-Path $folder 'leftovers.csv'))  | Should -Be 'DE9A3AA2756E5B3EEFBDE7245D7AE8A7783FACA120403912C44BD2BA4786BA2B'
        (& $getNormHash (Join-Path $folder 'leftovers.json')) | Should -Be '84E656D9336E35D1DBBA6DD9CECDCDAACC7643F01AE8501F869EEF1B713182E2'
    }
}
