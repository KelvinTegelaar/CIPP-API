function Get-CIPPJITAdminApprovalRule {
    <#
    .SYNOPSIS
        Returns the JIT admin approval rules from the JITAdminSettings config row, in order
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param($Settings)

    if ($Settings.ApprovalRules) {
        $Rules = @($Settings.ApprovalRules | ConvertFrom-Json)
    } else {
        # Settings saved before rule lists hold a single rule in their own columns
        $Rules = @([pscustomobject]@{
                ApprovalTenants      = @(if ($Settings.ApprovalTenants) { $Settings.ApprovalTenants | ConvertFrom-Json })
                ApprovalTriggerRoles = @(if ($Settings.ApprovalTriggerRoles) { $Settings.ApprovalTriggerRoles | ConvertFrom-Json })
                ApproverRoles        = @(if ($Settings.ApproverRoles) { $Settings.ApproverRoles | ConvertFrom-Json })
                RequiredApprovals    = $Settings.RequiredApprovals
            })
    }

    foreach ($Rule in $Rules) {
        [pscustomobject]@{
            ApprovalTenants      = @($Rule.ApprovalTenants).Where({ $_ })
            ApprovalTriggerRoles = @($Rule.ApprovalTriggerRoles).Where({ $_ })
            ApproverRoles        = @($Rule.ApproverRoles).Where({ $_ })
            RequiredApprovals    = [math]::Max(1, [int]$Rule.RequiredApprovals)
        }
    }
}
