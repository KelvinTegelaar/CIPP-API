# Pester tests for the offboarding option that schedules a Sherweb decrease for each removed licence.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'

    function New-GraphGetRequest { param($uri, $tenantid) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) }
    function Start-CIPPOrchestrator { param($InputObject) }
    function Save-CIPPOffboardingSnapshot { param($TenantFilter, $UserID, $Username, $APIName, $Headers) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $headers, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }
    function New-CIPPDbRequest { param($TenantFilter, $Type) }
    function Get-SherwebCurrentSubscription { param($TenantFilter, $CustomerId, $SKU, $ProductName) }
    function Add-SherwebScheduledLicenseRemoval { param($TenantFilter, $SKU, $Remove, $DaysAfterRenewal, $Headers) }
    function Write-Information { param($MessageData) }

    . (Join-Path $Public 'Test-CIPPHtmlIsEmpty.ps1')
    . (Join-Path $Public 'Invoke-CIPPOffboardingJob.ps1')
    . (Join-Path $Public 'Add-CIPPSherwebLicenseDecrease.ps1')
    . (Join-Path $RepoRoot 'Modules/CippExtensions/Public/Sherweb/Get-SherwebLicenseMatch.ps1')

    $script:E3 = '05e9a617-0261-4cee-bb44-138d3ef5d965'
    $script:Visio = 'c5928f49-12ba-48f7-ada3-0d743a3601d5'
}

Describe 'Invoke-CIPPOffboardingJob Sherweb decrease option' {
    BeforeEach {
        $script:CapturedInput = $null
        Mock Write-LogMessage { }
        Mock New-GraphGetRequest { [pscustomobject]@{ id = 'user-id-1'; displayName = 'Pat Lee' } }
        Mock Start-CIPPOrchestrator { $script:CapturedInput = $InputObject; 'orch-1' }
    }

    It 'adds no Sherweb step when the option is off' {
        $null = Invoke-CIPPOffboardingJob -TenantFilter 'contoso.com' -Username 'pat@contoso.com' -Options ([pscustomobject]@{ RemoveLicenses = $true })

        $script:CapturedInput.Batch.Cmdlet | Should -Not -Contain 'Add-CIPPSherwebLicenseDecrease'
    }

    It 'adds no Sherweb step when licences are not being removed' {
        $null = Invoke-CIPPOffboardingJob -TenantFilter 'contoso.com' -Username 'pat@contoso.com' -Options ([pscustomobject]@{ DisableSignIn = $true; SherwebDecrease = $true })

        $script:CapturedInput.Batch.Cmdlet | Should -Not -Contain 'Add-CIPPSherwebLicenseDecrease'
    }

    It 'adds the step before licence removal and passes the kept licences' {
        $Options = [pscustomobject]@{
            RemoveLicenses  = $true
            SherwebDecrease = $true
            AddLicenses     = @([pscustomobject]@{ value = $script:Visio })
        }
        $null = Invoke-CIPPOffboardingJob -TenantFilter 'contoso.com' -Username 'pat@contoso.com' -Options $Options

        $Cmdlets = @($script:CapturedInput.Batch.Cmdlet)
        $Cmdlets.IndexOf('Add-CIPPSherwebLicenseDecrease') | Should -BeGreaterOrEqual 0
        $Cmdlets.IndexOf('Add-CIPPSherwebLicenseDecrease') | Should -BeLessThan $Cmdlets.IndexOf('Remove-CIPPLicense')
        $Step = $script:CapturedInput.Batch.Where({ $_.Cmdlet -eq 'Add-CIPPSherwebLicenseDecrease' })[0].Parameters
        $Step.UserID | Should -Be 'user-id-1'
        $Step.KeepLicenses | Should -Be @($script:Visio)
    }
}

Describe 'Add-CIPPSherwebLicenseDecrease' {
    BeforeEach {
        $script:Scheduled = [System.Collections.Generic.List[string]]::new()
        Mock Write-LogMessage { }
        Mock New-GraphGetRequest {
            [pscustomobject]@{ licenseAssignmentStates = @(
                    [pscustomobject]@{ skuId = $script:E3; state = 'Active' }
                    [pscustomobject]@{ skuId = $script:Visio; state = 'Active' }
                )
            }
        }
        Mock New-CIPPDbRequest {
            @(
                [pscustomobject]@{ skuId = $script:E3; License = 'Office 365 E3' }
                [pscustomobject]@{ skuId = $script:Visio; License = 'Visio Plan 2' }
            )
        }
        Mock Get-SherwebCurrentSubscription {
            @([pscustomobject]@{ sku = 'SW-E3'; productName = 'Office 365 E3'; quantity = 10 })
        }
        Mock Add-SherwebScheduledLicenseRemoval { $script:Scheduled.Add("$SKU/$Remove"); "Scheduled a decrease for $SKU" }
    }

    It 'schedules one decrease of 1 per mapped licence and skips the unmapped one' {
        $Result = @(Add-CIPPSherwebLicenseDecrease -TenantFilter 'contoso.com' -UserID 'user-id-1' -Username 'pat@contoso.com')

        @($script:Scheduled) | Should -Be @('SW-E3/1')
        $Result | Should -Contain 'Scheduled a decrease for SW-E3'
        @($Result | Where-Object { $_ -like 'Skipped Sherweb decrease for Visio Plan 2:*' }).Count | Should -Be 1
        @($Result | Where-Object { $_ -match '^(Error|Failed)' }).Count | Should -Be 0
    }

    It 'does not decrease a kept licence' {
        $null = Add-CIPPSherwebLicenseDecrease -TenantFilter 'contoso.com' -UserID 'user-id-1' -Username 'pat@contoso.com' -KeepLicenses @($script:E3)

        $script:Scheduled.Count | Should -Be 0
    }

    It 'skips a licence matched by more than one Sherweb subscription' {
        Mock Get-SherwebCurrentSubscription {
            @(
                [pscustomobject]@{ sku = 'SW-E3-M'; productName = 'Office 365 E3' }
                [pscustomobject]@{ sku = 'SW-E3-A'; productName = 'Office 365 E3' }
            )
        }
        $Result = @(Add-CIPPSherwebLicenseDecrease -TenantFilter 'contoso.com' -UserID 'user-id-1' -Username 'pat@contoso.com')

        $script:Scheduled.Count | Should -Be 0
        @($Result | Where-Object { $_ -like '*more than one Sherweb subscription*' }).Count | Should -Be 1
    }

    It 'reports a refused decrease as skipped with the decrease path''s own message' {
        Mock Add-SherwebScheduledLicenseRemoval { throw [System.ArgumentException]::new('The subscription has no renewal date.') }
        $Result = @(Add-CIPPSherwebLicenseDecrease -TenantFilter 'contoso.com' -UserID 'user-id-1' -Username 'pat@contoso.com')

        $Result | Should -Contain 'Skipped Sherweb decrease for Office 365 E3: The subscription has no renewal date.'
    }

    It 'reports a failed decrease as a failed line and still handles the other licences' {
        Mock Get-SherwebCurrentSubscription {
            @(
                [pscustomobject]@{ sku = 'SW-E3'; productName = 'Office 365 E3' }
                [pscustomobject]@{ sku = 'SW-VISIO'; productName = 'Visio Plan 2' }
            )
        }
        Mock Add-SherwebScheduledLicenseRemoval {
            if ($SKU -eq 'SW-E3') { throw 'Sherweb returned 500' }
            $script:Scheduled.Add("$SKU/$Remove"); "Scheduled a decrease for $SKU"
        }
        $Result = @(Add-CIPPSherwebLicenseDecrease -TenantFilter 'contoso.com' -UserID 'user-id-1' -Username 'pat@contoso.com')

        @($Result | Where-Object { $_ -like 'Failed to schedule Sherweb decrease for Office 365 E3:*' }).Count | Should -Be 1
        @($script:Scheduled) | Should -Be @('SW-VISIO/1')
        Should -Invoke Write-LogMessage -ParameterFilter { $sev -eq 'Error' } -Times 1 -Exactly
    }

    It 'skips without an error when the tenant is not mapped to Sherweb' {
        Mock Get-SherwebCurrentSubscription { throw [System.Management.Automation.ItemNotFoundException]::new('No Sherweb mapping found') }
        $Result = @(Add-CIPPSherwebLicenseDecrease -TenantFilter 'contoso.com' -UserID 'user-id-1' -Username 'pat@contoso.com')

        $Result.Count | Should -Be 1
        $Result[0] | Should -BeLike 'Skipped*not mapped to a Sherweb customer*'
        Should -Invoke Add-SherwebScheduledLicenseRemoval -Times 0 -Exactly
    }
}
