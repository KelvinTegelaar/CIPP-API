# Pester tests for the PublishedInPolicies column of Invoke-ListSensitivityLabel

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Path = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-SensitivityLabel'

    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function Get-NormalizedError { param($Message) $Message }
    function New-ExoRequest {
        [CmdletBinding()]
        param($tenantid, $cmdlet, [switch]$Compliance)
        if ($cmdlet -eq $script:FailedRead) {
            Write-Error 'Failed to get the Compliance URL'
            return
        }
        if ($cmdlet -eq 'Get-Label') { $script:Labels } else { $script:Policies }
    }

    . (Join-Path $Path 'Invoke-ListSensitivityLabel.ps1')

    function Get-PublishedIn {
        $Request = [pscustomobject]@{ Query = [pscustomobject]@{ tenantFilter = 'contoso.onmicrosoft.com' } }
        $Response = Invoke-ListSensitivityLabel -Request $Request -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $Result = @{}
        foreach ($Row in $Response.Body) { $Result[$Row.DisplayName] = $Row.PublishedInPolicies }
        $Result
    }
}

Describe 'Invoke-ListSensitivityLabel PublishedInPolicies' {
    BeforeEach {
        $script:FailedRead = $null
        $script:Labels = @(
            # Created by CIPP: Name is the display name, Guid is different
            [pscustomobject]@{ DisplayName = 'Internal'; Name = 'Internal'; Guid = '11111111-1111-1111-1111-111111111111'; ImmutableId = '11111111-1111-1111-1111-111111111111' }
            # Created in the Purview portal: Name is a Guid that differs from the label's Guid
            [pscustomobject]@{ DisplayName = 'Finance'; Name = '6cc4647d-0000-0000-0000-000000000001'; Guid = '22222222-2222-2222-2222-222222222222'; ImmutableId = '22222222-2222-2222-2222-222222222222' }
            # Microsoft default label: Name equals Guid
            [pscustomobject]@{ DisplayName = 'Public'; Name = '33333333-3333-3333-3333-333333333333'; Guid = '33333333-3333-3333-3333-333333333333'; ImmutableId = '33333333-3333-3333-3333-333333333333' }
            [pscustomobject]@{ DisplayName = 'Unpublished'; Name = 'Unpublished'; Guid = '44444444-4444-4444-4444-444444444444'; ImmutableId = '44444444-4444-4444-4444-444444444444' }
        )
        $script:Policies = @(
            [pscustomobject]@{
                Name         = 'Global sensitivity label policy'
                ImmutableId  = '99999999-9999-9999-9999-999999999999'
                Labels       = @('Internal', '6cc4647d-0000-0000-0000-000000000001', '33333333-3333-3333-3333-333333333333')
                ScopedLabels = @('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222', '33333333-3333-3333-3333-333333333333')
            }
            [pscustomobject]@{
                Name         = 'Finance team'
                ImmutableId  = '88888888-8888-8888-8888-888888888888'
                Labels       = @('6cc4647d-0000-0000-0000-000000000001')
                ScopedLabels = @('22222222-2222-2222-2222-222222222222')
            }
        )
    }

    It 'lists the policy for a label created by CIPP (Name is the display name)' {
        (Get-PublishedIn)['Internal'] | Should -Be 'Global sensitivity label policy'
    }

    It 'lists the policy for a label created in the portal (Name is a Guid)' {
        (Get-PublishedIn)['Finance'] | Should -Be @('Global sensitivity label policy', 'Finance team')
    }

    It 'lists the policy for a Microsoft default label (Name equals Guid)' {
        (Get-PublishedIn)['Public'] | Should -Be 'Global sensitivity label policy'
    }

    It 'lists each policy once for a label in two policies' {
        $Result = Get-PublishedIn
        @($Result['Finance']).Count | Should -Be 2
    }

    It 'leaves a label in no policy empty' {
        (Get-PublishedIn)['Unpublished'] | Should -BeNullOrEmpty
    }

    It 'matches through Labels alone and through ScopedLabels alone' {
        $script:Policies = @(
            [pscustomobject]@{ Name = 'Names only'; Labels = @('Internal') }
            [pscustomobject]@{ Name = 'Guids only'; ScopedLabels = @('11111111-1111-1111-1111-111111111111') }
        )
        (Get-PublishedIn)['Internal'] | Should -Be @('Names only', 'Guids only')
    }

    It 'returns an error when <FailedRead> reports a non-terminating error' -ForEach @(
        @{ FailedRead = 'Get-Label' }
        @{ FailedRead = 'Get-LabelPolicy' }
    ) {
        $script:FailedRead = $FailedRead
        $Request = [pscustomobject]@{ Query = [pscustomobject]@{ tenantFilter = 'contoso.onmicrosoft.com' } }

        $Response = Invoke-ListSensitivityLabel -Request $Request -TriggerMetadata $null -ErrorAction Continue

        $Response.StatusCode | Should -Be 500
        $Response.Body | Should -Be 'Failed to get the Compliance URL'
    }

    It 'answers 200 with every label empty when the tenant has no policies' {
        $script:Policies = $null
        $Result = Get-PublishedIn
        $Result.Count | Should -Be 4
        foreach ($Name in $Result.Keys) { $Result[$Name] | Should -BeNullOrEmpty -Because $Name }
    }
}
