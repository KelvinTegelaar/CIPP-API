BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    function Get-CippTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function Add-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecJITAdminSettings.ps1' | Select-Object -First 1).FullName
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPJITAdminApprovalRule.ps1')
    function New-SettingsRequest {
        param([hashtable]$Body)
        [pscustomobject]@{ Params = [pscustomobject]@{ CIPPEndpoint = 'ExecJITAdminSettings' }; Headers = @{}; Body = [pscustomobject]$Body }
    }
}

Describe 'Invoke-ExecJITAdminSettings Set' {
    It 'saves with no maximum duration over a stored row, which has no MaxDuration column' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ PartitionKey = 'JITAdminSettings'; RowKey = 'JITAdminSettings'; RequireApproval = $true } }
        Mock Add-CIPPAzDataTableEntity { }
        $Request = [pscustomobject]@{
            Params  = [pscustomobject]@{ CIPPEndpoint = 'ExecJITAdminSettings' }
            Headers = @{}
            Body    = [pscustomobject]@{
                Action               = 'Set'
                MaxDuration          = $null
                RequireApproval      = $true
                ApprovalRules        = @([pscustomobject]@{ ApproverRoles = @([pscustomobject]@{ value = 'superadmin' }); RequiredApprovals = 2 })
            }
        }
        $Response = Invoke-ExecJITAdminSettings -Request $Request
        "$($Response.Body.Results)" | Should -Not -BeLike 'Error*'
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { ($Entity.ApprovalRules | ConvertFrom-Json).RequiredApprovals -eq 2 -and $null -eq $Entity.MaxDuration }
    }

    It 'saves the approval rules in order' {
        Mock Get-CIPPAzDataTableEntity { }
        Mock Add-CIPPAzDataTableEntity { }
        $Response = Invoke-ExecJITAdminSettings -Request (New-SettingsRequest @{
                Action          = 'Set'
                RequireApproval = $true
                ApprovalRules   = @(
                    [pscustomobject]@{ ApproverRoles = @([pscustomobject]@{ label = 'helpdesk'; value = 'helpdesk' }); RequiredApprovals = 1 }
                    [pscustomobject]@{
                        ApprovalTenants      = @([pscustomobject]@{ label = 'EU'; value = 'group-eu'; type = 'Group' })
                        ApprovalTriggerRoles = @([pscustomobject]@{ label = 'Global Administrator'; value = 'ga-id' })
                        ApproverRoles        = @([pscustomobject]@{ label = 'security'; value = 'security' })
                        RequiredApprovals    = 3
                    }
                )
            })
        $Response.StatusCode | Should -Be 200
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
            $Rules = @($Entity.ApprovalRules | ConvertFrom-Json)
            $Entity.RequireApproval -eq $true -and $Rules.Count -eq 2 -and $Rules[0].ApproverRoles -eq 'helpdesk' -and
            $Rules[1].RequiredApprovals -eq 3 -and $Rules[1].ApprovalTenants[0].value -eq 'group-eu' -and $Rules[1].ApprovalTriggerRoles[0].value -eq 'ga-id'
        }
    }

    It 'refuses a rule without approver roles when approval is required' {
        Mock Get-CIPPAzDataTableEntity { }
        Mock Add-CIPPAzDataTableEntity { }
        $Response = Invoke-ExecJITAdminSettings -Request (New-SettingsRequest @{
                Action          = 'Set'
                RequireApproval = $true
                ApprovalRules   = @(
                    [pscustomobject]@{ ApproverRoles = @([pscustomobject]@{ value = 'helpdesk' }); RequiredApprovals = 1 }
                    [pscustomobject]@{ ApproverRoles = @(); RequiredApprovals = 1 }
                )
            })
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike '*rule 2*'
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0
    }

    It 'refuses to require approval with no rules' {
        Mock Get-CIPPAzDataTableEntity { }
        Mock Add-CIPPAzDataTableEntity { }
        $Response = Invoke-ExecJITAdminSettings -Request (New-SettingsRequest @{ Action = 'Set'; RequireApproval = $true; ApprovalRules = @() })
        $Response.StatusCode | Should -Be 400
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0
    }

    It 'leaves approval untouched when only the maximum duration is saved' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ PartitionKey = 'JITAdminSettings'; RowKey = 'JITAdminSettings'; RequireApproval = $true; ApprovalRules = '[{"RequiredApprovals":2}]' } }
        Mock Add-CIPPAzDataTableEntity { }
        $null = Invoke-ExecJITAdminSettings -Request (New-SettingsRequest @{ Action = 'Set'; MaxDuration = [pscustomobject]@{ value = 'P1D' } })
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RequireApproval -eq $true -and $Entity.ApprovalRules -eq '[{"RequiredApprovals":2}]' -and $Entity.MaxDuration -eq 'P1D' }
    }
}

Describe 'Invoke-ExecJITAdminSettings Get' {
    It 'returns settings saved before rule lists as the first rule' {
        Mock Get-CIPPAzDataTableEntity {
            [pscustomobject]@{
                PartitionKey = 'JITAdminSettings'; RowKey = 'JITAdminSettings'; RequireApproval = $true; RequiredApprovals = 2
                ApprovalTenants = '[{"label":"EU","value":"group-eu","type":"Group"}]'; ApprovalTriggerRoles = '[{"label":"GA","value":"ga-id"}]'; ApproverRoles = '["admin"]'
            }
        }
        $Response = Invoke-ExecJITAdminSettings -Request (New-SettingsRequest @{ Action = 'Get' })
        $Response.Body.RequireApproval | Should -BeTrue
        $Response.Body.ApprovalRules.Count | Should -Be 1
        $Rule = $Response.Body.ApprovalRules[0]
        $Rule.RequiredApprovals | Should -Be 2
        $Rule.ApprovalTenants[0].value | Should -Be 'group-eu'
        $Rule.ApprovalTriggerRoles[0].value | Should -Be 'ga-id'
        $Rule.ApproverRoles[0].value | Should -Be 'admin'
    }

    It 'returns saved rules in order' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ RequireApproval = $true; ApprovalRules = '[{"ApproverRoles":["a"],"RequiredApprovals":1},{"ApproverRoles":["b"],"RequiredApprovals":3}]' } }
        $Response = Invoke-ExecJITAdminSettings -Request (New-SettingsRequest @{ Action = 'Get' })
        @($Response.Body.ApprovalRules.ApproverRoles.value) | Should -Be @('a', 'b')
        @($Response.Body.ApprovalRules.RequiredApprovals) | Should -Be @(1, 3)
    }
}
