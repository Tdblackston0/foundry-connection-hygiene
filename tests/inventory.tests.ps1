#Requires -Version 7.0

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot '..\Get-FoundryConnectionInventory.ps1'
    $script:SubId      = '00000000-0000-0000-0000-000000000001'
    $script:RgName     = 'rg-foundry-sample'
    $script:AcctName   = 'foundry-sample-account'
    $script:ProjName   = 'manufacturing-operations-agent'
    $script:AccountId  = "/subscriptions/$script:SubId/resourceGroups/$script:RgName/providers/Microsoft.CognitiveServices/accounts/$script:AcctName"

    # Load pure functions by dot-sourcing in DryRun mode
    . $script:ScriptPath -SubscriptionId $script:SubId -ResourceGroup $script:RgName -AccountName $script:AcctName -DryRun > $null

    if (-not (Get-Command Get-AzAccessToken -ErrorAction SilentlyContinue)) {
        function global:Get-AzAccessToken {
            param($ResourceUrl, [switch]$AsSecureString)
            return [pscustomobject]@{ Token = (ConvertTo-SecureString 'mock-token' -AsPlainText -Force) }
        }
    }
    if (-not (Get-Command Get-AzContext -ErrorAction SilentlyContinue)) {
        function global:Get-AzContext {
            return [pscustomobject]@{
                Account      = [pscustomobject]@{ Id = 'user@contoso.com' }
                Subscription = [pscustomobject]@{ Id = '06aff4fa-8d27-4a9e-81df-83d3d7b2573f'; Name = 'Contoso-Sub' }
            }
        }
    }
    if (-not (Get-Command Get-AzSubscription -ErrorAction SilentlyContinue)) {
        function global:Get-AzSubscription {
            param($SubscriptionId)
            return @([pscustomobject]@{ Id = '06aff4fa-8d27-4a9e-81df-83d3d7b2573f'; Name = 'Contoso-Sub' })
        }
    }

    function script:New-FixtureApiResponder {
        $defs = @(
            @{ Name = 'manufacturingoperatiof3hgu6'; Category = 'AppInsights'; Target = ''; AuthType = 'ApiKey'; IsDefault = $true; Created = '2026-10-26T19:31:31Z' }
            @{ Name = 'FoundryMCPServerpreview'; Category = 'RemoteTool'; Target = 'https://mcp.ai.azure.com'; AuthType = 'UserEntraToken'; IsDefault = $true; Created = '2026-11-11T15:54:24Z' }
            @{ Name = 'WorkIQ'; Category = 'RemoteA2A'; Target = 'https://workiq.svc.cloud.microsoft/a2a'; AuthType = 'OAuth2'; IsDefault = $true; Created = '2026-11-12T17:34:00Z' }
            @{ Name = 'MicrosoftLearn'; Category = 'RemoteTool'; Target = 'https://learn.microsoft.com/api/mcp'; AuthType = 'None'; IsDefault = $false; Created = '2026-11-12T18:17:58Z' }
            @{ Name = 'FoundryMCPServerpreview2'; Category = 'RemoteTool'; Target = 'https://mcp.ai.azure.com'; AuthType = 'UserEntraToken'; IsDefault = $false; Created = '2026-11-12T18:22:07Z' }
        )

        $newConn = {
            param($d, [string]$id)
            [pscustomobject]@{
                id         = $id
                name       = $d.Name
                properties = [pscustomobject]@{
                    category    = $d.Category
                    target      = $d.Target
                    authType    = $d.AuthType
                    isDefault   = $d.IsDefault
                    createdDate = $d.Created
                }
                systemData = [pscustomobject]@{ createdAt = $d.Created }
            }
        }

        $acctConns = @($defs | ForEach-Object { & $newConn $_ "$($script:AccountId)/connections/$($_.Name)" })
        $projConns = @($defs | ForEach-Object { & $newConn $_ "$($script:AccountId)/projects/$($script:ProjName)/connections/$($_.Name)" })
        $workIqProjId = "$($script:AccountId)/projects/$($script:ProjName)/connections/WorkIQ"

        $tbVersions = @(
            [pscustomobject]@{
                version = '5'; skills = @()
                tools   = @(
                    [pscustomobject]@{ type = 'mcp'; name = 'MicrosoftLearn'; project_connection_id = 'MicrosoftLearn' },
                    [pscustomobject]@{ type = 'mcp'; name = 'FoundryMCPServerpreview2'; project_connection_id = 'FoundryMCPServerpreview2' }
                )
            },
            [pscustomobject]@{
                version = '4'; skills = @()
                tools   = @([pscustomobject]@{ type = 'mcp'; name = 'MicrosoftLearn'; project_connection_id = 'MicrosoftLearn' })
            },
            [pscustomobject]@{ version = '3'; skills = @('finance-skill'); tools = @() },
            [pscustomobject]@{
                version = '2'; skills = @()
                tools   = @([pscustomobject]@{ type = 'work_iq_preview'; name = 'WorkIQ'; project_connection_id = $workIqProjId })
            },
            [pscustomobject]@{
                version = '1'; skills = @()
                tools   = @(
                    [pscustomobject]@{ type = 'mcp'; name = 'FoundryMCPServerpreview'; project_connection_id = 'FoundryMCPServerpreview' },
                    [pscustomobject]@{ type = 'work_iq_preview'; name = 'WorkIQ'; project_connection_id = $workIqProjId }
                )
            }
        )

        $agentTbMap = @{ '11' = '5'; '10' = '4'; '9' = '3'; '8' = '2'; '7' = '1' }
        $agentVersions = foreach ($av in 11..1) {
            $avStr = [string]$av
            $tools = if ($agentTbMap.ContainsKey($avStr)) {
                $tbVer = $agentTbMap[$avStr]
                @([pscustomobject]@{
                    type       = 'mcp'
                    name       = 'finance-approvals'
                    server_url = "https://$($script:AcctName).services.ai.azure.com/api/projects/$($script:ProjName)/toolboxes/finance-approvals/versions/$tbVer/mcp?api-version=v1"
                })
            } else { @() }
            [pscustomobject]@{
                version    = $avStr
                draft      = $false
                definition = [pscustomobject]@{
                    kind  = 'prompt'
                    tools = $tools
                }
            }
        }

        return @{
            AccountId     = $script:AccountId
            AcctName      = $script:AcctName
            ProjName      = $script:ProjName
            AccountConns  = $acctConns
            ProjectConns  = $projConns
            TbVersions    = $tbVersions
            AgentVersions = $agentVersions
        }
    }

    $global:TestFixtureData = New-FixtureApiResponder
}

AfterAll {
    Remove-Variable -Name TestFixtureData -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Acceptance test: Foundry connection inventory fixture' {
    BeforeEach {
        Mock Get-AzAccessToken {
            [pscustomobject]@{ Token = (ConvertTo-SecureString 'mock-token' -AsPlainText -Force) }
        }
        Mock Invoke-RestMethod {
            $fx = $global:TestFixtureData
            switch -Regex ($Uri) {
                '/accounts/foundry-sample-account\?api-version=2025-06-01$' {
                    return [pscustomobject]@{
                        id         = $fx.AccountId
                        name       = $fx.AcctName
                        kind       = 'AIServices'
                        properties = [pscustomobject]@{ customSubDomainName = $fx.AcctName }
                    }
                }
                '/accounts/foundry-sample-account/projects\?api-version=2025-06-01$' {
                    return [pscustomobject]@{
                        value = @([pscustomobject]@{ name = "$($fx.AcctName)/$($fx.ProjName)" })
                    }
                }
                '/accounts/foundry-sample-account/connections\?api-version=2025-06-01$' {
                    return [pscustomobject]@{ value = $fx.AccountConns }
                }
                '/projects/manufacturing-operations-agent/connections\?api-version=2025-06-01$' {
                    return [pscustomobject]@{ value = $fx.ProjectConns }
                }
                '/toolboxes\?api-version=v1' {
                    return [pscustomobject]@{
                        data     = @([pscustomobject]@{ name = 'finance-approvals'; default_version = '1' })
                        has_more = $false
                    }
                }
                '/toolboxes/finance-approvals/versions\?api-version=v1' {
                    return [pscustomobject]@{ data = $fx.TbVersions; has_more = $false }
                }
                '/agents\?api-version=v1' {
                    return [pscustomobject]@{
                        data     = @([pscustomobject]@{
                            name     = 'manufacturing-operations'
                            versions = [pscustomobject]@{ latest = [pscustomobject]@{ version = '11' } }
                        })
                        has_more = $false
                    }
                }
                '/agents/manufacturing-operations/versions\?api-version=v1' {
                    return [pscustomobject]@{ data = $fx.AgentVersions; has_more = $false }
                }
                default { throw "Unexpected URI in test: $Uri" }
            }
        }
    }

    It 'produces the expected inventory.json, connections.csv, and summary.md on default run' {
        $outDir = Join-Path $TestDrive 'reports-default'
        & $script:ScriptPath `
            -SubscriptionId $script:SubId `
            -ResourceGroup  $script:RgName `
            -AccountName    $script:AcctName `
            -OutputPath     $outDir

        $connDir = Join-Path $outDir 'connections'
        $runDirs = @(Get-ChildItem -Directory -Path $connDir -Filter "$($script:AcctName)-*" -ErrorAction SilentlyContinue)
        $runDirs.Count | Should -Be 1
        $runFolder = $runDirs[0].FullName

        $invPath = Join-Path $runFolder 'inventory.json'
        $csvPath = Join-Path $runFolder 'connections.csv'
        $sumPath = Join-Path $runFolder 'summary.md'
        $invPath | Should -Exist
        $csvPath | Should -Exist
        $sumPath | Should -Exist

        $inv = Get-Content -LiteralPath $invPath -Raw | ConvertFrom-Json

        # 1. connections.length == 5; every connection has both account and project scope
        $inv.connections.Count | Should -Be 5
        foreach ($c in $inv.connections) {
            $c.scopes | Should -Contain 'account'
            $c.scopes | Should -Contain 'project:manufacturing-operations-agent'
        }

        # 2. Exactly one duplicateGroup: remotetool|https://mcp.ai.azure.com with members FoundryMCPServerpreview, FoundryMCPServerpreview2
        @($inv.duplicateGroups).Count | Should -Be 1
        $inv.duplicateGroups[0].group | Should -Be 'remotetool|https://mcp.ai.azure.com'
        $inv.duplicateGroups[0].members.Count | Should -Be 2
        $inv.duplicateGroups[0].members | Should -Contain 'FoundryMCPServerpreview'
        $inv.duplicateGroups[0].members | Should -Contain 'FoundryMCPServerpreview2'

        $byName = @{}
        foreach ($c in $inv.connections) { $byName[$c.name] = $c }

        # 3. FoundryMCPServerpreview2 -> Keep (active via agent v11 -> toolbox v5)
        $byName['FoundryMCPServerpreview2'].health | Should -Be 'Connected'
        $byName['FoundryMCPServerpreview2'].disposition | Should -Be 'Keep'
        $byName['FoundryMCPServerpreview2'].references.activeCount | Should -Be 1
        $byName['FoundryMCPServerpreview2'].references.active[0].path | Should -Be 'agent/manufacturing-operations@11 -> toolbox/finance-approvals@5'
        $byName['FoundryMCPServerpreview2'].survivorCandidate | Should -BeNullOrEmpty

        # 4. MicrosoftLearn -> Keep (active via agent v11 -> toolbox v5)
        $byName['MicrosoftLearn'].health | Should -Be 'Connected'
        $byName['MicrosoftLearn'].disposition | Should -Be 'Keep'
        $byName['MicrosoftLearn'].references.activeCount | Should -Be 1
        $byName['MicrosoftLearn'].references.active[0].path | Should -Be 'agent/manufacturing-operations@11 -> toolbox/finance-approvals@5'

        # 5. FoundryMCPServerpreview -> Consolidate, survivorCandidate = FoundryMCPServerpreview2, active = 0, stale[0] = toolbox/finance-approvals@1
        $byName['FoundryMCPServerpreview'].disposition | Should -Be 'Consolidate'
        $byName['FoundryMCPServerpreview'].survivorCandidate | Should -Be 'FoundryMCPServerpreview2'
        @($byName['FoundryMCPServerpreview'].references.active).Count | Should -Be 0
        $byName['FoundryMCPServerpreview'].references.activeCount | Should -Be 0
        $byName['FoundryMCPServerpreview'].references.stale[0].path | Should -BeLike 'toolbox/finance-approvals@1*'

        # 6. WorkIQ -> NotConnected, Retire, active = 0, reason names referencing tool
        $byName['WorkIQ'].health | Should -Be 'NotConnected'
        $byName['WorkIQ'].disposition | Should -Be 'Retire'
        @($byName['WorkIQ'].references.active).Count | Should -Be 0
        $byName['WorkIQ'].references.activeCount | Should -Be 0
        $byName['WorkIQ'].reason | Should -Be 'Not established (OAuth2 consent incomplete); referenced by toolbox/finance-approvals@1 tool work_iq_preview.'

        # 7. manufacturingoperatiof3hgu6 (AppInsights) -> Keep via platform-default rule
        $byName['manufacturingoperatiof3hgu6'].disposition | Should -Be 'Keep'
        $byName['manufacturingoperatiof3hgu6'].references.activeCount | Should -Be 0

        # 8. toolboxes metadata and default != latest warning
        @($inv.toolboxes).Count | Should -Be 1
        $inv.toolboxes[0].defaultVersion | Should -Be '1'
        $inv.toolboxes[0].latestVersion | Should -Be '5'
        @($inv.warnings | Where-Object { $_ -match 'default is v1' -and $_ -match 'latest is v5' }).Count | Should -Be 1

        # 9. headroom.current == 5, afterRetire == 4, afterRetireAndConsolidate == 3, currentRaw == 10
        $inv.headroom.current | Should -Be 5
        $inv.headroom.currentRaw | Should -Be 10
        $inv.headroom.afterRetire | Should -Be 4
        $inv.headroom.afterRetireAndConsolidate | Should -Be 3

        # 10. warnings.Count <= 4 and zero BlocksAnalysis fields; no lastUsed warning
        @($inv.warnings).Count | Should -BeLessOrEqual 4
        @($inv.warnings | Where-Object { $_ -match 'lastUsed' -or $_ -match 'last-used' }).Count | Should -Be 0
        ($inv | ConvertTo-Json -Depth 10) | Should -Not -Match 'BlocksAnalysis'
        ($inv | ConvertTo-Json -Depth 10) | Should -Not -Match '"lastUsed"'
        ($inv | ConvertTo-Json -Depth 10) | Should -Not -Match '"ownerSignOff"'

        # 11. summary.md starts with title, first line after title matches headroom projection, includes project line, ends with required sentence
        $sumLines = @(Get-Content -LiteralPath $sumPath)
        $sumLines[0] | Should -Be "# Connection report: $($script:AcctName)"
        $sumLines[1] | Should -Match '^Headroom: 5/120 .* -> 4 after Retire, 3 after Retire\+Consolidate\.$'
        @($sumLines | Where-Object { $_ -match '^Project manufacturing-operations-agent:' }).Count | Should -Be 1
        $sumLines[-1] | Should -Be 'Read-only run; no resources were modified.'

        # 12. connections.csv has 5 rows, keeps created, contains no lastUsed or ownerSignOff, and uses updated recommendedAction text
        $csvRows = @(Import-Csv -LiteralPath $csvPath)
        $csvRows.Count | Should -Be 5
        $csvCols = @($csvRows[0].PSObject.Properties.Name)
        $csvCols | Should -Not -Contain 'lastUsed'
        $csvCols | Should -Not -Contain 'ownerSignOff'
        $csvCols | Should -Not -Contain 'sourceStorageAccount'
        $csvCols | Should -Not -Contain 'sourceContainer'
        $csvCols | Should -Be @(
            'project', 'Name', 'Category', 'Target', 'AuthType', 'IsDefault', 'Scopes',
            'created', 'ActiveRefs', 'StaleRefs', 'DuplicateGroup', 'Disposition',
            'SurvivorCandidate', 'Reason', 'recommendedAction'
        )
        foreach ($r in $csvRows) {
            $r.project | Should -Not -BeNullOrEmpty
            $r.created | Should -Not -BeNullOrEmpty
            $r.recommendedAction | Should -Not -Match '^Delete'
        }
        ($csvRows | Where-Object Name -eq 'WorkIQ').recommendedAction | Should -Be 'Confirm it is no longer needed, then delete the connection.'
        ($csvRows | Where-Object Name -eq 'FoundryMCPServerpreview').recommendedAction | Should -Be 'Repoint consumers to FoundryMCPServerpreview2, confirm nothing else uses this connection, then delete it.'
        foreach ($legacy in @('coverage.json', 'run.json', 'dependency-paths.csv', 'connection-reference-evidence.csv', 'potential-duplicates.csv', 'search-indexes.csv', 'consolidation-assessment.csv')) {
            (Join-Path $runFolder $legacy) | Should -Not -Exist
        }
    }

    It 'populates historical agent/toolbox stale references when -IncludeHistoricalVersions is set' {
        $outDir = Join-Path $TestDrive 'reports-hist'
        & $script:ScriptPath `
            -SubscriptionId $script:SubId `
            -ResourceGroup  $script:RgName `
            -AccountName    $script:AcctName `
            -OutputPath     $outDir `
            -IncludeHistoricalVersions

        $invPath = Get-ChildItem -Path $outDir -Filter 'inventory.json' -Recurse | Select-Object -First 1 -ExpandProperty FullName
        $inv = Get-Content -LiteralPath $invPath -Raw | ConvertFrom-Json
        $byName = @{}
        foreach ($c in $inv.connections) { $byName[$c.name] = $c }

        $byName['WorkIQ'].references.stale.path | Should -Contain 'toolbox/finance-approvals@1'
        $byName['WorkIQ'].references.stale.path | Should -Contain 'agent/manufacturing-operations@7 -> toolbox/finance-approvals@1'
        $byName['WorkIQ'].references.stale.path | Should -Contain 'agent/manufacturing-operations@8 -> toolbox/finance-approvals@2'
        $byName['FoundryMCPServerpreview'].references.stale.path | Should -Contain 'toolbox/finance-approvals@1'
        $byName['FoundryMCPServerpreview'].references.stale.path | Should -Contain 'agent/manufacturing-operations@7 -> toolbox/finance-approvals@1'
        $byName['MicrosoftLearn'].references.staleCount | Should -Be 1
        $byName['MicrosoftLearn'].references.stale[0].path | Should -Be 'agent/manufacturing-operations@10 -> toolbox/finance-approvals@4'
    }

    It 'prints GET endpoints and makes no REST calls when -DryRun is specified' {
        $output = & $script:ScriptPath `
            -SubscriptionId $script:SubId `
            -ResourceGroup  $script:RgName `
            -AccountName    $script:AcctName `
            -DryRun
        $output.Count | Should -BeGreaterOrEqual 8
        $output[0] | Should -Match '^GET https://management\.azure\.com/'
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
    }

    It 'skips non-prompt agents and records one warning per skipped agent' {
        $conn = @(Merge-LogicalConnections -RawConnections @(
            [pscustomobject]@{
                Id = "$($script:AccountId)/connections/c1"; Scope = 'account'; Project = ''
                Name = 'c1'; Category = 'RemoteTool'; Target = 'https://mcp.example.com'; AuthType = 'None'
                IsDefault = $false; Created = '2026-11-11T00:00:00Z'
            }
        ))
        $conn[0].project | Should -Be 'account (shared)'
        $projData = @([pscustomobject]@{
            Project   = 'p1'
            Toolboxes = @()
            Agents    = @(
                [pscustomobject]@{
                    name        = 'hosted-workflow-agent'
                    versionList = @(
                        [pscustomobject]@{
                            version    = '1'
                            draft      = $false
                            definition = [pscustomobject]@{ kind = 'hosted'; tools = @([pscustomobject]@{ type = 'mcp'; name = 'c1'; project_connection_id = 'c1' }) }
                        }
                    )
                }
            )
        })
        $res = Resolve-ConnectionReferences -Connections $conn -ProjectsData $projData
        $res.Connections[0].references.activeCount | Should -Be 0
        @($res.Warnings | Where-Object { $_ -match 'hosted-workflow-agent' }).Count | Should -Be 1
    }

    It 'fails if any request uses a method other than GET, writes delete normally, and loads REST helpers from HygieneCommon.ps1' {
        $rawScript = Get-Content -LiteralPath $script:ScriptPath -Raw
        $rawScript | Should -Not -Match "'de'\s*\+\s*'lete'"
        $rawScript | Should -Not -Match 'function\s+(Invoke-HygieneRest|Get-HygienePagedList)\b'
        $rawScript | Should -Match "\.\s*\(Join-Path\s+\`$PSScriptRoot\s+'HygieneCommon\.ps1'\)"

        $outDir = Join-Path $TestDrive 'reports-get-only'
        & $script:ScriptPath `
            -SubscriptionId $script:SubId `
            -ResourceGroup  $script:RgName `
            -AccountName    $script:AcctName `
            -OutputPath     $outDir
        Should -Invoke Invoke-RestMethod -ParameterFilter { $Method -ne 'Get' } -Times 0 -Exactly

        # Compare against saved Part 1 baseline output for conn-fx1 (CSV and JSON unchanged)
        $curFolder = (Get-ChildItem -Directory -Path (Join-Path $outDir 'connections') | Select-Object -First 1).FullName
        $getNormHash = {
            param([string]$p)
            $raw = (Get-Content -LiteralPath $p -Raw) -replace '"timestampUtc":\s*"[^"]+"', '"timestampUtc": "<ts>"' -replace "`r`n", "`n"
            ([System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($raw)))).Replace('-', '')
        }
        (& $getNormHash (Join-Path $curFolder 'connections.csv')) | Should -Be 'DB98F42AB41E2295DE2506E4C24EA05C04C103522A1E7A3069F6218140B4CFEF'
        (& $getNormHash (Join-Path $curFolder 'inventory.json'))  | Should -Be 'EA8D7DEFFFDE24E414B5AE87D34DBC9C0878B8770DEA1C4F660A431221458A10'
    }

    It 'follows nextLink and @odata.nextLink in Get-HygienePagedList from HygieneCommon.ps1' {
        $commonPath = Join-Path $PSScriptRoot '..\HygieneCommon.ps1'
        Test-Path -LiteralPath $commonPath | Should -BeTrue
        . $commonPath
        Mock Invoke-RestMethod {
            switch ($Uri) {
                'https://example.com/items?page=1' {
                    return [pscustomobject]@{
                        value             = @([pscustomobject]@{ name = 'item-1' })
                        '@odata.nextLink' = 'https://example.com/items?page=2'
                    }
                }
                'https://example.com/items?page=2' {
                    return [pscustomobject]@{
                        value    = @([pscustomobject]@{ name = 'item-2' })
                        nextLink = '/items?page=3'
                    }
                }
                'https://example.com/items?page=3' {
                    return [pscustomobject]@{
                        value = @([pscustomobject]@{ name = 'item-3' })
                    }
                }
                default { throw "Unexpected URI: $Uri" }
            }
        }
        $items = @(Get-HygienePagedList -Uri 'https://example.com/items?page=1' -ResourceUrl 'https://management.azure.com/')
        $items.Count | Should -Be 3
        @($items.name) | Should -Be @('item-1', 'item-2', 'item-3')
        Should -Invoke Invoke-RestMethod -ParameterFilter { $Method -ne 'Get' } -Times 0 -Exactly
    }

    It 'isolates project failures to Review only for affected project connections and sorts rows by project' {
        $conn1 = [pscustomobject]@{
            Id = "$($script:AccountId)/projects/p2/connections/c2"; Scope = 'project:p2'; Project = 'p2'
            Name = 'c2'; Category = 'CustomKeys'; Target = 'https://b.example.com'; AuthType = 'ApiKey'
            IsDefault = $false; Created = '2026-11-11T00:00:00Z'
        }
        $conn2 = [pscustomobject]@{
            Id = "$($script:AccountId)/projects/p1/connections/c1"; Scope = 'project:p1'; Project = 'p1'
            Name = 'c1'; Category = 'CustomKeys'; Target = 'https://a.example.com'; AuthType = 'ApiKey'
            IsDefault = $false; Created = '2026-11-11T00:00:00Z'
        }
        $logical = Merge-LogicalConnections -RawConnections @($conn1, $conn2)
        $disp = Set-ConnectionDispositions -Connections $logical -FailedProjects @('p1') -ConnectionLimit 120 -RawCount 2
        $disp.Connections[0].project | Should -Be 'p1'
        $disp.Connections[1].project | Should -Be 'p2'
        ($disp.Connections | Where-Object name -eq 'c1').disposition | Should -Be 'Review'
        ($disp.Connections | Where-Object name -eq 'c2').disposition | Should -Be 'Retire'
        ($disp.Connections | Where-Object name -eq 'c2').recommendedAction | Should -Be 'Confirm it is no longer needed, then delete the connection.'
        $disp.Headroom.afterRetire | Should -Be 1
    }
}

Describe 'Acceptance test: 2026-11-24 amendment fixtures and subscription scan' {
    BeforeAll {
        $script:AmendDir   = Join-Path $PSScriptRoot 'fixtures\amendment-2026-11-24'
        $script:ScanScript = Join-Path $PSScriptRoot '..\Invoke-FoundryHygieneScan.ps1'
        $script:SearchScript = Join-Path $PSScriptRoot '..\Get-SearchKnowledgeLeftovers.ps1'
        $global:AmendFx = @{
            Account      = Get-Content -LiteralPath (Join-Path $script:AmendDir 'arm-account-manufacturing-operation-resource.json') -Raw | ConvertFrom-Json
            Projects     = Get-Content -LiteralPath (Join-Path $script:AmendDir 'arm-projects-manufacturing-operation-resource.json') -Raw | ConvertFrom-Json
            AcctConns    = Get-Content -LiteralPath (Join-Path $script:AmendDir 'arm-connections-account.json') -Raw | ConvertFrom-Json
            ProjConns    = Get-Content -LiteralPath (Join-Path $script:AmendDir 'arm-connections-project.json') -Raw | ConvertFrom-Json
            SubAccounts  = Get-Content -LiteralPath (Join-Path $script:AmendDir 'subscription-cognitiveservices-accounts.json') -Raw | ConvertFrom-Json
            SubSearch    = Get-Content -LiteralPath (Join-Path $script:AmendDir 'subscription-search-services.json') -Raw | ConvertFrom-Json
            SearchKbs    = Get-Content -LiteralPath (Join-Path $script:AmendDir 'search-knowledgebases.json') -Raw | ConvertFrom-Json
            SearchKss    = Get-Content -LiteralPath (Join-Path $script:AmendDir 'search-knowledgesources.json') -Raw | ConvertFrom-Json
            SearchIdxs   = Get-Content -LiteralPath (Join-Path $script:AmendDir 'search-indexes.json') -Raw | ConvertFrom-Json
            SearchIdxrs  = Get-Content -LiteralPath (Join-Path $script:AmendDir 'search-indexers.json') -Raw | ConvertFrom-Json
            SearchDss    = Get-Content -LiteralPath (Join-Path $script:AmendDir 'search-datasources.json') -Raw | ConvertFrom-Json
            SearchSks    = Get-Content -LiteralPath (Join-Path $script:AmendDir 'search-skillsets.json') -Raw | ConvertFrom-Json
        }
    }

    AfterAll {
        Remove-Variable -Name AmendFx -Scope Global -ErrorAction SilentlyContinue
    }

    It 'validates connection report against Step 1 amendment fixtures (project, owner confirmation actions, created, lastUsed, folder & title)' {
        Mock Get-AzAccessToken {
            [pscustomobject]@{ Token = (ConvertTo-SecureString 'mock-token' -AsPlainText -Force) }
        }
        Mock Invoke-RestMethod {
            $fx = $global:AmendFx
            switch -Regex ($Uri) {
                '/accounts/manufacturing-operation-resource\?api-version=2025-06-01$' { return $fx.Account }
                '/accounts/manufacturing-operation-resource/projects\?api-version=2025-06-01$' { return $fx.Projects }
                '/accounts/manufacturing-operation-resource/connections\?api-version=2025-06-01$' { return $fx.AcctConns }
                '/projects/manufacturing-operations-agent/connections\?api-version=2025-06-01$' { return $fx.ProjConns }
                'services\.ai\.azure\.com/api/projects/manufacturing-operations-agent/toolboxes' { throw 'Response status code does not indicate success: 403 (Forbidden).' }
                default { throw "Unexpected URI: $Uri" }
            }
        }

        $sharedOut = Join-Path $TestDrive 'shared-out'
        & $script:ScriptPath `
            -SubscriptionId '06aff4fa-8d27-4a9e-81df-83d3d7b2573f' `
            -ResourceGroup  'rg-manufacturing-op-agent' `
            -AccountName    'manufacturing-operation-resource' `
            -OutputPath     $sharedOut

        $connFolders = @(Get-ChildItem -Directory -Path (Join-Path $sharedOut 'connections') -Filter 'manufacturing-operation-resource-*' -ErrorAction SilentlyContinue)
        $connFolders.Count | Should -Be 1
        $connFolder = $connFolders[0].FullName

        $csvRows = @(Import-Csv -LiteralPath (Join-Path $connFolder 'connections.csv'))
        $csvRows.Count | Should -Be 7
        $csvCols = @($csvRows[0].PSObject.Properties.Name)
        $csvCols | Should -Not -Contain 'lastUsed'
        $csvCols | Should -Not -Contain 'ownerSignOff'
        foreach ($row in $csvRows) {
            $row.project | Should -Be 'manufacturing-operations-agent'
            $row.created | Should -Not -BeNullOrEmpty
            $row.recommendedAction | Should -Not -Match '^Delete'
        }

        $workIqRow = $csvRows | Where-Object Name -eq 'WorkIQ'
        $workIqRow.Disposition | Should -Be 'Retire'
        $workIqRow.recommendedAction | Should -Be 'Confirm it is no longer needed, then delete the connection.'

        $inv = Get-Content -LiteralPath (Join-Path $connFolder 'inventory.json') -Raw | ConvertFrom-Json
        @($inv.warnings | Where-Object { $_ -match 'lastUsed' -or $_ -match 'last-used' }).Count | Should -Be 0

        $getNormHash = {
            param([string]$p)
            $raw = (Get-Content -LiteralPath $p -Raw) -replace '"timestampUtc":\s*"[^"]+"', '"timestampUtc": "<ts>"' -replace "`r`n", "`n"
            ([System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($raw)))).Replace('-', '')
        }
        (& $getNormHash (Join-Path $connFolder 'connections.csv')) | Should -Be '61FC5A16487FE708F47198895686939CF85B888954A1760DC3BCEA6BF52E1EF1'
        (& $getNormHash (Join-Path $connFolder 'inventory.json'))  | Should -Be '3F66AC6D8BE9E482E2FB5A24B42AF6B9CC26C944F5491F967D430B3D59CEB09A'

        $sumLines = @(Get-Content -LiteralPath (Join-Path $connFolder 'summary.md'))
        $sumLines[0] | Should -Be '# Connection report: manufacturing-operation-resource'
    }

    It 'writes under connections/ and knowledge-base/ when run alone, and supports -ReportFolder' {
        Mock Get-AzAccessToken {
            [pscustomobject]@{ Token = (ConvertTo-SecureString 'mock-token' -AsPlainText -Force) }
        }
        Mock Invoke-RestMethod {
            $fx = $global:AmendFx
            switch -Regex ($Uri) {
                '/accounts/manufacturing-operation-resource\?api-version=2025-06-01$' { return $fx.Account }
                '/accounts/manufacturing-operation-resource/projects\?api-version=2025-06-01$' { return $fx.Projects }
                '/accounts/manufacturing-operation-resource/connections\?api-version=2025-06-01$' { return $fx.AcctConns }
                '/projects/manufacturing-operations-agent/connections\?api-version=2025-06-01$' { return $fx.ProjConns }
                'services\.ai\.azure\.com/api/projects/' { throw '403 Forbidden' }
                '/knowledgebases\?api-version=2026-04-01$' { return $fx.SearchKbs }
                '/knowledgesources\?api-version=2026-04-01$' { return $fx.SearchKss }
                '/indexes\?\$select=name&api-version=2026-04-01$' { return $fx.SearchIdxs }
                '/indexers\?api-version=2026-04-01$' { return $fx.SearchIdxrs }
                '/datasources\?api-version=2026-04-01$' { return $fx.SearchDss }
                '/skillsets\?api-version=2026-04-01$' { return $fx.SearchSks }
                default { throw "Unexpected URI: $Uri" }
            }
        }

        $sameOut = Join-Path $TestDrive 'both-scripts-out'
        & $script:ScriptPath `
            -SubscriptionId '06aff4fa-8d27-4a9e-81df-83d3d7b2573f' `
            -ResourceGroup  'rg-manufacturing-op-agent' `
            -AccountName    'manufacturing-operation-resource' `
            -OutputPath     $sameOut
        & $script:SearchScript `
            -SearchServiceName 'manufacturing-operations-agent-srch-n3jw' `
            -OutputPath        $sameOut

        @(Get-ChildItem -Directory -Path (Join-Path $sameOut 'connections') -Filter 'manufacturing-operation-resource-*' -ErrorAction SilentlyContinue).Count | Should -Be 1
        @(Get-ChildItem -Directory -Path (Join-Path $sameOut 'knowledge-base') -Filter 'manufacturing-operations-agent-srch-n3jw-*' -ErrorAction SilentlyContinue).Count | Should -Be 1

        $customConnDir = Join-Path $TestDrive 'custom-conn-folder'
        & $script:ScriptPath `
            -SubscriptionId '06aff4fa-8d27-4a9e-81df-83d3d7b2573f' `
            -ResourceGroup  'rg-manufacturing-op-agent' `
            -AccountName    'manufacturing-operation-resource' `
            -ReportFolder   $customConnDir
        (Join-Path $customConnDir 'inventory.json') | Should -Exist
        (Join-Path $customConnDir 'connections.csv') | Should -Exist
        (Join-Path $customConnDir 'summary.md') | Should -Exist
    }

    It 'shows only projects with actionable rows and caps a 50-row action table at 20 rows followed by +30 more in the CSV' {
        $acctName = 'foundry-sample-account'
        $rgName = 'rg-foundry-hygiene'
        $acctId = "/subscriptions/$($script:SubId)/resourceGroups/$rgName/providers/Microsoft.CognitiveServices/accounts/$acctName"
        Mock Get-AzAccessToken {
            [pscustomobject]@{ Token = (ConvertTo-SecureString 'mock-token' -AsPlainText -Force) }
        }
        $p1Conns = @(
            foreach ($i in 1..50) {
                $name = ('unused-conn-{0:D2}' -f $i)
                [pscustomobject]@{
                    id         = "$acctId/projects/proj-actionable/connections/$name"
                    name       = $name
                    properties = [pscustomobject]@{
                        category    = 'CustomKeys'
                        target      = "https://api-$i.example.com"
                        authType    = 'ApiKey'
                        isDefault   = $false
                        createdDate = '2026-11-11T00:00:00Z'
                    }
                }
            }
        )
        $p2Conns = @(
            [pscustomobject]@{
                id         = "$acctId/projects/proj-keep-only/connections/default-aoai"
                name       = 'default-aoai'
                properties = [pscustomobject]@{
                    category    = 'AzureOpenAI'
                    target      = 'https://aoai.openai.azure.com'
                    authType    = 'AAD'
                    isDefault   = $true
                    createdDate = '2026-11-11T00:00:00Z'
                }
            }
        )
        Mock Invoke-RestMethod {
            switch -Regex ($Uri) {
                '/accounts/foundry-sample-account\?api-version=2025-06-01$' {
                    return [pscustomobject]@{ id = $acctId; name = $acctName; kind = 'AIServices'; properties = [pscustomobject]@{ customSubDomainName = $acctName } }
                }
                '/accounts/foundry-sample-account/projects\?api-version=2025-06-01$' {
                    return [pscustomobject]@{ value = @([pscustomobject]@{ name = 'proj-actionable' }, [pscustomobject]@{ name = 'proj-keep-only' }) }
                }
                '/accounts/foundry-sample-account/connections\?api-version=2025-06-01$' {
                    return [pscustomobject]@{ value = @() }
                }
                '/projects/proj-actionable/connections\?api-version=2025-06-01$' {
                    return [pscustomobject]@{ value = $p1Conns }
                }
                '/projects/proj-keep-only/connections\?api-version=2025-06-01$' {
                    return [pscustomobject]@{ value = $p2Conns }
                }
                '/toolboxes\?api-version=v1' { return [pscustomobject]@{ data = @(); has_more = $false } }
                '/agents\?api-version=v1' { return [pscustomobject]@{ data = @(); has_more = $false } }
                default { throw "Unexpected URI: $Uri" }
            }
        }
        $repDir = Join-Path $TestDrive 'cap-conn-50'
        & $script:ScriptPath -SubscriptionId $script:SubId -ResourceGroup $rgName -AccountName $acctName -ReportFolder $repDir
        $sumLines = @(Get-Content -LiteralPath (Join-Path $repDir 'summary.md'))
        $sumLines[0] | Should -Be "# Connection report: $acctName"
        @($sumLines | Where-Object { $_ -match '^Project proj-actionable:' }).Count | Should -Be 1
        @($sumLines | Where-Object { $_ -match '^Project proj-keep-only:' }).Count | Should -Be 0
        $tableDataRows = @($sumLines | Where-Object { $_ -match '^\|\s*proj-actionable\s*\|' })
        $tableDataRows.Count | Should -Be 20
        $sumLines | Should -Contain '+30 more in the CSV'
    }

    It 'runs subscription scan, continues after one account fails, lists failed/skipped resources, places per-resource folders inside scan-utc, and has no total across accounts' {
        $script:ScanScript | Should -Exist

        Mock Get-AzAccessToken {
            [pscustomobject]@{ Token = (ConvertTo-SecureString 'mock-token' -AsPlainText -Force) }
        }
        Mock Get-Module {
            @([pscustomobject]@{ Name = 'Az.Accounts' })
        }
        Mock Get-AzContext {
            [pscustomobject]@{
                Account      = [pscustomobject]@{ Id = 'user@contoso.com' }
                Subscription = [pscustomobject]@{ Id = '06aff4fa-8d27-4a9e-81df-83d3d7b2573f'; Name = 'Contoso-Sub' }
            }
        }
        Mock Get-AzSubscription {
            @([pscustomobject]@{ Id = '06aff4fa-8d27-4a9e-81df-83d3d7b2573f'; Name = 'Contoso-Sub' })
        }
        Mock Read-Host {
            throw 'Read-Host must not be called when -SubscriptionId is provided'
        }
        Mock Invoke-RestMethod {
            $fx = $global:AmendFx
            switch -Regex ($Uri) {
                '/providers/Microsoft\.CognitiveServices/accounts\?api-version=2025-06-01$' { return $fx.SubAccounts }
                '/providers/Microsoft\.Search/searchServices\?api-version=2025-05-01$' { return $fx.SubSearch }
                '/accounts/tblackston-6132-micront-resource\?api-version=2025-06-01$' { throw 'Simulated ARM failure on tblackston-6132-micront-resource' }
                '/accounts/manufacturing-operation-resource\?api-version=2025-06-01$' { return $fx.Account }
                '/accounts/manufacturing-operation-resource/projects\?api-version=2025-06-01$' { return $fx.Projects }
                '/accounts/manufacturing-operation-resource/connections\?api-version=2025-06-01$' { return $fx.AcctConns }
                '/projects/manufacturing-operations-agent/connections\?api-version=2025-06-01$' { return $fx.ProjConns }
                'manufacturing-operation-resource\.services\.ai\.azure\.com/api/projects/' { throw '403 Forbidden' }
                '/knowledgebases\?api-version=2026-04-01$' { return $fx.SearchKbs }
                '/knowledgesources\?api-version=2026-04-01$' { return $fx.SearchKss }
                '/indexes\?\$select=name&api-version=2026-04-01$' { return $fx.SearchIdxs }
                '/indexers\?api-version=2026-04-01$' { return $fx.SearchIdxrs }
                '/datasources\?api-version=2026-04-01$' { return $fx.SearchDss }
                '/skillsets\?api-version=2026-04-01$' { return $fx.SearchSks }
                default { throw "Unexpected URI in scan test: $Uri" }
            }
        }

        $scanRoot = Join-Path $TestDrive 'scan-out'
        $scanOutput = @(& $script:ScanScript -SubscriptionId '06aff4fa-8d27-4a9e-81df-83d3d7b2573f' -OutputPath $scanRoot)
        Should -Invoke Read-Host -Times 0

        ($scanOutput -join "`n") | Should -Match ([regex]::Escape('This scan only reads. It does not change or delete anything.'))
        ($scanOutput -join "`n") | Should -Match 'Scanning account \d+ of \d+: manufacturing-operation-resource'
        ($scanOutput -join "`n") | Should -Match 'Open this file first\.'

        $scanDirs = @(Get-ChildItem -Directory -Path $scanRoot -Filter 'scan-*')
        $scanDirs.Count | Should -Be 1
        $scanFolder = $scanDirs[0].FullName

        $connAcctDir = Join-Path $scanFolder 'connections' 'manufacturing-operation-resource'
        $kbSrchDir   = Join-Path $scanFolder 'knowledge-base' 'manufacturing-operations-agent-srch-n3jw'
        (Join-Path $connAcctDir 'inventory.json') | Should -Exist
        (Join-Path $connAcctDir 'connections.csv') | Should -Exist
        (Join-Path $connAcctDir 'summary.md') | Should -Exist
        (Join-Path $kbSrchDir 'leftovers.json') | Should -Exist
        (Join-Path $kbSrchDir 'leftovers.csv') | Should -Exist
        (Join-Path $kbSrchDir 'summary.md') | Should -Exist

        $scanSumPath = Join-Path $scanFolder 'scan-summary.md'
        $scanSumPath | Should -Exist
        $scanSumText = Get-Content -LiteralPath $scanSumPath -Raw
        $scanSumText | Should -Match 'Reports run: Connections, KnowledgeBase\. Not run: none\.'
        $scanSumText | Should -Match 'Contoso-Sub'
        $scanSumText | Should -Match '## How to read this report'
        $scanSumText | Should -Match 'Keep: used by a current agent or toolbox, or a platform default\.'
        $scanSumText | Should -Match 'Consolidate: duplicates another connection to the same target\. The report names the one to keep\.'
        $scanSumText | Should -Match 'Retire: nothing current uses it, or the connection was never completed\.'
        $scanSumText | Should -Match 'Review: the scan could not read enough to decide\.'
        $scanSumText | Should -Match 'In use: the knowledge source is attached to a knowledge base\.'
        $scanSumText | Should -Match 'Leftover: the knowledge source is not attached to any knowledge base\. This does not prove that nothing else queries its index\.'
        $scanSumText | Should -Match 'manufacturing-operation-resource'
        $scanSumText | Should -Match 'manufacturing-operations-agent-srch-n3jw'
        $scanSumText | Should -Match 'tblackston-6132-micront-resource.*Failed'
        $scanSumText | Should -Match 'inside that network'
        $scanSumText | Should -Not -Match '(?i)total headroom|combined headroom|240'
    }

    It 'prints fix command, exits non-zero, and makes no Azure call when a prerequisite check fails' {
        $azureCalled = $false
        Mock Get-AzAccessToken { $script:azureCalled = $true; throw 'Should not call Azure' }
        Mock Invoke-RestMethod { $script:azureCalled = $true; throw 'Should not call Azure' }

        # 1. PowerShell < 7
        Mock Get-HygienePSMajorVersion { 5 }
        $outPs = @(& $script:ScanScript -SubscriptionId '06aff4fa-8d27-4a9e-81df-83d3d7b2573f' -OutputPath (Join-Path $TestDrive 'fail-ps'))
        $LASTEXITCODE | Should -Not -Be 0
        ($outPs -join "`n") | Should -Match 'PowerShell 7'
        ($outPs -join "`n") | Should -Match 'winget install'
        Should -Invoke Invoke-RestMethod -Times 0

        # 2. Az.Accounts missing
        Mock Get-HygienePSMajorVersion { 7 }
        Mock Get-Module { $null }
        $outMod = @(& $script:ScanScript -SubscriptionId '06aff4fa-8d27-4a9e-81df-83d3d7b2573f' -OutputPath (Join-Path $TestDrive 'fail-mod'))
        $LASTEXITCODE | Should -Not -Be 0
        ($outMod -join "`n") | Should -Match 'Az\.Accounts'
        ($outMod -join "`n") | Should -Match 'Install-Module -Name Az\.Accounts'
        Should -Invoke Invoke-RestMethod -Times 0

        # 3. Not signed in
        Mock Get-Module { @([pscustomobject]@{ Name = 'Az.Accounts' }) }
        Mock Get-AzContext { $null }
        $outCtx = @(& $script:ScanScript -SubscriptionId '06aff4fa-8d27-4a9e-81df-83d3d7b2573f' -OutputPath (Join-Path $TestDrive 'fail-ctx'))
        $LASTEXITCODE | Should -Not -Be 0
        ($outCtx -join "`n") | Should -Match 'Connect-AzAccount'
        Should -Invoke Invoke-RestMethod -Times 0
    }

    It 'runs only selected -Report type, makes no requests to the unselected service type, creates no unselected folder, and marks unselected as not run with no zero counts' {
        Mock Get-AzAccessToken {
            [pscustomobject]@{ Token = (ConvertTo-SecureString 'mock-token' -AsPlainText -Force) }
        }
        Mock Get-Module {
            @([pscustomobject]@{ Name = 'Az.Accounts' })
        }
        Mock Get-AzContext {
            [pscustomobject]@{
                Account      = [pscustomobject]@{ Id = 'user@contoso.com' }
                Subscription = [pscustomobject]@{ Id = '06aff4fa-8d27-4a9e-81df-83d3d7b2573f'; Name = 'Contoso-Sub' }
            }
        }
        Mock Get-AzSubscription {
            @([pscustomobject]@{ Id = '06aff4fa-8d27-4a9e-81df-83d3d7b2573f'; Name = 'Contoso-Sub' })
        }

        # Run 1: -Report Connections
        $calledSearch = $false
        Mock Invoke-RestMethod {
            $fx = $global:AmendFx
            if ($Uri -match 'Microsoft\.Search|\.search\.windows\.net') {
                $calledSearch = $true
                throw "Search endpoint must not be called when -Report Connections is used: $Uri"
            }
            switch -Regex ($Uri) {
                '/providers/Microsoft\.CognitiveServices/accounts\?api-version=2025-06-01$' { return $fx.SubAccounts }
                '/accounts/tblackston-6132-micront-resource\?api-version=2025-06-01$' { throw 'Simulated ARM failure on tblackston-6132-micront-resource' }
                '/accounts/manufacturing-operation-resource\?api-version=2025-06-01$' { return $fx.Account }
                '/accounts/manufacturing-operation-resource/projects\?api-version=2025-06-01$' { return $fx.Projects }
                '/accounts/manufacturing-operation-resource/connections\?api-version=2025-06-01$' { return $fx.AcctConns }
                '/projects/manufacturing-operations-agent/connections\?api-version=2025-06-01$' { return $fx.ProjConns }
                'manufacturing-operation-resource\.services\.ai\.azure\.com/api/projects/' { throw '403 Forbidden' }
                default { throw "Unexpected URI in Connections-only scan: $Uri" }
            }
        }

        $connOnlyOut = Join-Path $TestDrive 'scan-conn-only'
        & $script:ScanScript -SubscriptionId '06aff4fa-8d27-4a9e-81df-83d3d7b2573f' -OutputPath $connOnlyOut -Report Connections -ConnectionLimit 100
        $calledSearch | Should -BeFalse
        $connScanDir = @(Get-ChildItem -Directory -Path $connOnlyOut -Filter 'scan-*')[0].FullName
        (Join-Path $connScanDir 'connections') | Should -Exist
        (Join-Path $connScanDir 'knowledge-base') | Should -Not -Exist
        $connInv = Get-Content -LiteralPath (Join-Path $connScanDir 'connections' 'manufacturing-operation-resource' 'inventory.json') -Raw | ConvertFrom-Json
        $connInv.headroom.limit | Should -Be 100
        $connSumText = Get-Content -LiteralPath (Join-Path $connScanDir 'scan-summary.md') -Raw
        $connSumText | Should -Match 'Reports run: Connections\. Not run: KnowledgeBase\.'
        $connSumText | Should -Match 'Knowledge base: not run \(not selected\)\.'
        $connSumText | Should -Not -Match 'leftover knowledge sources'

        # Run 2: -Report KnowledgeBase
        $calledFoundry = $false
        Mock Invoke-RestMethod {
            $fx = $global:AmendFx
            if ($Uri -match 'Microsoft\.CognitiveServices|\.services\.ai\.azure\.com') {
                $calledFoundry = $true
                throw "Foundry endpoint must not be called when -Report KnowledgeBase is used: $Uri"
            }
            switch -Regex ($Uri) {
                '/providers/Microsoft\.Search/searchServices\?api-version=2025-05-01$' { return $fx.SubSearch }
                '/knowledgebases\?api-version=2026-04-01$' { return $fx.SearchKbs }
                '/knowledgesources\?api-version=2026-04-01$' { return $fx.SearchKss }
                '/indexes\?\$select=name&api-version=2026-04-01$' { return $fx.SearchIdxs }
                '/indexers\?api-version=2026-04-01$' { return $fx.SearchIdxrs }
                '/datasources\?api-version=2026-04-01$' { return $fx.SearchDss }
                '/skillsets\?api-version=2026-04-01$' { return $fx.SearchSks }
                default { throw "Unexpected URI in KnowledgeBase-only scan: $Uri" }
            }
        }

        $kbOnlyOut = Join-Path $TestDrive 'scan-kb-only'
        & $script:ScanScript -SubscriptionId '06aff4fa-8d27-4a9e-81df-83d3d7b2573f' -OutputPath $kbOnlyOut -Report KnowledgeBase
        $calledFoundry | Should -BeFalse
        $kbScanDir = @(Get-ChildItem -Directory -Path $kbOnlyOut -Filter 'scan-*')[0].FullName
        (Join-Path $kbScanDir 'knowledge-base') | Should -Exist
        (Join-Path $kbScanDir 'connections') | Should -Not -Exist
        $kbSumText = Get-Content -LiteralPath (Join-Path $kbScanDir 'scan-summary.md') -Raw
        $kbSumText | Should -Match 'Reports run: KnowledgeBase\. Not run: Connections\.'
        $kbSumText | Should -Match 'Connections: not run \(not selected\)\.'
        $kbSumText | Should -Not -Match 'connections now'
    }

    It 'auto-selects when only one subscription exists and prompts for subscription and report choice when omitted' {
        Mock Get-AzAccessToken {
            [pscustomobject]@{ Token = (ConvertTo-SecureString 'mock-token' -AsPlainText -Force) }
        }
        Mock Get-Module {
            @([pscustomobject]@{ Name = 'Az.Accounts' })
        }
        Mock Get-AzContext {
            [pscustomobject]@{
                Account      = [pscustomobject]@{ Id = 'user@contoso.com' }
                Subscription = [pscustomobject]@{ Id = '06aff4fa-8d27-4a9e-81df-83d3d7b2573f'; Name = 'Contoso-Sub' }
            }
        }
        Mock Get-AzSubscription {
            @(
                [pscustomobject]@{ Id = '00000000-0000-0000-0000-000000000099'; Name = 'Other-Sub' },
                [pscustomobject]@{ Id = '06aff4fa-8d27-4a9e-81df-83d3d7b2573f'; Name = 'Contoso-Sub' }
            )
        }
        $global:promptIdx = 0
        Mock Read-Host {
            $global:promptIdx++
            if ($global:promptIdx -eq 1) { return '2' }
            return '3'
        }
        Mock Invoke-RestMethod {
            $fx = $global:AmendFx
            switch -Regex ($Uri) {
                '/providers/Microsoft\.Search/searchServices\?api-version=2025-05-01$' { return $fx.SubSearch }
                '/knowledgebases\?api-version=2026-04-01$' { return $fx.SearchKbs }
                '/knowledgesources\?api-version=2026-04-01$' { return $fx.SearchKss }
                '/indexes\?\$select=name&api-version=2026-04-01$' { return $fx.SearchIdxs }
                '/indexers\?api-version=2026-04-01$' { return $fx.SearchIdxrs }
                '/datasources\?api-version=2026-04-01$' { return $fx.SearchDss }
                '/skillsets\?api-version=2026-04-01$' { return $fx.SearchSks }
                default { throw "Unexpected URI in interactive scan: $Uri" }
            }
        }
        $interOut = Join-Path $TestDrive 'scan-interactive'
        $outLines = @(& $script:ScanScript -OutputPath $interOut)
        ($outLines -join "`n") | Should -Match '1\) Other-Sub'
        ($outLines -join "`n") | Should -Match '2\) Contoso-Sub'
        Should -Invoke Read-Host -Times 2

        # Single subscription auto-select (only prompts for report choice)
        Mock Get-AzSubscription {
            @([pscustomobject]@{ Id = '06aff4fa-8d27-4a9e-81df-83d3d7b2573f'; Name = 'Contoso-Sub' })
        }
        Mock Read-Host { return '3' }
        $singleOut = Join-Path $TestDrive 'scan-single-sub'
        $singleLines = @(& $script:ScanScript -OutputPath $singleOut)
        ($singleLines -join "`n") | Should -Match 'Using only available subscription: Contoso-Sub'
        Remove-Variable -Name promptIdx -Scope Global -ErrorAction SilentlyContinue
    }
}
