param(
    [Parameter(Mandatory)][ValidateSet('we','il','se','onprem','gcp')][string]$Site,
    [string]$WorkspaceId,
    [ValidateRange(1,1800)][int]$LogTimeoutSeconds = 600
)

$ErrorActionPreference = 'Stop'
$targets = [ordered]@{
    we     = @{ IP = '10.43.2.10'; Heading = 'West Europe' }
    il     = @{ IP = '10.42.17.10'; Heading = 'Israel Central' }
    se     = @{ IP = '10.44.1.5'; Heading = 'Sweden Central' }
    onprem = @{ IP = '10.60.0.12'; Heading = 'On-Premises' }
    gcp    = @{ IP = '10.70.0.12'; Heading = 'GCP' }
}
if ($WorkspaceId -and ($Site -notin @('we','il') -or $WorkspaceId -notmatch '^[0-9a-fA-F-]{36}$')) {
    throw 'Supply a Log Analytics workspace GUID only when running from West Europe or Israel Central.'
}

$failures = 0
$started = [DateTime]::UtcNow.ToString('o')
$logFlow = $null
$remoteSite = if ($Site -eq 'we') { 'il' } else { 'we' }
$body = [IO.Path]::GetTempFileName()
try {
    foreach ($key in $targets.Keys) {
        $hostname = "$key.azure.lab.internal"
        $expected = $targets[$key]
        try {
            $addresses = @(Resolve-DnsName "$hostname." -Type A -DnsOnly -NoHostsFile |
                Where-Object Type -eq A | Select-Object -ExpandProperty IPAddress -Unique)
            if ($addresses.Count -ne 1 -or $addresses[0] -ne $expected.IP) {
                throw "expected DNS $($expected.IP), got $($addresses -join ',')"
            }
            $result = & curl.exe --noproxy '*' -4 -sS --connect-timeout 5 --max-time 10 `
                -o $body -w '%{http_code} %{local_ip} %{remote_ip}' "http://$hostname/"
            if ($LASTEXITCODE -ne 0) { throw "curl exited $LASTEXITCODE" }
            $status, $sourceIP, $peerIP = $result -split ' '
            if ($status -ne '200' -or $peerIP -ne $expected.IP -or
                (Get-Content -Raw -LiteralPath $body) -notmatch "<h1>\s*$([regex]::Escape($expected.Heading))\s*</h1>") {
                throw "unexpected HTTP result: $result or wrong site heading"
            }
            Write-Output "PASS $Site -> $hostname DNS=$($addresses[0]) HTTP=$status source=$sourceIP"
            if ($key -eq $remoteSite) { $logFlow = @{ Source = $sourceIP; Target = $peerIP } }
        } catch {
            $failures++
            Write-Output "FAIL $Site -> ${hostname}: $($_.Exception.Message)"
        }
    }
} finally {
    Remove-Item -LiteralPath $body
}

if ($WorkspaceId) {
    if (-not $logFlow) { throw 'No successful cross-region HTTP request to correlate in firewall logs.' }
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI is required for the private workspace query.' }
    $query = @"
AZFWNetworkRule
| where TimeGenerated >= datetime($started)
| where _ResourceId endswith '/azureFirewalls/afw-aks-migration-lab-$Site'
| where SourceIp == '$($logFlow.Source)' and DestinationIp == '$($logFlow.Target)'
| where tostring(DestinationPort) == '80' and Action =~ 'Allow'
| summarize Matches=count()
"@
    $deadline = [DateTime]::UtcNow.AddSeconds($LogTimeoutSeconds)
    do {
        $response = & az monitor log-analytics query --workspace $WorkspaceId --analytics-query $query -o json --only-show-errors
        if ($LASTEXITCODE -ne 0) { throw 'Log Analytics query failed; check private DNS, endpoint reachability, and reader permissions.' }
        $rows = $response | ConvertFrom-Json
        if ($rows.Matches -gt 0) {
            Write-Output "PASS $Site firewall Allow log: $($logFlow.Source) -> $($logFlow.Target):80"
            break
        }
        if ([DateTime]::UtcNow -ge $deadline) { throw 'No matching firewall Allow log arrived before the deadline.' }
        Start-Sleep -Seconds 15
    } while ($true)
} else {
    Write-Output 'Firewall log check not requested.'
}

if ($failures -gt 0) { exit 1 }
