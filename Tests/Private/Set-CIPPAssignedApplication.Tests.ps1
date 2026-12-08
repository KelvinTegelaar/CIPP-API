# Pester tests for how Set-CIPPAssignedApplication picks its include target.
#
# The deploy drawers send a picked group's display name as GroupName next to its id in GroupIds.
# The name switch (AllUsers / AllDevices / AllDevicesAndUsers) must not see that name: a group that
# happens to be called 'AllDevices' has to resolve to the group, never to a tenant-wide target.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    # Stubs mirror the real signatures so signature drift fails loudly here.
    function New-GraphGetRequest { [CmdletBinding()] param($uri, $tenantid, $AsApp, $ComplexFilter) }
    function New-GraphPOSTRequest { [CmdletBinding()] param($uri, $tenantid, $type, $body) }
    function Write-LogMessage { [CmdletBinding()] param($message, $tenant, $API, $tenantId, $headers, $user, $sev, $Sev2, $LogData) }
    function Get-CippException { [CmdletBinding()] param($Exception) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Set-CIPPAssignedApplication.ps1')

    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:SalesId = '11111111-1111-1111-1111-111111111111'
}

Describe 'Set-CIPPAssignedApplication include target' {
    BeforeEach {
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Get-CippException -MockWith { [PSCustomObject]@{ NormalizedError = 'Graph said no' } }
        Mock -CommandName New-GraphGetRequest -ParameterFilter { $uri -like '*/groups?*' } -MockWith {
            @([PSCustomObject]@{ id = $script:SalesId; displayName = 'Sales Users' })
        }
        Mock -CommandName New-GraphGetRequest -ParameterFilter { $uri -like '*/assignments' } -MockWith { @() }
        Mock -CommandName New-GraphPOSTRequest -MockWith { @{} }
        # The function sleeps a second before posting; not worth paying for in a unit test.
        Mock -CommandName Start-Sleep -MockWith { }
    }

    Context 'a broad target by name' {
        It 'sends the All Devices target' {
            $null = Set-CIPPAssignedApplication -GroupName 'AllDevices' -ApplicationId 'app-1' -Intent 'Required' -TenantFilter $script:Tenant -AssignmentMode 'replace'

            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                ($body | ConvertFrom-Json).mobileAppAssignments.target.'@odata.type' -eq '#microsoft.graph.allDevicesAssignmentTarget'
            }
        }
    }

    Context 'a picked group whose display name is a broad-target token' {
        It 'assigns the group by id instead of expanding the name to All Devices' {
            $null = Set-CIPPAssignedApplication -GroupName 'AllDevices' -GroupIds @($script:SalesId) -ApplicationId 'app-1' -Intent 'Required' -TenantFilter $script:Tenant -AssignmentMode 'replace'

            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                $Targets = ($body | ConvertFrom-Json).mobileAppAssignments.target
                @($Targets).Count -eq 1 -and
                $Targets[0].'@odata.type' -eq '#microsoft.graph.groupAssignmentTarget' -and
                $Targets[0].groupId -eq $script:SalesId
            }
        }
    }

    Context 'an assignment filter named in the request' {
        BeforeEach {
            Mock -CommandName New-GraphGetRequest -ParameterFilter { $uri -like '*/assignmentFilters' } -MockWith {
                @([PSCustomObject]@{ id = 'filter-1'; displayName = 'CIPPTestWin' })
            }
        }

        It 'throws and does not post when no filter matches the name' {
            Mock -CommandName Get-CippException -MockWith { [PSCustomObject]@{ NormalizedError = $Exception.Exception.Message } }

            { Set-CIPPAssignedApplication -GroupName 'Sales Users' -AssignmentFilterName 'CIPPTestMissing' -ApplicationId 'app-1' -Intent 'Required' -TenantFilter $script:Tenant } |
                Should -Throw -ExpectedMessage '*CIPPTestMissing*'

            Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        }

        It 'sends the filter id when a filter matches the name' {
            $null = Set-CIPPAssignedApplication -GroupName 'Sales Users' -AssignmentFilterName 'CIPPTestWin' -ApplicationId 'app-1' -Intent 'Required' -TenantFilter $script:Tenant

            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                ($body | ConvertFrom-Json).mobileAppAssignments.target.deviceAndAppManagementAssignmentFilterId -eq 'filter-1'
            }
        }
    }

    Context 'assignment settings by app type' {
        It 'sends no settings for an app type Graph has no settings type for (MSI line-of-business)' {
            $null = Set-CIPPAssignedApplication -GroupName 'AllDevices' -ApplicationId 'app-1' -Intent 'Uninstall' -AppType 'windowsMobileMSI' -TenantFilter $script:Tenant -AssignmentMode 'replace'
            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                $null -eq ($body | ConvertFrom-Json).mobileAppAssignments.settings
            }
        }

        It 'sends the Win32 settings with notifications hidden' {
            $null = Set-CIPPAssignedApplication -GroupName 'AllDevices' -ApplicationId 'app-1' -Intent 'Uninstall' -AppType 'win32Lob' -TenantFilter $script:Tenant -AssignmentMode 'replace'
            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                $Settings = ($body | ConvertFrom-Json).mobileAppAssignments.settings
                $Settings.'@odata.type' -ceq '#microsoft.graph.win32LobAppAssignmentSettings' -and $Settings.notifications -eq 'hideAll'
            }
        }

        It 'uses the Graph spelling of the type name' {
            $null = Set-CIPPAssignedApplication -GroupName 'AllDevices' -ApplicationId 'app-1' -Intent 'Required' -AppType 'macOSLob' -TenantFilter $script:Tenant -AssignmentMode 'replace'
            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                ($body | ConvertFrom-Json).mobileAppAssignments.settings.'@odata.type' -ceq '#microsoft.graph.macOsLobAppAssignmentSettings'
            }
        }
    }

    Context 'exclude groups by name' {
        It 'throws and does not post when an exclude name matches no group' {
            Mock -CommandName Get-CippException -MockWith { [PSCustomObject]@{ NormalizedError = $Exception.Exception.Message } }

            { Set-CIPPAssignedApplication -GroupName 'AllUsers' -ExcludeGroup 'Sales Users, CIPPTestMissing' -ApplicationId 'app-1' -Intent 'Required' -TenantFilter $script:Tenant -AssignmentMode 'replace' } |
                Should -Throw -ExpectedMessage '*CIPPTestMissing*'

            Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        }

        It 'excludes the resolved group and names it in the result' {
            $Result = Set-CIPPAssignedApplication -GroupName 'AllUsers' -ExcludeGroup 'Sales*' -ApplicationId 'app-1' -Intent 'Required' -TenantFilter $script:Tenant -AssignmentMode 'replace'

            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                $Exclusion = ($body | ConvertFrom-Json).mobileAppAssignments | Where-Object { $_.target.'@odata.type' -eq '#microsoft.graph.exclusionGroupAssignmentTarget' }
                @($Exclusion).Count -eq 1 -and $Exclusion.target.groupId -eq $script:SalesId
            }
            $Result | Should -BeLike "*excluding group 'Sales Users'"
        }
    }

    Context 'also available to all users' {
        It 'adds an Available All Users assignment next to Required All Devices in the same call' {
            $null = Set-CIPPAssignedApplication -GroupName 'AllDevices' -AlsoAvailable -ApplicationId 'app-1' -Intent 'Required' -AppType 'win32Lob' -TenantFilter $script:Tenant

            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                $Assignments = @(($body | ConvertFrom-Json).mobileAppAssignments)
                $Required = $Assignments.Where({ $_.intent -eq 'Required' })
                $Available = $Assignments.Where({ $_.intent -eq 'available' })
                $Assignments.Count -eq 2 -and
                $Required[0].target.'@odata.type' -eq '#microsoft.graph.allDevicesAssignmentTarget' -and
                $Available[0].target.'@odata.type' -eq '#microsoft.graph.allLicensedUsersAssignmentTarget' -and
                $Available[0].settings.'@odata.type' -ceq '#microsoft.graph.win32LobAppAssignmentSettings'
            }
        }

        It 'adds it next to a custom group and excludes the excluded groups from both intents' {
            $null = Set-CIPPAssignedApplication -GroupIds @($script:SalesId) -ExcludeGroupIds @('33333333-3333-3333-3333-333333333333') -AlsoAvailable -ApplicationId 'app-1' -Intent 'Required' -TenantFilter $script:Tenant -AssignmentMode 'replace'

            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                $Assignments = @(($body | ConvertFrom-Json).mobileAppAssignments)
                $Exclusions = $Assignments.Where({ $_.target.'@odata.type' -eq '#microsoft.graph.exclusionGroupAssignmentTarget' })
                $Assignments.Count -eq 4 -and
                @($Assignments.Where({ $_.intent -eq 'available' -and $_.target.'@odata.type' -eq '#microsoft.graph.allLicensedUsersAssignmentTarget' })).Count -eq 1 -and
                (@($Exclusions.intent | Sort-Object) -join ',') -eq 'available,Required'
            }
        }

        It 'sends only the required assignment without the switch' {
            $null = Set-CIPPAssignedApplication -GroupName 'AllDevices' -ApplicationId 'app-1' -Intent 'Required' -TenantFilter $script:Tenant -AssignmentMode 'replace'

            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                $Assignments = @(($body | ConvertFrom-Json).mobileAppAssignments)
                $Assignments.Count -eq 1 -and $Assignments[0].intent -eq 'Required'
            }
        }

        It 'adds nothing when <GroupName> already targets All Users' -ForEach @(
            @{ GroupName = 'AllUsers'; Count = 1 }
            @{ GroupName = 'AllDevicesAndUsers'; Count = 2 }
        ) {
            $null = Set-CIPPAssignedApplication -GroupName $GroupName -AlsoAvailable -ApplicationId 'app-1' -Intent 'Required' -TenantFilter $script:Tenant -AssignmentMode 'replace'

            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                $Assignments = @(($body | ConvertFrom-Json).mobileAppAssignments)
                $Assignments.Count -eq $Count -and @($Assignments.Where({ $_.intent -ne 'Required' })).Count -eq 0
            }
        }

        It 'adds nothing to an uninstall assignment' {
            $null = Set-CIPPAssignedApplication -GroupName 'AllDevices' -AlsoAvailable -ApplicationId 'app-1' -Intent 'Uninstall' -TenantFilter $script:Tenant -AssignmentMode 'replace'

            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
                $Assignments = @(($body | ConvertFrom-Json).mobileAppAssignments)
                $Assignments.Count -eq 1 -and $Assignments[0].intent -eq 'Uninstall'
            }
        }
    }
}
