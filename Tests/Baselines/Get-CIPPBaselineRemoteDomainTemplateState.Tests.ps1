BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll') -ErrorAction SilentlyContinue
    $Baselines = Join-Path $RepoRoot 'Modules/CIPPBaselines/Public'

    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function ConvertTo-CIPPODataFilterValue { param($Value) "$Value" }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function Get-CIPPBaselineCacheRows { param($TenantFilter, $Type) }
    function Test-CIPPBaselineCacheCollected { param($TenantFilter, $Type) }
    function Set-CIPPRemoteDomain { param($TenantFilter, $Settings, $APIName, $Headers) }
    . (Join-Path $Baselines 'PrepareHooks/Get-CIPPBaselineRemoteDomainTemplateState.ps1')
    . (Join-Path $Baselines 'Executors/Invoke-CIPPBaselineRemoteDomainTemplate.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntuneCompareExclusions.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Compare-CIPPIntuneObject.ps1')

    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:Item = [pscustomobject]@{ Variables = [pscustomobject]@{ remoteDomainTemplate = [pscustomobject]@{ label = 'Partner'; value = 'tpl-1' } } }

    function Get-Drift {
        $Prepared = Get-CIPPBaselineRemoteDomainTemplateState -Item $script:Item -TenantFilter $script:Tenant
        $Projected = [pscustomobject]@{}
        foreach ($Key in $Prepared.Expected.PSObject.Properties.Name) { $Projected | Add-Member -NotePropertyName $Key -NotePropertyValue $Prepared.Current.$Key }
        @(Compare-CIPPIntuneObject -ReferenceObject $Prepared.Expected -DifferenceObject $Projected | Where-Object { $_ })
    }
}

Describe 'Get-CIPPBaselineRemoteDomainTemplateState' {
    BeforeEach {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ RowKey = 'tpl-1'; JSON = '{"Name":"Partner","DomainName":"partner.com","AutoForwardEnabled":false,"TNEFEnabled":null,"AllowedOOFType":"None"}' } }
        Mock Test-CIPPBaselineCacheCollected { $true }
        Mock Get-CIPPBaselineCacheRows {
            @(
                [pscustomobject]@{ Name = 'Default'; DomainName = '*'; AutoForwardEnabled = $true; TNEFEnabled = $false; AllowedOOFType = 'External' }
                [pscustomobject]@{ Name = 'Renamed by hand'; DomainName = 'partner.com'; AutoForwardEnabled = $false; TNEFEnabled = $null; AllowedOOFType = 'None'; NDREnabled = $false }
            )
        }
    }

    It 'is compliant when the remote domain matches the template, whatever it is named' {
        (Get-Drift).Count | Should -Be 0
    }

    It 'reports drift when a setting the template carries differs' {
        Mock Get-CIPPBaselineCacheRows { @([pscustomobject]@{ Name = 'Partner'; DomainName = 'partner.com'; AutoForwardEnabled = $true; TNEFEnabled = $null; AllowedOOFType = 'None' }) }
        (Get-Drift).Count | Should -BeGreaterThan 0
    }

    It 'reports drift when TNEF is set but the template leaves it to the sender' {
        Mock Get-CIPPBaselineCacheRows { @([pscustomobject]@{ Name = 'Partner'; DomainName = 'partner.com'; AutoForwardEnabled = $false; TNEFEnabled = $true; AllowedOOFType = 'None' }) }
        (Get-Drift).Count | Should -BeGreaterThan 0
    }

    It 'does not grade settings the template does not carry' {
        $Prepared = Get-CIPPBaselineRemoteDomainTemplateState -Item $script:Item -TenantFilter $script:Tenant
        $Prepared.Expected.PSObject.Properties.Name | Sort-Object | Should -Be @('AllowedOOFType', 'AutoForwardEnabled', 'deployed', 'TNEFEnabled')
    }

    It 'grades a missing remote domain as one presence row' {
        Mock Get-CIPPBaselineCacheRows { @([pscustomobject]@{ Name = 'Default'; DomainName = '*' }) }
        $Prepared = Get-CIPPBaselineRemoteDomainTemplateState -Item $script:Item -TenantFilter $script:Tenant
        $Prepared.Expected.PSObject.Properties.Name | Should -Be @('deployed')
        $Prepared.Current.deployed | Should -BeFalse
    }

    It 'grades the Default remote domain for a * template' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ RowKey = 'tpl-1'; JSON = '{"Name":"Anything","DomainName":"*","AutoForwardEnabled":false}' } }
        (Get-Drift).Count | Should -BeGreaterThan 0
    }

    It 'reports No Data when the cache was never collected' {
        Mock Get-CIPPBaselineCacheRows { @() }
        Mock Test-CIPPBaselineCacheCollected { $false }
        $Prepared = Get-CIPPBaselineRemoteDomainTemplateState -Item $script:Item -TenantFilter $script:Tenant
        $Prepared.Current | Should -BeNullOrEmpty
        $Prepared.ConfigError | Should -BeNullOrEmpty
    }

    It 'reports a configuration error when the template is <Case>' -ForEach @(
        @{ Case = 'gone'; Entity = $null }
        @{ Case = 'missing its domain name'; Entity = [pscustomobject]@{ RowKey = 'tpl-1'; JSON = '{"Name":"Partner"}' } }
    ) {
        Mock Get-CIPPAzDataTableEntity { $Entity }
        $Prepared = Get-CIPPBaselineRemoteDomainTemplateState -Item $script:Item -TenantFilter $script:Tenant
        $Prepared.Current | Should -BeNullOrEmpty
        $Prepared.ConfigError | Should -BeTrue
    }
}

Describe 'Invoke-CIPPBaselineRemoteDomainTemplate' {
    It 'writes the template through the shared helper' {
        Mock Set-CIPPRemoteDomain { }
        $Prepared = & {
            Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ RowKey = 'tpl-1'; JSON = '{"Name":"Partner","DomainName":"partner.com","AutoForwardEnabled":false}' } }
            Mock Test-CIPPBaselineCacheCollected { $true }
            Mock Get-CIPPBaselineCacheRows { @([pscustomobject]@{ Name = 'Default'; DomainName = '*' }) }
            Get-CIPPBaselineRemoteDomainTemplateState -Item $script:Item -TenantFilter $script:Tenant
        }
        Invoke-CIPPBaselineRemoteDomainTemplate -Remediate $null -TenantFilter $script:Tenant -Current $Prepared.Current
        Should -Invoke Set-CIPPRemoteDomain -Times 1 -Exactly -ParameterFilter { $TenantFilter -eq $script:Tenant -and $Settings.DomainName -eq 'partner.com' -and $Settings.AutoForwardEnabled -eq $false }
    }
}
