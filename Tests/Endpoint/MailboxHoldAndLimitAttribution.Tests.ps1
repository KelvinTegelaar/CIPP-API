BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    foreach ($Name in 'Invoke-ExecSetLitigationHold', 'Invoke-ExecSetRetentionHold', 'Invoke-ExecSetRecipientLimits', 'Invoke-ExecSetMailboxCustomAttributes') {
        $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter "$Name.ps1" -File -ErrorAction SilentlyContinue |
            Select-Object -First 1 -ExpandProperty FullName
        if (-not $FunctionPath) { throw "Could not locate $Name.ps1 under Modules/" }
        . $FunctionPath
    }

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) }
}

Describe 'Mailbox hold, limit and attribute endpoints log the technician' {
    BeforeEach {
        Mock -CommandName New-ExoRequest -MockWith { }
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Get-CippException -MockWith { @{ NormalizedError = 'boom' } }
    }

    BeforeDiscovery {
        $Cases = @(
            @{ Endpoint = 'ExecSetLitigationHold'; Body = @{ tenantFilter = 'contoso.com'; Identity = 'mbx-guid'; UPN = 'user@contoso.com'; disable = $true } }
            @{ Endpoint = 'ExecSetRetentionHold'; Body = @{ tenantFilter = 'contoso.com'; Identity = 'mbx-guid'; UPN = 'user@contoso.com'; disable = $true } }
            @{ Endpoint = 'ExecSetRecipientLimits'; Body = @{ tenantFilter = 'contoso.com'; Identity = 'mbx-guid'; userid = 'user@contoso.com'; recipientLimit = 100 } }
            @{ Endpoint = 'ExecSetMailboxCustomAttributes'; Body = @{ tenantFilter = 'contoso.com'; Identity = 'mbx-guid'; userid = 'user@contoso.com'; CustomAttribute1 = 'x' } }
        )
    }

    It '<Endpoint> passes the request headers to the success log row' -ForEach $Cases {
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = $Endpoint }
            Headers = @{ 'x-ms-client-principal-name' = 'tech@contoso.com' }
            Body    = [pscustomobject]$Body
        }
        $Response = & "Invoke-$Endpoint" -Request $Request -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter {
            $Sev -eq 'Info' -and $Headers.'x-ms-client-principal-name' -eq 'tech@contoso.com'
        }
    }

    It '<Endpoint> passes the request headers to the failure log row' -ForEach $Cases {
        Mock -CommandName New-ExoRequest -MockWith { throw 'Exchange refused the change' }
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = $Endpoint }
            Headers = @{ 'x-ms-client-principal-name' = 'tech@contoso.com' }
            Body    = [pscustomobject]$Body
        }
        $Response = & "Invoke-$Endpoint" -Request $Request -TriggerMetadata $null
        $Response.StatusCode | Should -Be 500
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter {
            $Sev -eq 'Error' -and $Headers.'x-ms-client-principal-name' -eq 'tech@contoso.com'
        }
    }
}
