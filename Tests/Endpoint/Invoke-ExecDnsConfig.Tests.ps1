BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-CippTable { param($tablename, $Table) @{ TableName = $tablename ?? $Table } }
    function Get-CIPPAzDataTableEntity {
        param($TableName, $Filter, $Property)
        if ($TableName -eq 'Config') {
            if ($Filter -like "*'MailProviders'*") { return $script:ProviderRows }
            return @{ PartitionKey = 'Domains'; RowKey = 'Domains'; Resolver = 'Google' }
        }
        $script:DomainFilter = $Filter
        $script:DomainRows
    }
    function Add-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) $script:Saved = $Entity }
    function Remove-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) $script:Removed = $Entity }
    function Test-CIPPAccess { param($Request, [switch]$TenantList) $script:TenantAccess }
    function Select-CippAllowedTenantData {
        param([Parameter(ValueFromPipeline)]$InputObject, $TenantProperty)
        process { if ($InputObject.TenantGUID -in $script:TenantAccess) { $InputObject } }
    }
    function Register-CIPPMailProviders { param([switch]$Force) $script:RegisterCalls.Add([bool]$Force) }
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll')
    $DnsHealth = Get-ChildItem (Join-Path $RepoRoot 'Modules/DNSHealth') -Directory | Sort-Object Name -Descending | Select-Object -First 1
    Import-Module (Join-Path $DnsHealth.FullName 'DNSHealth.psd1') -Force
    function Write-LogMessage { param($API, $tenant, $headers, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Settings/Invoke-ExecDnsConfig.ps1')

    function Invoke-Dns($Body) {
        Invoke-ExecDnsConfig -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecDnsConfig' }; Headers = @{}; Query = @{}; Body = [pscustomobject]$Body })
    }
    $script:RegisterCalls = [System.Collections.Generic.List[bool]]::new()
}

AfterAll { Remove-Module DNSHealth -ErrorAction SilentlyContinue }

Describe 'Invoke-ExecDnsConfig domain scope' {
    BeforeEach {
        $script:Removed = $null
        $script:Saved = $null
        $script:TenantAccess = @('tenant-a')
    }

    It 'escapes the domain in the RemoveDomain filter' {
        $script:DomainRows = @()
        Invoke-Dns @{ Action = 'RemoveDomain'; Domain = "x' or RowKey ne '" } | Out-Null
        $script:DomainFilter | Should -Be "RowKey eq 'x'' or RowKey ne '''"
    }

    It '<Action> refuses when any row for the domain belongs to another tenant' -ForEach @(
        @{ Action = 'RemoveDomain' }
        @{ Action = 'SetDkimConfig' }
    ) {
        $script:DomainRows = @(
            [pscustomobject]@{ RowKey = 'contoso.com'; TenantGUID = 'tenant-a'; DkimSelectors = '' }
            [pscustomobject]@{ RowKey = 'contoso.com'; TenantGUID = 'tenant-b'; DkimSelectors = '' }
        )
        $Response = Invoke-Dns @{ Action = $Action; Domain = 'contoso.com'; Selector = 'selector1' }
        $Response.StatusCode | Should -Be 403
        $script:Removed | Should -BeNullOrEmpty
        $script:Saved | Should -BeNullOrEmpty
    }

    It 'removes a domain whose rows are all in scope' {
        $script:DomainRows = @([pscustomobject]@{ RowKey = 'contoso.com'; TenantGUID = 'tenant-a' })
        $Response = Invoke-Dns @{ Action = 'RemoveDomain'; Domain = 'contoso.com' }
        $Response.StatusCode | Should -Be 200
        $script:Removed.RowKey | Should -Be 'contoso.com'
    }

    It 'lets an unrestricted caller remove any domain' {
        $script:TenantAccess = @('AllTenants')
        $script:DomainRows = @([pscustomobject]@{ RowKey = 'contoso.com'; TenantGUID = 'tenant-b' })
        (Invoke-Dns @{ Action = 'RemoveDomain'; Domain = 'contoso.com' }).StatusCode | Should -Be 200
    }
}

Describe 'Invoke-ExecDnsConfig mail providers' {
    BeforeEach {
        $script:Removed = $null
        $script:Saved = $null
        $script:TenantAccess = @('AllTenants')
        $script:RegisterCalls.Clear()
        $script:ProviderRows = @(
            [pscustomobject]@{ PartitionKey = 'MailProviders'; RowKey = 'row-1'; Name = 'Acme Filter' }
        )
    }

    It '<Action> needs access to every tenant' -ForEach @(
        @{ Action = 'AddMailProvider'; Body = @{ Name = 'New'; MxMatch = 'mx\.new\.example' } }
        @{ Action = 'RemoveMailProvider'; Body = @{ RowKey = 'row-1' } }
    ) {
        $script:TenantAccess = @('tenant-a')
        $Response = Invoke-Dns (@{ Action = $Action } + $Body)
        $Response.StatusCode | Should -Be 403
        $script:Saved | Should -BeNullOrEmpty
        $script:Removed | Should -BeNullOrEmpty
    }

    It 'saves a new provider under a new GUID with arrays as JSON, then reloads providers' {
        $Response = Invoke-Dns @{
            Action = 'AddMailProvider'; Name = ' Contoso Gateway '; MxMatch = '(?<Region>[a-z]{2})\.mx\.contoso\.example'
            SpfInclude = '{0}.spf.contoso.example'; SpfReplace = 'Region'; Selectors = 'sel1, sel2'; MinimumSelectorPass = '2'
            DkimComment = 'https://docs.contoso.example/dkim'
        }
        $Response.StatusCode | Should -Be 200
        $script:Saved.PartitionKey | Should -Be 'MailProviders'
        [guid]::Parse($script:Saved.RowKey) | Should -Not -BeNullOrEmpty
        $script:Saved.Name | Should -Be 'Contoso Gateway'
        $script:Saved.SpfReplace | Should -Be '["Region"]'
        $script:Saved.Selectors | Should -Be '["sel1","sel2"]'
        $script:Saved.MinimumSelectorPass | Should -Be 2
        $script:Saved.DkimComment | Should -Be 'https://docs.contoso.example/dkim'
        @($script:RegisterCalls) | Should -Be @($true)
    }

    It 'updates the row named by RowKey, keeping its name allowed' {
        $Response = Invoke-Dns @{ Action = 'AddMailProvider'; RowKey = 'row-1'; Name = 'Acme Filter'; MxMatch = 'mx\.acme\.example' }
        $Response.StatusCode | Should -Be 200
        $script:Saved.RowKey | Should -Be 'row-1'
        $script:Saved.Selectors | Should -Be '[]'
        $script:Saved.MinimumSelectorPass | Should -Be 1
    }

    It 'returns 404 when the RowKey to update does not exist' {
        (Invoke-Dns @{ Action = 'AddMailProvider'; RowKey = 'gone'; Name = 'X'; MxMatch = 'x' }).StatusCode | Should -Be 404
        $script:Saved | Should -BeNullOrEmpty
    }

    It 'refuses <Case> with 400' -ForEach @(
        @{ Case = 'a missing name'; Body = @{ MxMatch = 'mx\.x' } }
        @{ Case = 'a missing MX pattern'; Body = @{ Name = 'X' } }
        @{ Case = 'an invalid MX regex'; Body = @{ Name = 'X'; MxMatch = '(unclosed' } }
        @{ Case = 'an invalid SPF regex'; Body = @{ Name = 'X'; MxMatch = 'mx'; SpfMatch = '[bad' } }
        @{ Case = 'a duplicate name'; Body = @{ Name = 'acme filter'; MxMatch = 'mx' } }
        @{ Case = 'an unknown SPF replace name'; Body = @{ Name = 'X'; MxMatch = 'mx'; SpfReplace = 'Region' } }
        @{ Case = 'a negative selector minimum'; Body = @{ Name = 'X'; MxMatch = 'mx'; MinimumSelectorPass = '-1' } }
    ) {
        $Response = Invoke-Dns (@{ Action = 'AddMailProvider' } + $Body)
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -Match '^Error: '
        $script:Saved | Should -BeNullOrEmpty
        $script:RegisterCalls.Count | Should -Be 0
    }

    It 'removes the row by RowKey and reloads providers' {
        $Response = Invoke-Dns @{ Action = 'RemoveMailProvider'; RowKey = 'row-1' }
        $Response.StatusCode | Should -Be 200
        $script:Removed.RowKey | Should -Be 'row-1'
        @($script:RegisterCalls) | Should -Be @($true)
    }

    It 'returns 400 without a RowKey and 404 for an unknown one on remove' {
        (Invoke-Dns @{ Action = 'RemoveMailProvider' }).StatusCode | Should -Be 400
        (Invoke-Dns @{ Action = 'RemoveMailProvider'; RowKey = 'gone' }).StatusCode | Should -Be 404
        $script:Removed | Should -BeNullOrEmpty
    }

    Context 'TestMailProvider' {
        AfterEach { Remove-MailProvider -Name 'Contoso Gateway' -Force -ErrorAction SilentlyContinue }

        It 'returns 400 without a host name' {
            (Invoke-Dns @{ Action = 'TestMailProvider' }).StatusCode | Should -Be 400
        }

        It 'matches a built-in provider without a trailing dot' {
            $Response = Invoke-Dns @{ Action = 'TestMailProvider'; Hostname = 'contoso-com.mail.protection.outlook.com' }
            $Response.StatusCode | Should -Be 200
            $Response.Body.Results | Should -BeLike '*detected as Microsoft 365 (built-in provider)*Expected SPF include: spf.protection.outlook.com.'
            @($script:RegisterCalls) | Should -Be @($false)
        }

        It 'matches a custom provider first and fills the SPF include from a named group' {
            Add-MailProvider -Name 'Contoso Gateway' -MxMatch '(?<Region>[a-z]{2})\.mx\.contoso\.example' -SpfInclude '{0}.spf.contoso.example' -SpfReplace 'Region' | Out-Null
            $Response = Invoke-Dns @{ Action = 'TestMailProvider'; Hostname = 'eu.mx.contoso.example' }
            $Response.Body.Results | Should -BeLike '*detected as Contoso Gateway (custom provider)*Expected SPF include: eu.spf.contoso.example.'
        }

        It 'reports no match as Unknown' {
            $Response = Invoke-Dns @{ Action = 'TestMailProvider'; Hostname = 'mx.nothing-matches.invalid' }
            $Response.StatusCode | Should -Be 200
            $Response.Body.Results | Should -BeLike '*does not match any mail provider*Unknown*'
        }
    }
}
