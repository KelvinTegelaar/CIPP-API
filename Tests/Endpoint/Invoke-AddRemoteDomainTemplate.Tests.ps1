BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    function Test-CippTemplateWriteAccess { param($PartitionKey, $RowKey) $true }
    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Add-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    function Get-CippErrorStatusCode { param($ErrorRecord) [System.Net.HttpStatusCode]::InternalServerError }
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-AddRemoteDomainTemplate.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)

    function Invoke-Endpoint($Body) {
        Invoke-AddRemoteDomainTemplate -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'AddRemoteDomainTemplate' }; Headers = @{}; Body = [pscustomobject]$Body }) -TriggerMetadata $null
    }
}

Describe 'Invoke-AddRemoteDomainTemplate' {
    BeforeEach {
        $script:Saved = $null
        Mock Write-LogMessage { }
        Mock Add-CIPPAzDataTableEntity { $script:Saved = $Entity }
    }

    It 'requires a domain name' {
        (Invoke-Endpoint @{ Name = 'x' }).StatusCode | Should -Be 400
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'saves a remote domain row as a new template, keeping only the remote domain settings' {
        $Response = Invoke-Endpoint @{ Name = 'Contoso'; DomainName = 'contoso.com'; AutoForwardEnabled = $false; TNEFEnabled = $null; Guid = 'aaaaaaaa-0000-0000-0000-000000000000'; WhenChanged = '2026-01-01'; Tenant = 'a.com' }
        $Response.StatusCode | Should -Be 200
        $script:Saved.PartitionKey | Should -Be 'RemoteDomainTemplate'
        # The row's own Guid must not become the template id, or two tenants' Default domains would overwrite each other.
        $script:Saved.RowKey | Should -Not -Be 'aaaaaaaa-0000-0000-0000-000000000000'
        $Template = $script:Saved.JSON | ConvertFrom-Json
        @($Template.PSObject.Properties.Name) | Should -Be @('Name', 'DomainName', 'AutoForwardEnabled', 'TNEFEnabled')
        $Template.AutoForwardEnabled | Should -BeFalse
        $Template.TNEFEnabled | Should -BeNullOrEmpty
    }

    It 'overwrites the template named by TemplateGUID' {
        Invoke-Endpoint @{ TemplateGUID = '11111111-1111-1111-1111-111111111111'; Name = 'Contoso'; DomainName = 'contoso.com' }
        $script:Saved.RowKey | Should -Be '11111111-1111-1111-1111-111111111111'
    }

    It 'refuses a TemplateGUID that is not a GUID' {
        (Invoke-Endpoint @{ TemplateGUID = 'partner-template'; DomainName = 'contoso.com' }).StatusCode | Should -Be 400
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'keeps the settings of a dictionary body' {
        $null = Invoke-AddRemoteDomainTemplate -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'AddRemoteDomainTemplate' }; Headers = @{}; Body = [ordered]@{ DomainName = 'contoso.com'; AutoForwardEnabled = $false } }) -TriggerMetadata $null
        ($script:Saved.JSON | ConvertFrom-Json).AutoForwardEnabled | Should -BeFalse
        ($script:Saved.JSON | ConvertFrom-Json).DomainName | Should -Be 'contoso.com'
    }

    It 'names the template after its domain when no name is given' {
        Invoke-Endpoint @{ DomainName = 'contoso.com' }
        ($script:Saved.JSON | ConvertFrom-Json).Name | Should -Be 'contoso.com'
    }

    It 'returns 500 when the table write fails' {
        Mock Add-CIPPAzDataTableEntity { throw 'table down' }
        $Response = Invoke-Endpoint @{ DomainName = 'contoso.com' }
        $Response.StatusCode | Should -Be 500
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Error' }
    }
}
