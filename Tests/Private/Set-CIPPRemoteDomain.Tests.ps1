BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, $useSystemMailbox) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev) }
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Set-CIPPRemoteDomain.ps1' -File |
        Select-Object -First 1 -ExpandProperty FullName
    . $FunctionPath

    $script:Existing = @(
        [pscustomobject]@{ Name = 'Default'; DomainName = '*'; Guid = 'guid-default' }
        [pscustomobject]@{ Name = 'Contoso'; DomainName = 'contoso.com'; Guid = 'guid-contoso' }
    )
}

Describe 'Set-CIPPRemoteDomain' {
    BeforeEach {
        Mock Write-LogMessage { }
        Mock New-ExoRequest { }
        Mock New-ExoRequest { $script:Existing } -ParameterFilter { $cmdlet -eq 'Get-RemoteDomain' }
    }

    It 'creates the remote domain when no domain name matches, then applies the settings' {
        $Result = Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ Name = 'Fabrikam'; DomainName = 'fabrikam.com'; AutoForwardEnabled = $false })
        $Result | Should -Be 'Created remote domain fabrikam.com.'
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'New-RemoteDomain' -and $cmdParams.Name -eq 'Fabrikam' -and $cmdParams.DomainName -eq 'fabrikam.com' }
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' -and $cmdParams.Identity -eq 'Fabrikam' -and $cmdParams.AutoForwardEnabled -eq $false }
    }

    It 'with ExistingOnly throws not-found instead of creating a missing remote domain' {
        { Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ DomainName = 'fabrikam.com'; AutoForwardEnabled = $false }) -ExistingOnly } |
            Should -Throw -ExceptionType ([System.Management.Automation.ItemNotFoundException])
        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -in 'New-RemoteDomain', 'Set-RemoteDomain' }
    }

    It 'names a new remote domain after its domain when no name is given' {
        Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ DomainName = 'fabrikam.com' })
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'New-RemoteDomain' -and $cmdParams.Name -eq 'fabrikam.com' }
        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' }
    }

    It 'updates the remote domain that already covers the domain name, by its Guid, without renaming it' {
        $Result = Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ Name = 'Contoso Ltd'; DomainName = 'contoso.com'; AllowedOOFType = 'None' })
        $Result | Should -Be 'Updated remote domain contoso.com.'
        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -eq 'New-RemoteDomain' }
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' -and $cmdParams.Identity -eq 'guid-contoso' -and -not $cmdParams.ContainsKey('Name') -and $cmdParams.AllowedOOFType -eq 'None' }
    }

    It 'renames an existing remote domain only with ExistingOnly' {
        Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ Name = 'Contoso Ltd'; DomainName = 'contoso.com' }) -ExistingOnly
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' -and $cmdParams.Name -eq 'Contoso Ltd' }
    }

    It 'reads settings from a dictionary body' {
        Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([ordered]@{ DomainName = 'contoso.com'; AutoForwardEnabled = $false })
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' -and $cmdParams.AutoForwardEnabled -eq $false }
    }

    It 'says the remote domain was created when its settings then fail' {
        Mock New-ExoRequest { throw 'bad character set' } -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' }
        { Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ DomainName = 'fabrikam.com'; CharacterSet = 'nope' }) } |
            Should -Throw '*fabrikam.com was created*bad character set*'
    }

    It 'never renames the Default remote domain' {
        Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ Name = 'Everything'; DomainName = '*'; AutoForwardEnabled = $false })
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' -and $cmdParams.Identity -eq 'guid-default' -and -not $cmdParams.ContainsKey('Name') }
    }

    It 'leaves settings that are not supplied alone' {
        Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ DomainName = 'contoso.com'; NDREnabled = $true; Guid = 'ignored'; IsInternal = $true })
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' -and (@($cmdParams.Keys | Sort-Object) -join ',') -eq 'Identity,NDREnabled' }
    }

    It 'reads a flag sent as text (<Value> -> <Expected>)' -ForEach @(
        @{ Value = 'false'; Expected = $false }
        @{ Value = 'true'; Expected = $true }
    ) {
        Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ DomainName = 'contoso.com'; AutoReplyEnabled = $Value })
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' -and $cmdParams.AutoReplyEnabled -is [bool] -and $cmdParams.AutoReplyEnabled -eq $Expected }
    }

    It 'sends an unset TNEF choice as null and skips other blank flags' {
        Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ DomainName = 'contoso.com'; TNEFEnabled = $null; AutoReplyEnabled = $null })
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' -and $cmdParams.ContainsKey('TNEFEnabled') -and $null -eq $cmdParams.TNEFEnabled -and -not $cmdParams.ContainsKey('AutoReplyEnabled') }
    }

    It 'clears a blank character set and unwraps a form option' {
        Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ DomainName = 'contoso.com'; CharacterSet = ''; AllowedOOFType = [pscustomobject]@{ label = 'x'; value = 'External' } })
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RemoteDomain' -and $cmdParams.ContainsKey('CharacterSet') -and $null -eq $cmdParams.CharacterSet -and $cmdParams.AllowedOOFType -eq 'External' }
    }

    It 'refuses a missing domain name and an unknown out of office type before calling Exchange' {
        { Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ Name = 'x' }) } | Should -Throw -ExceptionType ([System.ArgumentException])
        { Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ DomainName = 'contoso.com'; AllowedOOFType = 'Bogus' }) } | Should -Throw -ExceptionType ([System.ArgumentException])
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'logs the write for the tenant' {
        Set-CIPPRemoteDomain -TenantFilter 'tenant.com' -Settings ([pscustomobject]@{ DomainName = 'contoso.com'; NDREnabled = $true }) -APIName 'Test'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $tenant -eq 'tenant.com' -and $API -eq 'Test' -and $sev -eq 'Info' }
    }
}
