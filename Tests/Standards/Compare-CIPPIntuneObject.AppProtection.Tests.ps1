# Pester tests for Compare-CIPPIntuneObject -CompareType 'AppProtection': a selected-apps policy
# whose target apps differ from the template's must report drift, without Intune's per-app ids and
# versions or the app order counting as a difference.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntuneCompareExclusions.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Compare-CIPPIntuneObject.ps1')

    function New-App {
        param($BundleId, $Version = '-1')
        [pscustomobject]@{
            id                  = "$BundleId.ios"
            version             = $Version
            mobileAppIdentifier = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.iosMobileAppIdentifier'; bundleId = $BundleId }
        }
    }
    function New-Policy {
        param($Apps, $AppGroupType = 'selectedPublicApps')
        [pscustomobject]@{ displayName = 'iOS APP'; pinRequired = $true; appGroupType = $AppGroupType; apps = @($Apps); deployedAppCount = @($Apps).Count }
    }
}

Describe 'Compare-CIPPIntuneObject -CompareType AppProtection target apps' {
    It 'reports a selected app that is missing from the policy' {
        $Template = New-Policy -Apps (New-App 'com.microsoft.office.outlook'), (New-App 'com.microsoft.skype.teams')
        $Policy = New-Policy -Apps (New-App 'com.microsoft.office.outlook')

        $Result = @(Compare-CIPPIntuneObject -ReferenceObject $Template -DifferenceObject $Policy -CompareType 'AppProtection')

        $Result.Count | Should -Be 1
        $Result[0].Property | Should -Be 'apps'
        $Result[0].ExpectedValue | Should -Be 'com.microsoft.office.outlook, com.microsoft.skype.teams'
        $Result[0].ReceivedValue | Should -Be 'com.microsoft.office.outlook'
    }

    It 'reports a policy that targets no apps at all' {
        $Template = New-Policy -Apps (New-App 'com.microsoft.office.outlook')
        $Policy = New-Policy -Apps @()

        $Result = @(Compare-CIPPIntuneObject -ReferenceObject $Template -DifferenceObject $Policy -CompareType 'AppProtection')

        $Result.Property | Should -Be 'apps'
        $Result.ReceivedValue | Should -Be ''
    }

    It 'ignores app order, ids and versions' {
        $Template = New-Policy -Apps (New-App 'com.microsoft.office.outlook'), (New-App 'com.microsoft.skype.teams')
        $Policy = New-Policy -Apps (New-App 'com.microsoft.skype.teams' -Version '8'), (New-App 'com.microsoft.office.outlook' -Version '3')

        Compare-CIPPIntuneObject -ReferenceObject $Template -DifferenceObject $Policy -CompareType 'AppProtection' | Should -BeNullOrEmpty
    }

    It 'skips the app list for <Case>' -ForEach @(
        @{ Case = 'an app group Intune fills itself'; Template = { New-Policy -Apps (New-App 'com.microsoft.office.outlook') -AppGroupType 'allMicrosoftApps' } }
        @{ Case = 'a template captured without apps'; Template = { New-Policy -Apps @() } }
    ) {
        $Policy = New-Policy -Apps (New-App 'com.microsoft.skype.teams') -AppGroupType (& $Template).appGroupType

        Compare-CIPPIntuneObject -ReferenceObject (& $Template) -DifferenceObject $Policy -CompareType 'AppProtection' | Should -BeNullOrEmpty
    }

    It 'skips the app list when the policy was read without its apps (<Case>)' -ForEach @(
        @{ Case = 'no property'; Policy = { New-Policy -Apps @() | Select-Object * -ExcludeProperty apps } }
        @{ Case = 'projected to null'; Policy = { $P = New-Policy -Apps @(); $P.apps = $null; $P } }
    ) {
        $Template = New-Policy -Apps (New-App 'com.microsoft.office.outlook')

        Compare-CIPPIntuneObject -ReferenceObject $Template -DifferenceObject (& $Policy) -CompareType 'AppProtection' | Should -BeNullOrEmpty
    }

    It 'compares Android package ids from JSON input' {
        $Template = '{"appGroupType":"selectedPublicApps","apps":[{"mobileAppIdentifier":{"packageId":"com.microsoft.office.outlook"}}]}'
        $Policy = '{"appGroupType":"selectedPublicApps","apps":[{"mobileAppIdentifier":{"packageId":"com.microsoft.teams"}}]}'

        $Result = @(Compare-CIPPIntuneObject -ReferenceObject $Template -DifferenceObject $Policy -CompareType 'AppProtection')

        $Result.ExpectedValue | Should -Be 'com.microsoft.office.outlook'
        $Result.ReceivedValue | Should -Be 'com.microsoft.teams'
    }
}
