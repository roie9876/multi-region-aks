param(
    [Parameter(Mandatory)][ValidateSet('we','il','se','onprem','gcp')][string]$Site,
    [string]$WorkspaceId,
    [ValidateSet('pre','post')][string]$Phase,
    [string]$KubeContext,
    [string]$AksApiFqdn,
    [string]$AksApiPrivateIp,
    [string]$WriteAksEvidence,
    [string]$ReadAksEvidence,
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
$aksSite = if ($Phase -eq 'pre') { 'we' } else { 'il' }
if ($WriteAksEvidence -and ($Site -ne 'onprem' -or -not $Phase -or -not $KubeContext -or
    $AksApiFqdn -notmatch '^[a-zA-Z0-9.-]+$' -or $AksApiPrivateIp -notmatch '^10\.42\.129\.\d{1,3}$')) {
    throw 'AKS capture requires the on-prem client, phase, kubectl context, private API FQDN and expected API IP.'
}
if ($ReadAksEvidence -and (-not $Phase -or $Site -ne $aksSite -or -not $WorkspaceId)) {
    throw 'AKS evidence must be verified from the active region with its private workspace ID.'
}
if ($WriteAksEvidence -and (Test-Path -LiteralPath $WriteAksEvidence)) {
    throw 'Choose a new evidence file so an older successful run cannot be mistaken for this run.'
}

function Confirm-Dns([string]$Hostname, [string]$ExpectedIP) {
    $addresses = @(Resolve-DnsName "$Hostname." -Type A -DnsOnly -NoHostsFile |
        Where-Object Type -eq A | Select-Object -ExpandProperty IPAddress -Unique)
    if ($addresses.Count -ne 1 -or $addresses[0] -ne $ExpectedIP) {
        throw "expected DNS $ExpectedIP for $Hostname, got $($addresses -join ',')"
    }
}

function Invoke-Aks([string[]]$Arguments) {
    $result = & kubectl --context $KubeContext --request-timeout=30s @Arguments
    if ($LASTEXITCODE -ne 0) { throw "kubectl failed with exit code $LASTEXITCODE" }
    $result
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
            Confirm-Dns $hostname $expected.IP
            $result = & curl.exe --noproxy '*' -4 -sS --connect-timeout 5 --max-time 10 `
                -o $body -w '%{http_code} %{local_ip} %{remote_ip}' "http://$hostname/"
            if ($LASTEXITCODE -ne 0) { throw "curl exited $LASTEXITCODE" }
            $status, $sourceIP, $peerIP = $result -split ' '
            if ($status -ne '200' -or $peerIP -ne $expected.IP -or
                (Get-Content -Raw -LiteralPath $body) -notmatch "<h1>\s*$([regex]::Escape($expected.Heading))\s*</h1>") {
                throw "unexpected HTTP result: $result or wrong site heading"
            }
            Write-Output "PASS $Site -> $hostname DNS=$($expected.IP) HTTP=$status source=$sourceIP"
            if ($key -eq $remoteSite) { $logFlow = @{ Source = $sourceIP; Target = $peerIP } }
        } catch {
            $failures++
            Write-Output "FAIL $Site -> ${hostname}: $($_.Exception.Message)"
        }
    }
} finally {
    Remove-Item -LiteralPath $body
}

if ($WriteAksEvidence -and $failures -eq 0) {
    Confirm-Dns $AksApiFqdn $AksApiPrivateIp
    $context = Invoke-Aks @('config','view','--minify','-o','json') | ConvertFrom-Json
    $server = $context.clusters[0].cluster.server
    if ($server -notin @("https://$AksApiFqdn", "https://${AksApiFqdn}:443") -or
        $context.clusters[0].cluster.'insecure-skip-tls-verify' -or $context.clusters[0].cluster.'proxy-url' -or
        $env:HTTPS_PROXY -or $env:HTTP_PROXY -or $env:ALL_PROXY) {
        throw 'Use an unproxied, TLS-verifying kubeconfig for the expected private API hostname.'
    }
    $started = [DateTime]::UtcNow.ToString('o')
    $pod = Invoke-Aks @('-n','default','get','pod','lab-curl','-o','json') | ConvertFrom-Json
    if ($pod.status.hostIP -notmatch '^10\.42\.129\.\d{1,3}$') { throw 'Unexpected AKS1 node IP.' }
    Write-Output "PASS on-prem authenticated private Kubernetes API $AksApiFqdn; pod UID=$($pod.metadata.uid)"

    $appHost = 'aks1.azure.lab.internal'
    $vip = '10.42.129.6'
    Confirm-Dns $appHost $vip
    $result = & curl.exe --noproxy '*' -4 -fsS --connect-timeout 5 --max-time 10 -o NUL `
        -w '%{http_code} %{local_ip} %{remote_ip}' "http://$appHost/"
    if ($LASTEXITCODE -ne 0 -or $result -ne "200 10.60.0.11 $vip") {
        throw "Unexpected on-prem application result: $result"
    }
    Write-Output "PASS on-prem -> $appHost HTTP=$result"
    foreach ($key in $targets.Keys) {
        $hostname = "$key.azure.lab.internal"
        $expected = $targets[$key]
        $result = @(Invoke-Aks @('-n','default','exec','lab-curl','--','curl','--noproxy','*','-4',
            '-fsS','--connect-timeout','5','--max-time','10','-w',"\n%{http_code} %{remote_ip}", "http://$hostname/"))
        if ($result[-1] -ne "200 $($expected.IP)" -or
            ($result -join "`n") -notmatch "<h1>\s*$([regex]::Escape($expected.Heading))\s*</h1>") {
            throw "Unexpected pod DNS/HTTP result for $hostname"
        }
        Write-Output "PASS pod -> $hostname HTTP=$($result[-1])"
    }
    @{
        Phase = $Phase; ApiIP = $AksApiPrivateIp; NodeIP = $pod.status.hostIP; PodUid = $pod.metadata.uid
        Start = $started; End = [DateTime]::UtcNow.ToString('o')
    } | ConvertTo-Json | Set-Content -LiteralPath $WriteAksEvidence
}

if ($ReadAksEvidence -and $failures -eq 0) {
    $evidence = Get-Content -Raw -LiteralPath $ReadAksEvidence | ConvertFrom-Json
    if ($evidence.Phase -ne $Phase -or $evidence.NodeIP -notmatch '^10\.42\.129\.\d{1,3}$' -or
        $evidence.ApiIP -notmatch '^10\.42\.129\.\d{1,3}$') {
        throw 'Evidence phase, node IP, or API IP does not match this rehearsal.'
    }
    $start = ([DateTimeOffset]$evidence.Start).UtcDateTime
    $end = ([DateTimeOffset]$evidence.End).UtcDateTime
    if ($end -lt $start -or ($end - $start).TotalMinutes -gt 5 -or $start -lt [DateTime]::UtcNow.AddMinutes(-30)) {
        throw 'Use fresh AKS evidence captured within one five-minute probe window.'
    }
    $startKql = $start.ToString('o')
    $endKql = $end.ToString('o')
    $destinations = ($targets.Values | ForEach-Object { "'$($_.IP)'" }) -join ','
    $expectedFlows = @("10.60.0.11>$($evidence.ApiIP):443", '10.60.0.11>10.42.129.6:80') +
        @($targets.Values | ForEach-Object { "$($evidence.NodeIP)>$($_.IP):80" })
    $query = @"
AZFWNetworkRule
| where TimeGenerated between (datetime($startKql) .. datetime($endKql))
| where _ResourceId endswith '/azureFirewalls/afw-aks-migration-lab-$Site'
| where Protocol =~ 'TCP' and Action =~ 'Allow'
| where (tostring(DestinationPort) == '80' and (
    (SourceIp == '$($evidence.NodeIP)' and DestinationIp in ($destinations))
    or (SourceIp == '10.60.0.11' and DestinationIp == '10.42.129.6')))
    or (SourceIp == '10.60.0.11' and DestinationIp == '$($evidence.ApiIP)' and tostring(DestinationPort) == '443')
| distinct Flow = strcat(SourceIp, '>', DestinationIp, ':', tostring(DestinationPort))
"@
    $api = 'api.loganalytics.io'
    $subnetPrefix = if ($Site -eq 'we') { '10.42.4.*' } else { '10.42.20.*' }
    $ips = @(Resolve-DnsName $api -Type A -DnsOnly | Where-Object Type -eq A | Select-Object -ExpandProperty IPAddress)
    if (-not $ips -or @($ips | Where-Object { $_ -notlike $subnetPrefix }).Count) {
        throw "Expected $Site private Log Analytics query endpoint."
    }
    $token = (Invoke-RestMethod -TimeoutSec 10 -Headers @{Metadata='true'} `
        -Uri 'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fapi.loganalytics.io').access_token
    $deadline = [DateTime]::UtcNow.AddSeconds($LogTimeoutSeconds)
    do {
        $result = Invoke-RestMethod -TimeoutSec 25 -Method Post `
            -Uri "https://$api/v1/workspaces/$WorkspaceId/query" -Headers @{Authorization="Bearer $token"} `
            -ContentType 'application/json' -Body (@{query=$query} | ConvertTo-Json -Compress)
        $observed = @($result.tables[0].rows | ForEach-Object { [string]$_[0] })
        $missing = @($expectedFlows | Where-Object { $_ -notin $observed })
        if (-not $missing) { Write-Output "PASS $Phase $Site firewall Allow logs: $($expectedFlows -join ', ')"; break }
        if ([DateTime]::UtcNow -ge $deadline) { throw "Missing $Site firewall evidence: $($missing -join ', ')" }
        Start-Sleep -Seconds 15
    } while ($true)
} elseif ($WorkspaceId -and -not $ReadAksEvidence) {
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
