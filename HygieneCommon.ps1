function Get-HygienePSMajorVersion {
    return [int]$PSVersionTable.PSVersion.Major
}

function Remove-HygieneQueryString {
    param(
        [AllowEmptyString()]
        [string] $Uri = ''
    )
    if ([string]::IsNullOrWhiteSpace($Uri)) {
        return ''
    }
    $parsed = $null
    if ([uri]::TryCreate($Uri, [UriKind]::Absolute, [ref]$parsed)) {
        $b = [UriBuilder]::new($parsed)
        $b.UserName = ''
        $b.Password = ''
        $b.Query = ''
        $b.Fragment = ''
        return $b.Uri.GetLeftPart([UriPartial]::Path)
    }
    return ($Uri -replace '\?.*$', '')
}

function Remove-HygieneSecrets {
    param(
        [AllowEmptyString()]
        [string] $Text = ''
    )
    if ([string]::IsNullOrEmpty($Text)) {
        return ''
    }
    $clean = $Text
    $clean = [regex]::Replace($clean, '(?i)\bBearer\s+\S+', '[redacted]')
    $clean = [regex]::Replace($clean, '(?i)\bBearer\b', '[redacted]')
    $clean = [regex]::Replace($clean, 'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)?', '[redacted]')
    $clean = [regex]::Replace($clean, '(?i)((?:api[-_]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|authorization|x-functions-key|ocp-apim-subscription-key|sig)\s*[:=]\s*)[^\s,;''"\}]+', '$1[redacted]')
    return $clean
}

function Get-HygieneHttpReasonPhrase {
    param(
        [int] $StatusCode,
        [AllowEmptyString()]
        [string] $ReasonPhrase = ''
    )
    if (-not [string]::IsNullOrWhiteSpace($ReasonPhrase)) {
        return $ReasonPhrase.Trim()
    }
    $known = @{
        400 = 'Bad Request'
        401 = 'Unauthorized'
        403 = 'Forbidden'
        404 = 'Not Found'
        405 = 'Method Not Allowed'
        408 = 'Request Timeout'
        409 = 'Conflict'
        410 = 'Gone'
        429 = 'Too Many Requests'
        500 = 'Internal Server Error'
        502 = 'Bad Gateway'
        503 = 'Service Unavailable'
        504 = 'Gateway Timeout'
    }
    if ($known.ContainsKey($StatusCode)) {
        return $known[$StatusCode]
    }
    $enumName = [string]([System.Net.HttpStatusCode]$StatusCode)
    return ($enumName -creplace '(?<=[a-z])(?=[A-Z])', ' ')
}

function Get-HygieneServiceErrorMessage {
    param(
        [AllowEmptyString()]
        [string] $Body = '',
        [AllowEmptyString()]
        [string] $FallbackMessage = ''
    )
    $raw = ''
    if (-not [string]::IsNullOrWhiteSpace($Body)) {
        try {
            $parsed = $Body | ConvertFrom-Json -ErrorAction Stop
            if ($null -ne $parsed) {
                if ($parsed.PSObject.Properties['error'] -and $null -ne $parsed.error) {
                    if ($parsed.error -is [string] -and -not [string]::IsNullOrWhiteSpace($parsed.error)) {
                        $raw = $parsed.error
                    } elseif ($parsed.error.PSObject.Properties['message'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.error.message)) {
                        $raw = [string]$parsed.error.message
                    }
                }
                if ([string]::IsNullOrWhiteSpace($raw) -and $parsed.PSObject.Properties['message'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.message)) {
                    $raw = [string]$parsed.message
                }
                if ([string]::IsNullOrWhiteSpace($raw) -and $parsed.PSObject.Properties['Message'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.Message)) {
                    $raw = [string]$parsed.Message
                }
                if ([string]::IsNullOrWhiteSpace($raw) -and $parsed.PSObject.Properties['detail'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.detail)) {
                    $raw = [string]$parsed.detail
                }
                if ([string]::IsNullOrWhiteSpace($raw) -and $parsed.PSObject.Properties['error_description'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.error_description)) {
                    $raw = [string]$parsed.error_description
                }
            }
        } catch {
            $raw = ''
        }
        if ([string]::IsNullOrWhiteSpace($raw)) {
            $raw = $Body
        }
    }
    if ([string]::IsNullOrWhiteSpace($raw)) {
        $raw = $FallbackMessage
    }
    $clean = Remove-HygieneSecrets -Text ([string]$raw)
    $oneLine = [regex]::Replace($clean, '[\r\n\s]+', ' ').Trim()
    return $oneLine
}

function New-HygieneRestException {
    param(
        [Parameter(Mandatory)]
        [ValidateSet('http', 'network', 'token')]
        [string] $Kind,
        [AllowNull()]
        $Status = $null,
        [AllowEmptyString()]
        [string] $ReasonPhrase = '',
        [AllowEmptyString()]
        [string] $Uri = '',
        [AllowEmptyString()]
        [string] $ResourceUrl = '',
        [AllowEmptyString()]
        [string] $Body = '',
        [AllowEmptyString()]
        [string] $Message = '',
        [System.Exception] $InnerException = $null
    )
    $cleanUrl = Remove-HygieneQueryString -Uri $Uri
    $cleanBody = Remove-HygieneSecrets -Text $Body
    $cleanMsg = Get-HygieneServiceErrorMessage -Body $cleanBody -FallbackMessage $Message
    $statusVal = if ($null -ne $Status) { [int]$Status } else { $null }
    $rp = if ($Kind -eq 'http' -and $null -ne $statusVal) { Get-HygieneHttpReasonPhrase -StatusCode $statusVal -ReasonPhrase $ReasonPhrase } else { '' }
    $failure = [pscustomobject]@{
        kind         = $Kind
        status       = $statusVal
        reasonPhrase = $rp
        url          = $cleanUrl
        resourceUrl  = $ResourceUrl
        body         = $cleanBody
        message      = $cleanMsg
    }
    $exMsg = if ($Kind -eq 'http') {
        "HTTP $statusVal $rp from ${cleanUrl}: $cleanMsg"
    } elseif ($Kind -eq 'token') {
        "Token request failed for ${ResourceUrl}: $cleanMsg"
    } else {
        "No response from ${cleanUrl}: $cleanMsg"
    }
    $ex = [System.InvalidOperationException]::new($exMsg, $InnerException)
    $ex.Data['HygieneRestFailure'] = $failure
    return $ex
}

function Format-HygieneProjectFailure {
    param(
        [Parameter(Mandatory)]
        $Failure,
        [AllowEmptyString()]
        [string] $PublicNetworkAccess = '',
        [AllowEmptyString()]
        [string] $ReasonPhrase = '',
        [AllowEmptyString()]
        [string] $ResourceUrl = '',
        [int] $ScriptLine = 0
    )
    $rawMsg = [regex]::Replace((Remove-HygieneSecrets -Text ([string]$Failure.message)), '[\r\n\s]+', ' ').Trim()
    if ($rawMsg.Length -gt 300) {
        $shortMsg = $rawMsg.Substring(0, 300) + ([char]0x2026)
    } else {
        $shortMsg = $rawMsg
    }
    $shortMsg = $shortMsg.TrimEnd('.')
    $hostName = ''
    if ($Failure.url) {
        $parsedUri = $null
        if ([uri]::TryCreate([string]$Failure.url, [UriKind]::Absolute, [ref]$parsedUri)) {
            $hostName = $parsedUri.Host
        }
    }
    $proj = [string]$Failure.project
    $step = [string]$Failure.step
    $kind = [string]$Failure.kind
    if ($kind -eq 'http') {
        $statusInt = [int]$Failure.status
        $rp = Get-HygieneHttpReasonPhrase -StatusCode $statusInt -ReasonPhrase $ReasonPhrase
        $sentence = "Project '$proj': $step returned $statusInt ${rp}: $shortMsg."
        if ($statusInt -eq 403 -and $PublicNetworkAccess -eq 'Disabled') {
            $sentence = "$sentence This account has public network access disabled. Check two things: this machine resolves $hostName to a private address, and the signed-in identity has a read role on the project."
        }
        return $sentence
    }
    if ($kind -eq 'network') {
        return "Project '$proj': $step got no response from ${hostName}: $shortMsg."
    }
    if ($kind -eq 'token') {
        $res = if (-not [string]::IsNullOrWhiteSpace($ResourceUrl)) {
            $ResourceUrl
        } elseif ($step -eq 'projectConnections') {
            'https://management.azure.com/'
        } else {
            'https://ai.azure.com/'
        }
        return "Project '$proj': could not get a token for ${res}: $shortMsg."
    }
    $linePart = if ($ScriptLine -gt 0) { " (line $ScriptLine)" } else { '' }
    return "Project '$proj': script error during $step${linePart}: $shortMsg. This is a bug in the script, not an Azure error."
}

function Invoke-HygieneRest {
    param(
        [Parameter(Mandatory)]
        [string] $Uri,
        [Parameter(Mandatory)]
        [string] $ResourceUrl
    )
    foreach ($attempt in 0..3) {
        try {
            $tokResp = Get-AzAccessToken -ResourceUrl $ResourceUrl -AsSecureString
            if ($null -eq $tokResp -or $null -eq $tokResp.Token) {
                throw [System.InvalidOperationException]::new('Get-AzAccessToken returned an empty token.')
            }
            $rawTok = $tokResp.Token
            if ($rawTok -is [securestring]) {
                $tok = $rawTok
            } else {
                $tok = ConvertTo-SecureString ([string]$rawTok) -AsPlainText -Force
            }
        } catch {
            throw (New-HygieneRestException -Kind 'token' -Status $null -ReasonPhrase '' -Uri $Uri -ResourceUrl $ResourceUrl -Body '' -Message $_.Exception.Message -InnerException $_.Exception)
        }
        try {
            return Invoke-RestMethod -Uri $Uri -Method Get -Authentication Bearer -Token $tok -TimeoutSec 60 -ErrorAction Stop
        } catch {
            $hasResponse = $_.Exception.PSObject.Properties['Response'] -and $null -ne $_.Exception.Response
            if ($hasResponse) {
                $status = [int]$_.Exception.Response.StatusCode
                if ($status -in @(429, 500, 502, 503, 504) -and $attempt -lt 3) {
                    Start-Sleep -Seconds ([math]::Pow(2, $attempt + 1))
                    continue
                }
                $reasonPhrase = ''
                if ($_.Exception.Response.PSObject.Properties['ReasonPhrase'] -and $_.Exception.Response.ReasonPhrase) {
                    $reasonPhrase = [string]$_.Exception.Response.ReasonPhrase
                }
                $bodyText = ''
                if ($_.ErrorDetails -and -not [string]::IsNullOrEmpty($_.ErrorDetails.Message)) {
                    $bodyText = [string]$_.ErrorDetails.Message
                } elseif ($_.Exception.Response.PSObject.Properties['Content'] -and $null -ne $_.Exception.Response.Content) {
                    try {
                        $bodyText = $_.Exception.Response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                    } catch {
                        $bodyText = ''
                    }
                }
                throw (New-HygieneRestException -Kind 'http' -Status $status -ReasonPhrase $reasonPhrase -Uri $Uri -ResourceUrl $ResourceUrl -Body $bodyText -Message $_.Exception.Message -InnerException $_.Exception)
            }
            throw (New-HygieneRestException -Kind 'network' -Status $null -ReasonPhrase '' -Uri $Uri -ResourceUrl $ResourceUrl -Body '' -Message $_.Exception.Message -InnerException $_.Exception)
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
