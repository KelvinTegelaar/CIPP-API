# Pester tests for assigning licences during offboarding: the job adds a Set-CIPPUserLicense step,
# licence removal (which runs later as its own task) keeps those licences, and a failed assignment
# is reported as a failed step without stopping the run.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'

    function New-GraphGetRequest { param($uri, $tenantid) }
    function New-GraphPostRequest { param($uri, $tenantid, $type, $body, [switch]$verbose) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) }
    function Start-CIPPOrchestrator { param($InputObject) }
    function Save-CIPPOffboardingSnapshot { param($TenantFilter, $UserID, $Username, $APIName, $Headers) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $headers, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }
    function Get-CIPPLicenseSkuName { param($SkuIds, $TenantFilter) @($SkuIds | ForEach-Object { [pscustomobject]@{ displayName = $_ } }) }
    function New-CIPPDbRequest { param($TenantFilter, $Type) }
    function Add-CIPPScheduledTask { param($Task, $hidden, $DisallowDuplicateName) }
    function Set-CIPPAsyncDeploymentStep { param($JobId, $Name, $StepIndex, $StepStatus, $Message) }
    function Write-Information { param($MessageData) }

    . (Join-Path $Public 'Test-CIPPHtmlIsEmpty.ps1')
    . (Join-Path $Public 'Invoke-CIPPOffboardingJob.ps1')
    . (Join-Path $Public 'Remove-CIPPLicense.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPActivityTriggers/Public/Entrypoints/Activity Triggers/Push-CIPPOffboardingTask.ps1')

    $script:ArchiveSku = 'ee02fd1b-340e-4a4b-b355-4a514e4c8943'
    $script:E3Sku = '05e9a617-0261-4cee-bb44-138d3ef5d965'
}

Describe 'Invoke-CIPPOffboardingJob licence assignment' {
    BeforeEach {
        $script:CapturedInput = $null
        Mock Write-LogMessage { }
        Mock Write-Information { }
        Mock Save-CIPPOffboardingSnapshot { }
        Mock New-GraphGetRequest { [pscustomobject]@{ id = 'user-id-1'; displayName = 'Pat Lee' } }
        Mock Start-CIPPOrchestrator { $script:CapturedInput = $InputObject; 'orch-1' }
    }

    It 'adds no assignment step when no licences are chosen' {
        $null = Invoke-CIPPOffboardingJob -TenantFilter 'contoso.com' -Username 'pat@contoso.com' -Options ([pscustomobject]@{ RemoveLicenses = $true })

        $script:CapturedInput.Batch.Cmdlet | Should -Not -Contain 'Set-CIPPUserLicense'
        @($script:CapturedInput.Batch.Where({ $_.Cmdlet -eq 'Remove-CIPPLicense' })[0].Parameters.KeepLicenses).Count | Should -Be 0
    }

    It 'assigns the chosen licences after removal and tells removal to keep them' {
        $Options = [pscustomobject]@{
            RemoveLicenses = $true
            AddLicenses    = @([pscustomobject]@{ label = 'Exchange Online Archiving'; value = $script:ArchiveSku })
        }
        $null = Invoke-CIPPOffboardingJob -TenantFilter 'contoso.com' -Username 'pat@contoso.com' -Options $Options

        $Cmdlets = @($script:CapturedInput.Batch.Cmdlet)
        $Cmdlets | Should -Contain 'Set-CIPPUserLicense'
        $Cmdlets.IndexOf('Set-CIPPUserLicense') | Should -BeGreaterThan $Cmdlets.IndexOf('Remove-CIPPLicense')
        $Assign = $script:CapturedInput.Batch.Where({ $_.Cmdlet -eq 'Set-CIPPUserLicense' })[0].Parameters
        $Assign.AddLicenses | Should -Be @($script:ArchiveSku)
        $Assign.UserId | Should -Be 'user-id-1'
        $Assign.TenantFilter | Should -Be 'contoso.com'
        $script:CapturedInput.Batch.Where({ $_.Cmdlet -eq 'Remove-CIPPLicense' })[0].Parameters.KeepLicenses | Should -Be @($script:ArchiveSku)
    }

    It 'tells the removal that waits for a OneDrive copy to keep them too' {
        $Options = [pscustomobject]@{
            RemoveLicenses = $true
            DisableSignIn  = $true
            OneDriveCopyTo = @([pscustomobject]@{ value = 'bob-id' })
            AddLicenses    = @([pscustomobject]@{ value = $script:ArchiveSku })
        }
        $null = Invoke-CIPPOffboardingJob -TenantFilter 'contoso.com' -Username 'pat@contoso.com' -Options $Options

        $script:CapturedInput.Batch.Where({ $_.Cmdlet -eq 'Remove-CIPPLicenseAfterOneDriveCopy' })[0].Parameters.KeepLicenses | Should -Be @($script:ArchiveSku)
    }

    It 'runs when assigning licences is the only action chosen' {
        $null = Invoke-CIPPOffboardingJob -TenantFilter 'contoso.com' -Username 'pat@contoso.com' -Options ([pscustomobject]@{ AddLicenses = @([pscustomobject]@{ value = $script:ArchiveSku }) })

        @($script:CapturedInput.Batch.Cmdlet) | Should -Be @('Set-CIPPUserLicense')
    }
}

Describe 'Remove-CIPPLicense keeps the licences offboarding assigns' {
    BeforeEach {
        $script:PostBody = $null
        $script:QueuedTask = $null
        Mock Write-LogMessage { }
        Mock Write-Information { }
        Mock New-GraphGetRequest {
            if ($uri -like '*memberOf*') { return @() }
            [pscustomobject]@{
                id                      = 'user-id-1'
                displayName             = 'Pat Lee'
                userPrincipalName       = 'pat@contoso.com'
                licenseAssignmentStates = @(
                    [pscustomobject]@{ skuId = $script:E3Sku; state = 'Active'; assignedByGroup = $null }
                    [pscustomobject]@{ skuId = $script:ArchiveSku; state = 'Active'; assignedByGroup = $null }
                )
            }
        }
        Mock New-GraphPostRequest { $script:PostBody = $body | ConvertFrom-Json }
        Mock New-CIPPDbRequest { }
        Mock Add-CIPPScheduledTask { $script:QueuedTask = $Task }
    }

    It 'removes every other directly assigned licence' {
        $null = Remove-CIPPLicense -userid 'user-id-1' -username 'pat@contoso.com' -TenantFilter 'contoso.com' -KeepLicenses @($script:ArchiveSku)

        @($script:PostBody.removeLicenses) | Should -Be @($script:E3Sku)
    }

    It 'passes the licences to keep on to the scheduled removal' {
        $Result = Remove-CIPPLicense -userid 'user-id-1' -username 'pat@contoso.com' -TenantFilter 'contoso.com' -KeepLicenses @($script:ArchiveSku) -Schedule

        $script:QueuedTask.Parameters.KeepLicenses | Should -Be @($script:ArchiveSku)
        $Result | Should -Not -Match $script:ArchiveSku
    }
}

Describe 'Push-CIPPOffboardingTask with a failed licence assignment' {
    BeforeAll {
        # The activity only runs CIPPCore cmdlets, so the real helper is loaded into a module of that name.
        $script:FakeCore = New-Module -Name CIPPCore -ArgumentList (Join-Path $Public 'Set-CIPPUserLicense.ps1') -ScriptBlock {
            param($Path)
            function Get-CippTable { param($tablename) @{} }
            function Get-CIPPAzDataTableEntity { param($Filter) }
            function New-GraphBulkRequest { param($tenantid, $Requests) }
            function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev) }
            . $Path
        } | Import-Module -PassThru -Force
    }

    AfterAll {
        Remove-Module -Name CIPPCore -Force -ErrorAction SilentlyContinue
    }

    It 'reports the step as failed with the reason and returns instead of throwing' {
        Mock -ModuleName CIPPCore New-GraphBulkRequest {
            @([pscustomobject]@{ id = 'user-id-1'; status = 400; body = [pscustomobject]@{ error = [pscustomobject]@{ message = 'Subscription does not have any available licenses.' } } })
        }
        Mock -ModuleName CIPPCore Write-LogMessage { }
        Mock Set-CIPPAsyncDeploymentStep { }
        Mock Write-Information { }
        $Item = [pscustomobject]@{
            FunctionName   = 'CIPPOffboardingTask'
            Cmdlet         = 'Set-CIPPUserLicense'
            Parameters     = @{ UserId = 'user-id-1'; UserPrincipalName = 'pat@contoso.com'; TenantFilter = 'contoso.com'; AddLicenses = @($script:ArchiveSku) }
            DeploymentId   = 'job-1'
            DeploymentName = 'pat@contoso.com'
            StepIndex      = 3
        }

        $Result = Push-CIPPOffboardingTask -Item $Item

        $Result | Should -Match 'Failed to assign licenses for user pat@contoso.com: Subscription does not have any available licenses'
        Should -Invoke Set-CIPPAsyncDeploymentStep -Times 1 -Exactly -ParameterFilter { $StepStatus -eq 'failed' -and $StepIndex -eq 3 }
    }
}
