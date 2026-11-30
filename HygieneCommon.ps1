function Get-HygienePSMajorVersion {
    return [int]$PSVersionTable.PSVersion.Major
}

function Invoke-HygieneRest {
    param(
        [Parameter(Mandatory)]
        [string] $Uri,
        [Parameter(Mandatory)]
        [string] $ResourceUrl
    )
    foreach ($attempt in 0..3) {
        $rawTok = (Get-AzAccessToken -ResourceUrl $ResourceUrl -AsSecureString).Token
        if ($rawTok -is [securestring]) {
            $tok = $rawTok
        } else {
            $tok = ConvertTo-SecureString ([string]$rawTok) -AsPlainText -Force
        }
        try {
            return Invoke-RestMethod -Uri $Uri -Method Get -Authentication Bearer -Token $tok -TimeoutSec 60 -ErrorAction Stop
        } catch {
            $status = 0
            if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) {
                $status = [int]$_.Exception.Response.StatusCode
            }
            if ($status -in @(429, 500, 502, 503, 504) -and $attempt -lt 3) {
                Start-Sleep -Seconds ([math]::Pow(2, $attempt + 1))
                continue
            }
            throw
        }
    }
}

function Get-HygienePagedList {
    param(
        [Parameter(Mandatory)]
        [string] $Uri,
        [Parameter(Mandatory)]
        [string] $ResourceUrl,
        [string] $Field = 'value'
    )
    $items = [System.Collections.Generic.List[object]]::new()
    $next = $Uri
    while ($next) {
        $page = Invoke-HygieneRest -Uri $next -ResourceUrl $ResourceUrl
        $pageItems = @()
        if ($null -ne $page -and $page.PSObject.Properties[$Field]) {
            $pageItems = @($page.$Field)
        }
        foreach ($it in $pageItems) {
            if ($null -ne $it) {
                $items.Add($it)
            }
        }
        if ($Field -eq 'value' -and $null -ne $page -and $page.PSObject.Properties['nextLink'] -and $page.nextLink) {
            $next = [uri]::new([uri]$Uri, [string]$page.nextLink).AbsoluteUri
        } elseif ($Field -eq 'value' -and $null -ne $page -and $page.PSObject.Properties['@odata.nextLink'] -and $page.'@odata.nextLink') {
            $next = [uri]::new([uri]$Uri, [string]$page.'@odata.nextLink').AbsoluteUri
        } elseif ($Field -eq 'data' -and $null -ne $page -and $page.PSObject.Properties['has_more'] -and $page.has_more -and $page.PSObject.Properties['last_id'] -and $page.last_id) {
            $next = "$Uri&after=$([uri]::EscapeDataString([string]$page.last_id))"
        } else {
            $next = $null
        }
    }
    return $items.ToArray()
}

function Format-HygieneActionTable {
    param(
        [Parameter(Mandatory)]
        [string[]] $HeaderLines,
        [AllowEmptyCollection()]
        [string[]] $RowLines = @(),
        [Parameter(Mandatory)]
        [string] $EmptyRow
    )
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($h in $HeaderLines) {
        $out.Add($h)
    }
    if (-not $RowLines -or $RowLines.Count -eq 0) {
        $out.Add($EmptyRow)
        return $out.ToArray()
    }
    $limit = [math]::Min(20, $RowLines.Count)
    foreach ($i in 0..($limit - 1)) {
        $out.Add($RowLines[$i])
    }
    if ($RowLines.Count -gt 20) {
        $out.Add("+$($RowLines.Count - 20) more in the CSV")
    }
    return $out.ToArray()
}
