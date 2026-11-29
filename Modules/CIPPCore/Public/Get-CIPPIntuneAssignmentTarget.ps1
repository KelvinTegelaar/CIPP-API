function Get-CIPPIntuneAssignmentTarget {
    <#
    .SYNOPSIS
        The include targets one of the broad AssignTo options produces for a given policy type.

    .DESCRIPTION
        Remediation (Set-CIPPAssignedPolicy) and the assignment comparison
        (Compare-CIPPIntuneAssignments) both read the broad targets through this function, so what
        the comparison asserts is what remediation writes. A comparison expecting a target
        remediation never produces is a deviation no run can clear - the same invariant
        Get-CIPPIntuneAssignTarget exists to protect, one level further down.

        App Protection and managed app configuration are served by Intune's MAM service rather than
        the device management service, and it accepts only groupAssignmentTarget and
        exclusionGroupAssignmentTarget - an assign carrying allLicensedUsersAssignmentTarget or
        allDevicesAssignmentTarget is rejected outright. The portal offers only "Add groups" there,
        and the MAM service does not resolve the All Users virtual group: a policy assigned to it
        targets no user. Neither broad target can be expressed, so both are reported as unsupported.

        Device Preparation profiles (Autopilot device preparation) start when an assigned user signs
        in during OOBE, so the assignment surface is user groups only - the portal picker offers the
        well-known All Users virtual group and no All Devices equivalent. The device management
        service stores that group as allLicensedUsersAssignmentTarget.

        'customGroup' and 'On' produce no broad target: the caller resolves group names itself.

    .PARAMETER AssignTo
        The canonical AssignTo value from Get-CIPPIntuneAssignTarget.

    .PARAMETER PolicyType
        The policy's type. Accepts either the CIPP template type ('AppProtection') or the Graph
        collection segment ('iosManagedAppProtections'), because the two callers speak in different
        vocabularies.

    .OUTPUTS
        PSCustomObject with:
            Targets     - the target objects to assign, in order
            Unsupported - a message when the requested target cannot be expressed for this policy
                          type, otherwise $null
            Dropped     - targets that were requested but cannot be expressed, where the rest of
                          the request still can
            GroupNames  - display names for Intune's virtual groups, keyed by id, so the comparison
                          can name them instead of printing a bare GUID
            Equivalents - assignment types that express the same audience as a broad group target,
                          keyed by that target's group id. Remediation keeps writing the group
                          target; the comparison accepts either shape.

    .EXAMPLE
        Get-CIPPIntuneAssignmentTarget -AssignTo 'allLicensedUsers' -PolicyType 'iosManagedAppProtections'

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [string]$AssignTo,
        [string]$PolicyType
    )

    # Intune's well-known virtual group for "all users"; the device management service reads it back
    # as allLicensedUsersAssignmentTarget.
    $AllUsersGroupId = 'acacacac-9df4-4c7d-9d50-4ef0226f57a9'

    $MamPolicyTypes = @(
        'AppProtection'
        'managedAppPolicies'
        'iosManagedAppProtections'
        'androidManagedAppProtections'
        'windowsManagedAppProtections'
        'targetedManagedAppConfigurations'
    )
    $IsMam = $MamPolicyTypes -contains $PolicyType

    # Policy types whose assignment surface is user groups only. Device Preparation deployments
    # trigger on the enrolling user, so a device audience cannot be expressed for them at all.
    # Apple enrollment type profiles apply to the enrolling user the same way - the portal's
    # picker offers user groups and nothing else.
    $UserGroupOnlyTypes = @(
        'DevicePrepProfile'
        'AppleEnrollmentTypeProfile'
    )
    $IsUserGroupOnly = $UserGroupOnlyTypes -contains $PolicyType

    $AllUsersTarget = if ($IsUserGroupOnly) {
        @{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = $AllUsersGroupId }
    } else {
        @{ '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget' }
    }
    $AllDevicesTarget = @{ '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget' }

    $Targets = [System.Collections.Generic.List[object]]::new()
    $Dropped = [System.Collections.Generic.List[string]]::new()
    $Unsupported = $null

    switch ($AssignTo) {
        { $IsMam -and $_ -in 'allLicensedUsers', 'AllDevices', 'AllDevicesAndUsers' } {
            $Unsupported = "Intune can only assign app protection and app configuration policies to groups, not to all users or all devices. Assign this policy to a group instead, for example a dynamic group of all users."
            break
        }
        'allLicensedUsers' {
            $Targets.Add($AllUsersTarget)
        }
        'AllDevices' {
            if ($IsUserGroupOnly) {
                $Unsupported = "'$PolicyType' deployments start when an assigned user signs in, so they cannot be assigned to All Devices. Assign to all users instead."
            } else {
                $Targets.Add($AllDevicesTarget)
            }
        }
        'AllDevicesAndUsers' {
            if ($IsUserGroupOnly) {
                # The users half is still expressible, so honour it rather than failing the whole
                # assignment over a target this policy type has no concept of.
                $Dropped.Add('All Devices')
            } else {
                $Targets.Add($AllDevicesTarget)
            }
            $Targets.Add($AllUsersTarget)
        }
    }

    # Virtual groups are not in the directory, so a lookup by id finds nothing to name them with.
    # Named even when not expected, so a stale MAM assignment to it reads as All Users, not a GUID.
    $GroupNames = @{ $AllUsersGroupId = 'All Users' }
    $Equivalents = @{}
    if ($Targets.groupId -contains $AllUsersGroupId) {
        $Equivalents[$AllUsersGroupId] = @('#microsoft.graph.allLicensedUsersAssignmentTarget')
    }

    [PSCustomObject]@{
        Targets     = @($Targets)
        Unsupported = $Unsupported
        Dropped     = @($Dropped)
        GroupNames  = $GroupNames
        Equivalents = $Equivalents
        IsMam       = $IsMam
    }
}
