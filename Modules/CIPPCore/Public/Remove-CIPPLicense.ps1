function Remove-CIPPLicense {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        $Headers,
        $userid,
        $username,
        $APIName = 'Remove License',
        $TenantFilter,
        [switch]$Schedule,
        # Licence SKU ids to leave assigned.
        [string[]]$KeepLicenses = @()
    )

    if ($Schedule.IsPresent) {
        # Record which licenses the user holds right now, so the offboarding result (and any
        # ticket/webhook/email it feeds) documents what was removed - useful for auditing and
        # for restoring the account to its previous state. Sku names come from the cached
        # license overview, which resolves the best available display name for the tenant.
        $LicenseSuffix = ''
        try {
            $LicenseOverview = @(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'LicenseOverview')
            $UserLicenseState = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/users/$($userid)?`$select=licenseAssignmentStates" -tenantid $TenantFilter
            $ActiveSkuIds = @(($UserLicenseState.licenseAssignmentStates | Where-Object { $_.state -eq 'Active' -and $_.skuId -notin $KeepLicenses }).skuId | Select-Object -Unique)
            $LicenseNames = foreach ($SkuId in $ActiveSkuIds) {
                $Sku = $LicenseOverview | Where-Object { $_.skuId -eq $SkuId } | Select-Object -First 1
                if ($Sku.License) { $Sku.License } else { $SkuId }
            }
            if ($LicenseNames) {
                $LicenseSuffix = " Licenses currently assigned that will be removed: $(@($LicenseNames | Sort-Object -Unique) -join ', ')."
            } else {
                $LicenseSuffix = ' The user currently has no licenses assigned.'
            }
        } catch {
            Write-Information "Could not enumerate current licenses for the scheduled removal message: $($_.Exception.Message)"
        }

        $ScheduledTask = @{
            TenantFilter  = $TenantFilter
            Name          = "Remove License: $Username"
            Command       = @{
                value = 'Remove-CIPPLicense'
            }
            Parameters    = [pscustomobject]@{
                userid       = $userid
                username     = $username
                KeepLicenses = @($KeepLicenses)
                APIName      = 'Scheduled License Removal'
                Headers      = $Headers
            }
            ScheduledTime = [int64](([datetime]::UtcNow).AddMinutes(5) - (Get-Date '1/1/1970')).TotalSeconds
            PostExecution = @{
                Webhook = $false
                Email   = $false
                PSA     = $false
            }
        }
        Add-CIPPScheduledTask -Task $ScheduledTask -hidden $false -DisallowDuplicateName $true -Headers $Headers
        return "Scheduled license removal for $username.$LicenseSuffix"
    } else {
        try {
            $User = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/users/$($userid)" -tenantid $tenantFilter
            $GroupMemberships = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/users/$($userid)/memberOf/microsoft.graph.group?`$select=id,displayName,assignedLicenses,mailEnabled,groupTypes" -tenantid $tenantFilter
            $LicenseGroups = $GroupMemberships | Where-Object { ($_.assignedLicenses | Measure-Object).Count -gt 0 }

            if ($LicenseGroups) {
                # remove user from license groups. Mail-enabled security groups can't be modified through Graph, so those go through Exchange Online instead
                $GraphRemoveRequests = [System.Collections.Generic.List[object]]::new()
                $ExoRemoveRequests = [System.Collections.Generic.List[object]]::new()
                $ExoGroups = [System.Collections.Generic.List[object]]::new()

                foreach ($LicenseGroup in $LicenseGroups) {
                    $IsM365Group = $LicenseGroup.groupTypes -contains 'Unified'
                    if ($LicenseGroup.mailEnabled -and -not $IsM365Group) {
                        $ExoRemoveRequests.Add(@{
                                CmdletInput = @{
                                    CmdletName = 'Remove-DistributionGroupMember'
                                    Parameters = @{
                                        Identity                        = $LicenseGroup.id
                                        Member                          = $User.id
                                        BypassSecurityGroupManagerCheck = $true
                                    }
                                }
                            })
                        $ExoGroups.Add($LicenseGroup)
                    } else {
                        $GraphRemoveRequests.Add(@{
                                id     = $LicenseGroup.id
                                method = 'DELETE'
                                url    = "groups/$($LicenseGroup.id)/members/$($User.id)/`$ref"
                            })
                    }
                }

                Write-Information 'Removing user from groups with licenses'

                if ($GraphRemoveRequests.Count -gt 0) {
                    $RemoveResults = New-GraphBulkRequest -tenantid $tenantFilter -requests @($GraphRemoveRequests)
                    Write-Information ($RemoveResults | ConvertTo-Json -Depth 5)
                    foreach ($Result in $RemoveResults) {
                        $GroupName = ($LicenseGroups | Where-Object { $_.id -eq $Result.id }).displayName
                        if ($Result.status -eq 204) {
                            Write-LogMessage -headers $Headers -API $APIName -message "Removed $($User.displayName) from license group $GroupName" -Sev 'Info' -tenant $TenantFilter
                            "Removed $($User.displayName) from license group $GroupName"
                        } else {
                            Write-LogMessage -headers $Headers -API $APIName -message "Failed to remove $($User.displayName) from license group $GroupName. This is likely because its a Dynamic Group or synced with active directory." -Sev 'Error' -tenant $TenantFilter
                            "Failed to remove $($User.displayName) from license group $GroupName. This is likely because its a Dynamic Group or synced with active directory."
                        }
                    }
                }

                if ($ExoRemoveRequests.Count -gt 0) {
                    $RawExoRequest = New-ExoBulkRequest -tenantid $tenantFilter -cmdletArray @($ExoRemoveRequests)
                    $LastError = $RawExoRequest | Select-Object -Last 1
                    foreach ($ExoGroup in $ExoGroups) {
                        if (!$LastError -or ($LastError.error -and $LastError.target -notcontains $User.id)) {
                            Write-LogMessage -headers $Headers -API $APIName -message "Removed $($User.displayName) from mail-enabled license group $($ExoGroup.displayName)" -Sev 'Info' -tenant $TenantFilter
                            "Removed $($User.displayName) from mail-enabled license group $($ExoGroup.displayName)"
                        } else {
                            Write-LogMessage -headers $Headers -API $APIName -message "Failed to remove $($User.displayName) from mail-enabled license group $($ExoGroup.displayName). This is likely because its a Dynamic Group or synced with active directory." -Sev 'Error' -tenant $TenantFilter
                            "Failed to remove $($User.displayName) from mail-enabled license group $($ExoGroup.displayName)."
                        }
                    }
                }
            }

            if (!$username) { $username = $User.userPrincipalName }

            # Re-fetch user to get current license state after group removals
            $User = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/users/$($userid)?`$select=id,displayName,userPrincipalName,assignedLicenses,licenseAssignmentStates" -tenantid $tenantFilter

            # Separate directly-assigned vs group-inherited licenses
            $DirectLicenseSkuIds = @(($User.licenseAssignmentStates | Where-Object { $null -eq $_.assignedByGroup -and $_.state -eq 'Active' }).skuId | Select-Object -Unique)
            $GroupLicenseSkuIds = @(($User.licenseAssignmentStates | Where-Object { $null -ne $_.assignedByGroup -and $_.state -eq 'Active' }).skuId | Select-Object -Unique)

            if ($GroupLicenseSkuIds) {
                $GroupLicenseNames = @((Get-CIPPLicenseSkuName -SkuIds @($GroupLicenseSkuIds) -TenantFilter $TenantFilter).displayName | Sort-Object -Unique) -join ', '
                Write-LogMessage -headers $Headers -API $APIName -message "Licenses inherited from groups for $($username) will be removed when group membership changes are processed: $GroupLicenseNames" -Sev 'Info' -tenant $TenantFilter
            }

            $CurrentLicenses = @($DirectLicenseSkuIds | Where-Object { $_ -notin $KeepLicenses })
            $ConvertedLicense = @((Get-CIPPLicenseSkuName -SkuIds @($CurrentLicenses) -TenantFilter $TenantFilter).displayName | Sort-Object -Unique) -join ', '
            if ($CurrentLicenses) {
                $LicensePayload = [PSCustomObject]@{
                    addLicenses    = @()
                    removeLicenses = @($CurrentLicenses)
                }
                if ($PSCmdlet.ShouldProcess($userid, "Remove licenses: $ConvertedLicense")) {
                    $null = New-GraphPostRequest -uri "https://graph.microsoft.com/beta/users/$($userid)/assignlicense" -tenantid $tenantFilter -type POST -body (ConvertTo-Json -InputObject $LicensePayload -Compress -Depth 5) -verbose
                    Write-LogMessage -headers $Headers -API $APIName -message "Removed directly assigned licenses for $($username): $ConvertedLicense" -Sev 'Info' -tenant $TenantFilter
                }
                $ResultMessage = "Removed directly assigned licenses for $($Username): $ConvertedLicense"
                if ($GroupLicenseSkuIds) {
                    $ResultMessage = '{0}. Group-inherited licenses ({1}) will be removed automatically when group membership changes are processed.' -f $ResultMessage, $GroupLicenseNames
                }
                return $ResultMessage
            } else {
                if ($GroupLicenseSkuIds) {
                    return "No directly assigned licenses to remove for $username. Group-inherited licenses ($GroupLicenseNames) will be removed automatically when group membership changes are processed."
                }
                Write-LogMessage -headers $Headers -API $APIName -message "No licenses to remove for $username" -Sev 'Info' -tenant $TenantFilter
                return "No licenses to remove for $username"
            }
        } catch {
            $ErrorMessage = Get-CippException -Exception $_
            Write-LogMessage -headers $Headers -API $APIName -message "Could not remove license for $username. Error: $($ErrorMessage.NormalizedError)" -Sev 'Error' -tenant $TenantFilter -LogData $ErrorMessage
            return "Could not remove license for $($username). Error: $($ErrorMessage.NormalizedError)"
        }
    }
}
