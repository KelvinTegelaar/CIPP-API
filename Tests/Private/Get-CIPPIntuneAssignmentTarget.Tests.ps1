# Pester tests for Get-CIPPIntuneAssignmentTarget.
#
# Intune's MAM service, which serves App Protection and managed app configuration, accepts only
# group targets - an assign carrying allLicensedUsersAssignmentTarget or allDevicesAssignmentTarget
# is rejected outright. This is the one place that difference is expressed, because both the
# assignment write and the assignment comparison read it from here.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntuneAssignmentTarget.ps1')

    $script:AllUsersGroupId = 'acacacac-9df4-4c7d-9d50-4ef0226f57a9'
}

Describe 'Get-CIPPIntuneAssignmentTarget' {

    Context 'device management policy types' {
        It 'uses the broad targets for <AssignTo>' -ForEach @(
            @{ AssignTo = 'allLicensedUsers'; Expected = @('#microsoft.graph.allLicensedUsersAssignmentTarget') }
            @{ AssignTo = 'AllDevices'; Expected = @('#microsoft.graph.allDevicesAssignmentTarget') }
            @{ AssignTo = 'AllDevicesAndUsers'; Expected = @('#microsoft.graph.allDevicesAssignmentTarget', '#microsoft.graph.allLicensedUsersAssignmentTarget') }
        ) {
            $Result = Get-CIPPIntuneAssignmentTarget -AssignTo $AssignTo -PolicyType 'deviceConfigurations'

            @($Result.Targets | ForEach-Object { $_.'@odata.type' }) | Should -Be $Expected
            $Result.Unsupported | Should -BeNullOrEmpty
            $Result.Dropped | Should -BeNullOrEmpty
        }

        It 'produces no broad target for <AssignTo>, which the caller resolves itself' -ForEach @(
            @{ AssignTo = 'customGroup' }
            @{ AssignTo = 'On' }
            @{ AssignTo = '' }
        ) {
            $Result = Get-CIPPIntuneAssignmentTarget -AssignTo $AssignTo -PolicyType 'deviceConfigurations'

            $Result.Targets | Should -BeNullOrEmpty
            $Result.Unsupported | Should -BeNullOrEmpty
        }
    }

    Context 'MAM policy types' {
        It 'recognises <PolicyType> as MAM' -ForEach @(
            @{ PolicyType = 'AppProtection' }
            @{ PolicyType = 'managedAppPolicies' }
            @{ PolicyType = 'iosManagedAppProtections' }
            @{ PolicyType = 'androidManagedAppProtections' }
            @{ PolicyType = 'windowsManagedAppProtections' }
            @{ PolicyType = 'targetedManagedAppConfigurations' }
        ) {
            (Get-CIPPIntuneAssignmentTarget -AssignTo 'allLicensedUsers' -PolicyType $PolicyType).IsMam |
                Should -BeTrue
        }

        It 'does not treat device-side app configuration as MAM' {
            # mobileAppConfigurations targets enrolled devices and goes through device management.
            (Get-CIPPIntuneAssignmentTarget -AssignTo 'allLicensedUsers' -PolicyType 'mobileAppConfigurations').IsMam |
                Should -BeFalse
        }

        # The portal offers only "Add groups", the service rejects the broad target classes, and a
        # policy assigned to the All Users virtual group targets no user.
        It 'refuses <AssignTo>' -ForEach @(
            @{ AssignTo = 'allLicensedUsers' }
            @{ AssignTo = 'AllDevices' }
            @{ AssignTo = 'AllDevicesAndUsers' }
        ) {
            $Result = Get-CIPPIntuneAssignmentTarget -AssignTo $AssignTo -PolicyType 'iosManagedAppProtections'

            $Result.Targets | Should -BeNullOrEmpty
            $Result.Dropped | Should -BeNullOrEmpty
            $Result.Equivalents.Count | Should -Be 0
            $Result.Unsupported | Should -BeLike '*only assign app protection and app configuration policies to groups*'
        }

        It 'refuses all users on app configuration policies too' {
            (Get-CIPPIntuneAssignmentTarget -AssignTo 'allLicensedUsers' -PolicyType 'targetedManagedAppConfigurations').Unsupported |
                Should -Not -BeNullOrEmpty
        }

        It 'still names the virtual group, so a stale assignment to it is reported as All Users' {
            (Get-CIPPIntuneAssignmentTarget -AssignTo 'allLicensedUsers' -PolicyType 'iosManagedAppProtections').GroupNames[$script:AllUsersGroupId] |
                Should -Be 'All Users'
        }
    }

    Context 'Device Preparation profiles' {
        # Device Preparation deployments start when an assigned user signs in during OOBE, so the
        # assignment surface is user groups only - the broad virtual targets leave the profile
        # without an effective assignment even when Graph accepts the assign call.

        It 'expresses the users half of AllDevicesAndUsers as a group assignment on the All Users virtual group' {
            $Result = Get-CIPPIntuneAssignmentTarget -AssignTo 'AllDevicesAndUsers' -PolicyType 'DevicePrepProfile'

            @($Result.Targets).Count | Should -Be 1
            $Result.Targets[0].'@odata.type' | Should -Be '#microsoft.graph.groupAssignmentTarget'
            $Result.Targets[0].groupId | Should -Be $script:AllUsersGroupId
            $Result.Unsupported | Should -BeNullOrEmpty
            $Result.Dropped | Should -Be @('All Devices')
        }

        It 'reports All Devices as unsupported rather than writing a target that never triggers' {
            $Result = Get-CIPPIntuneAssignmentTarget -AssignTo 'AllDevices' -PolicyType 'DevicePrepProfile'

            $Result.Targets | Should -BeNullOrEmpty
            $Result.Unsupported | Should -BeLike '*cannot be assigned to All Devices*'
        }

        It 'names the virtual group so it is not reported as a bare GUID' {
            $Result = Get-CIPPIntuneAssignmentTarget -AssignTo 'AllDevicesAndUsers' -PolicyType 'DevicePrepProfile'

            $Result.GroupNames[$script:AllUsersGroupId] | Should -Be 'All Users'
        }

        It 'is not treated as MAM' {
            (Get-CIPPIntuneAssignmentTarget -AssignTo 'allLicensedUsers' -PolicyType 'DevicePrepProfile').IsMam |
                Should -BeFalse
        }

        It 'accepts allLicensedUsersAssignmentTarget as an equivalent of the All Users group' {
            # A working All users assignment is reported back under that type, so a comparison
            # that only accepts the group target flags it as a deviation on every run.
            $Result = Get-CIPPIntuneAssignmentTarget -AssignTo 'allLicensedUsers' -PolicyType 'DevicePrepProfile'

            $Result.Equivalents[$script:AllUsersGroupId] | Should -Be @('#microsoft.graph.allLicensedUsersAssignmentTarget')
        }

        It 'declares no equivalents when no broad target was produced' -ForEach @(
            @{ AssignTo = 'customGroup' }
            @{ AssignTo = 'AllDevices' }
        ) {
            (Get-CIPPIntuneAssignmentTarget -AssignTo $AssignTo -PolicyType 'DevicePrepProfile').Equivalents.Count |
                Should -Be 0
        }
    }
}
