function Invoke-ExecOffboardTenant {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.Administration.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers


    try {
        $TenantQuery = $Request.Body.TenantFilter.value ?? $Request.Body.TenantFilter

        $Tenant = Get-Tenants -IncludeAll -TenantFilter $TenantQuery
        $TenantId = $Tenant.customerId
        $TenantFilter = $Tenant.defaultDomainName

        # The partner to offboard from: explicit selection, else the tenant's owning partner.
        $PartnerTenantId = $Request.Body.partnerTenantId.value ?? $Request.Body.partnerTenantId
        if ($PartnerTenantId -and $PartnerTenantId -notmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') {
            throw 'partnerTenantId must be a tenant id (GUID).'
        }
        if (!$PartnerTenantId) {
            $PartnerTenantId = if ($Tenant.partnerTenantId) { "$($Tenant.partnerTenantId)" } else { "$env:TenantID" }
        }

        $Results = [System.Collections.Generic.List[object]]::new()
        $Errors = [System.Collections.Generic.List[object]]::new()

        if (!$Tenant) {
            $Results.Add('Tenant has already been offboarded')
        } elseif ($TenantId -eq $env:TenantID -or $Tenant.isPartnerTenantRow -eq $true) {
            $Errors.Add('You cannot offboard a partner tenant')
        } else {
            if ($Request.Body.RemoveCSPGuestUsers -eq $true) {
                # Delete guest users who's domains match the CSP tenants
                try {
                    $GuestQueryFailed = $false
                    try {
                        $domains = (New-GraphGETRequest -Uri "https://graph.microsoft.com/v1.0/domains?`$select=id" -tenantid $PartnerTenantId -NoAuthCheck:$true).id
                        # Anchor on @ so msp.com does not also match bigmsp.com or sub.msp.com
                        $DomainFilter = ($Domains | ForEach-Object { "endswith(mail, '@$_')" }) -join ' or '
                        $CSPGuestUsers = (New-GraphGETRequest -Uri "https://graph.microsoft.com/v1.0/users?`$select=id,mail&`$filter=userType eq 'Guest' and ($DomainFilter)&`$count=true" -tenantid $TenantFilter -ComplexFilter)
                    } catch {
                        $GuestQueryFailed = $true
                        $Errors.Add("Failed to retrieve guest users: $($_.Exception.message)")
                    }

                    if ($CSPGuestUsers) {
                        [System.Collections.Generic.List[PSCustomObject]]$BulkRequests = @($CSPGuestUsers | ForEach-Object {
                                @{
                                    id     = $($_.id)
                                    method = 'DELETE'
                                    url    = "/users/$($_.id)"
                                }
                            })

                        $DeleteResults = New-GraphBulkRequest -Requests $BulkRequests -tenantid $TenantFilter
                        $MailById = @{}
                        foreach ($Guest in $CSPGuestUsers) { $MailById[$Guest.id] = $Guest.mail }
                        $Removed = 0
                        foreach ($DeleteResult in $DeleteResults) {
                            if ([int]$DeleteResult.status -ge 400) {
                                $Errors.Add("Failed to remove guest user $($MailById[$DeleteResult.id] ?? $DeleteResult.id): $($DeleteResult.body.error.message)")
                            } else {
                                $Removed++
                            }
                        }

                        if ($Removed -gt 0) {
                            $results.Add("Successfully removed $Removed guest user(s)")
                            Write-LogMessage -headers $Headers -API $APIName -message "$Removed CSP Guest users were removed" -Sev 'Info' -tenant $TenantFilter
                        }
                    } elseif (!$GuestQueryFailed) {
                        $results.Add('No guest users found to remove')
                    }
                } catch {
                    $errors.Add("Something went wrong while deleting guest users: $($_.Exception.message)")
                }
            }

            if ($Request.Body.RemoveCSPnotificationContacts -eq $true) {
                # Remove all email addresses that match the CSP tenants domains from the contact properties in /organization
                try {
                    try {
                        $domains = (New-GraphGETRequest -Uri "https://graph.microsoft.com/v1.0/domains?`$select=id" -tenantid $PartnerTenantId -NoAuthCheck:$true).id
                    } catch {
                        throw "Failed to retrieve CSP domains: $($_.Exception.message)"
                    }

                    try {
                        # Get /organization data
                        $orgContacts = New-GraphGETRequest -Uri "https://graph.microsoft.com/v1.0/organization?`$select=id,marketingNotificationEmails,securityComplianceNotificationMails,technicalNotificationMails" -tenantid $TenantFilter

                    } catch {
                        throw "Failed to retrieve organization contacts: $($_.Exception.message)"
                    }
                } catch {
                    $errors.Add("$($_.Exception.message)")
                }

                # foreach through the properties we want to check/update, unless the reads above failed
                if ($orgContacts) {
                    @('marketingNotificationEmails', 'securityComplianceNotificationMails', 'technicalNotificationMails') | ForEach-Object {
                        $property = $_
                        $propertyContacts = $orgContacts.($($property))

                        if ($propertyContacts -and ($propertyContacts | Where-Object { $domains -contains $_.Split('@')[1] })) {
                            $newPropertyContent = [System.Collections.Generic.List[object]]($propertyContacts | Where-Object { $domains -notcontains $_.Split('@')[1] })

                            $patchContactBody = if (!($newPropertyContent)) { "{ `"$($property)`" : [] }" } else { [pscustomobject]@{ $property = $newPropertyContent } | ConvertTo-Json }

                            try {
                                $null = New-GraphPostRequest -type PATCH -body $patchContactBody -Uri "https://graph.microsoft.com/v1.0/organization/$($orgContacts.id)" -tenantid $TenantFilter
                                $Results.Add("Successfully removed notification contacts from $($property): $(($propertyContacts | Where-Object { $domains -contains $_.Split('@')[1] }))")
                                Write-LogMessage -headers $Headers -API $APIName -message "Contacts were removed from $($property)" -Sev 'Info' -tenant $TenantFilter
                            } catch {
                                $Errors.Add("Failed to update property $($property): $($_.Exception.message)")
                            }
                        } else {
                            $results.Add("No notification contacts found in $($property)")
                        }
                    }
                }
                # TODO Add logic for privacyProfile later - rvdwegen

            }

            if ($Request.Body.RemoveDomainAnalyserData -eq $true) {
                # Remove all Domain Analyser data for this tenant
                try {
                    $DomainTable = Get-CIPPTable -Table 'Domains'
                    $Filter = "TenantGUID eq '{0}'" -f $TenantId
                    $DomainEntries = Get-CIPPAzDataTableEntity @DomainTable -Filter $Filter

                    if ($DomainEntries) {
                        $DomainCount = ($DomainEntries | Measure-Object).Count
                        foreach ($Domain in $DomainEntries) {
                            Remove-CIPPAzDataTableEntity @DomainTable -Entity $Domain
                        }
                        $Results.Add("Successfully removed $DomainCount Domain Analyser entries")
                        Write-LogMessage -headers $Headers -API $APIName -message "Removed $DomainCount Domain Analyser entries" -Sev 'Info' -tenant $TenantFilter
                    } else {
                        $Results.Add('No Domain Analyser data found for this tenant')
                    }
                } catch {
                    $Errors.Add("Failed to remove Domain Analyser data: $($_.Exception.message)")
                }
            }

            if ($Request.Body.RemoveQuarantineAlert -eq $true) {
                # Remove the protection alert created by the Quarantine Release Request Alert standard
                try {
                    $PolicyName = 'CIPP User requested to release a quarantined message'
                    $QuarantineAlert = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-ProtectionAlert' -Compliance | Where-Object { $_.Name -eq $PolicyName }
                    if ($QuarantineAlert) {
                        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Remove-ProtectionAlert' -Compliance -cmdParams @{ Identity = $PolicyName } -UseSystemMailbox $true
                        $Results.Add('Successfully removed the CIPP Quarantine Release Request Alert')
                        Write-LogMessage -headers $Headers -API $APIName -message 'CIPP Quarantine Release Request Alert was removed' -Sev 'Info' -tenant $TenantFilter
                    } else {
                        $Results.Add('No CIPP Quarantine Release Request Alert found to remove')
                    }
                } catch {
                    $Errors.Add("Failed to remove the CIPP Quarantine Release Request Alert: $($_.Exception.message)")
                }
            }

            if ($Request.Body.RemoveCrossTenantPartner -eq $true) {
                # Remove the partner's cross-tenant access configuration from the customer tenant; the user sync policy has to go first
                $PartnerUri = "https://graph.microsoft.com/v1.0/policies/crossTenantAccessPolicy/partners/$PartnerTenantId"
                try {
                    try {
                        $null = New-GraphPostRequest -uri "$PartnerUri/identitySynchronization" -tenantid $TenantFilter -type DELETE -AsApp $true
                    } catch {
                        if ($_.Exception.Message -notmatch 'NotFound|not found|does not exist|404') { throw }
                    }
                    $null = New-GraphPostRequest -uri $PartnerUri -tenantid $TenantFilter -type DELETE -AsApp $true
                    $Results.Add("Successfully removed partner organisation $PartnerTenantId from Cross-Tenant Access")
                    Write-LogMessage -headers $Headers -API $APIName -message "Cross-Tenant Access partner organisation $PartnerTenantId was removed" -Sev 'Info' -tenant $TenantFilter
                } catch {
                    if ($_.Exception.Message -match 'NotFound|not found|does not exist|404') {
                        $Results.Add("Partner organisation $PartnerTenantId was not found in Cross-Tenant Access, nothing to remove")
                        Write-LogMessage -headers $Headers -API $APIName -message "Cross-Tenant Access partner organisation $PartnerTenantId was not found" -Sev 'Info' -tenant $TenantFilter
                    } else {
                        $Errors.Add("Failed to remove partner organisation $PartnerTenantId from Cross-Tenant Access: $($_.Exception.Message)")
                        Write-LogMessage -headers $Headers -API $APIName -message "Failed to remove Cross-Tenant Access partner organisation $PartnerTenantId" -Sev 'Error' -tenant $TenantFilter -LogData (Get-CippException -Exception $_)
                    }
                }
            }

            $VendorApps = $Request.Body.vendorApplications
            if ($VendorApps) {
                $VendorApps | ForEach-Object {
                    try {
                        $null = (New-GraphPostRequest -type 'DELETE' -Uri "https://graph.microsoft.com/v1.0/serviceprincipals/$($_.value)" -tenantid $TenantFilter)
                        $Results.Add("Successfully removed app $($_.label)")
                        Write-LogMessage -headers $Headers -API $APIName -message "App $($_.label) was removed" -Sev 'Info' -tenant $TenantFilter
                    } catch {
                        $Errors.Add("Failed to removed app $($_.label)")
                        Write-LogMessage -headers $Headers -API $APIName -message "Failed to remove app $($_.label)" -Sev 'Error' -tenant $TenantFilter
                    }
                }
            }

            # All customer tenant specific actions ALWAYS have to be completed before this action!
            if ($Request.Body.RemoveMultitenantCSPApps -eq $true) {
                # Remove multi-tenant apps with the CSP tenant as origin
                try {
                    $MultiTenantCSPApps = (New-GraphGETRequest -Uri "https://graph.microsoft.com/v1.0/servicePrincipals?`$count=true&`$select=displayName,appId,id,appOwnerOrganizationId&`$filter=appOwnerOrganizationId eq $($PartnerTenantId)" -tenantid $TenantFilter -ComplexFilter)
                    $sortedArray = $MultiTenantCSPApps | Sort-Object @{Expression = { if ($_.appId -eq $env:ApplicationID) { 1 } else { 0 } }; Ascending = $true }
                    $sortedArray | ForEach-Object {
                        try {
                            $null = (New-GraphPostRequest -type 'DELETE' -Uri "https://graph.microsoft.com/v1.0/serviceprincipals/$($_.id)" -tenantid $TenantFilter)
                            $Results.Add("Successfully removed app $($_.displayName)")
                            Write-LogMessage -headers $Headers -API $APIName -message "App $($_.displayName) was removed" -Sev 'Info' -tenant $TenantFilter
                        } catch {
                            #$Results.Add("Failed to removed app $($_.displayName)")
                            $Errors.Add("Failed to removed app $($_.displayName)")
                        }
                    }
                } catch {
                    #$Results.Add("Failed to retrieve multi-tenant apps, no apps have been removed: $($_.Exception.message)")
                    $Errors.Add("Failed to retrieve multi-tenant CSP apps, no apps have been removed: $($_.Exception.message)")
                }
            }
            $ClearCache = $false
            if ($Request.Body.TerminateGDAP -eq $true) {
                # Terminate GDAP relationships
                $ClearCache = $true
                try {
                    $delegatedAdminRelationships = (New-GraphGETRequest -Uri "https://graph.microsoft.com/v1.0/tenantRelationships/delegatedAdminRelationships?`$filter=(status eq 'active') AND (customer/tenantId eq '$tenantid')" -tenantid $PartnerTenantId)
                    $delegatedAdminRelationships | ForEach-Object {
                        try {
                            $null = (New-GraphPostRequest -type 'POST' -Uri "https://graph.microsoft.com/v1.0/tenantRelationships/delegatedAdminRelationships/$($_.id)/requests" -body '{"action":"terminate"}' -ContentType 'application/json' -tenantid $PartnerTenantId)
                            $Results.Add("Successfully terminated GDAP relationship $($_.displayName) from tenant $TenantFilter")
                            Write-LogMessage -headers $Headers -API $APIName -message "GDAP Relationship $($_.displayName) has been terminated" -Sev 'Info' -tenant $TenantFilter

                        } catch {
                            $($_.Exception.message)
                            #$results.Add("Failed to terminate GDAP relationship $($_.displayName): $($_.Exception.message)")
                            $errors.Add("Failed to terminate GDAP relationship $($_.displayName): $($_.Exception.message)")
                        }
                    }
                } catch {
                    $($_.Exception.message)
                    #$Results.Add("Failed to retrieve GDAP relationships, no relationships have been terminated: $($_.Exception.message)")
                    $Errors.Add("Failed to retrieve GDAP relationships, no relationships have been terminated: $($_.Exception.message)")
                }
            }

            if ($Request.Body.TerminateContract -eq $true) {
                # Terminate contract relationship
                try {
                    $null = (New-GraphPostRequest -type 'PATCH' -body '{ "relationshipToPartner": "none" }' -Uri "https://api.partnercenter.microsoft.com/v1/customers/$TenantFilter" -ContentType 'application/json' -scope 'https://api.partnercenter.microsoft.com/user_impersonation' -tenantid $PartnerTenantId)
                    $Results.Add('Successfully terminated contract relationship')
                    Write-LogMessage -headers $Headers -API $APIName -message 'Contract relationship terminated' -Sev 'Info' -tenant $TenantFilter
                } catch {
                    #$Results.Add("Failed to terminate contract relationship: $($_.Exception.message)")
                    $Errors.Add("Failed to terminate contract relationship: $($_.Exception.message)")
                }
            }
        }

        if ($ClearCache -eq $true) {
            try {
                $TenantsTable = Get-CippTable -tablename 'Tenants'
                $TenantRow = Get-CIPPAzDataTableEntity @TenantsTable -Filter "PartitionKey eq 'Tenants' and RowKey eq '$TenantId'"
                if ($TenantRow) {
                    # A relationship with another partner keeps the tenant managed - hand
                    # ownership over instead of deleting the row.
                    $RemainingPartners = @("$($TenantRow.knownPartners)" -split ',' | Where-Object { $_ -and $_ -ne $PartnerTenantId })
                    if ($RemainingPartners.Count -gt 0) {
                        $TenantRow | Add-Member -MemberType NoteProperty -Name 'partnerTenantId' -Value "$($RemainingPartners[0])" -Force
                        $TenantRow | Add-Member -MemberType NoteProperty -Name 'partnerAssignmentMode' -Value 'auto' -Force
                        $TenantRow | Add-Member -MemberType NoteProperty -Name 'knownPartners' -Value ($RemainingPartners -join ',') -Force
                        Add-CIPPAzDataTableEntity @TenantsTable -Entity $TenantRow -Force | Out-Null
                        $null = Clear-CippTokenCache -TenantFilter $TenantId
                        $Results.Add("$($Tenant.displayName) is still managed via partner $($RemainingPartners[0]) and now uses that partner's credentials")
                        Write-LogMessage -headers $Headers -API $APIName -message "Tenant $($Tenant.displayName) ($TenantId) handed over to partner $($RemainingPartners[0])" -Sev 'Info' -tenant $TenantFilter
                    } else {
                        Remove-CIPPAzDataTableEntity -Force @TenantsTable -Entity $TenantRow
                        $Results.Add("$($Tenant.displayName) ($TenantId) has been deleted from CIPP")
                        Write-LogMessage -headers $Headers -API $APIName -message "Tenant $($Tenant.displayName) ($TenantId) deleted from CIPP" -Sev 'Info' -tenant $TenantFilter
                    }
                } else {
                    $Results.Add("Tenant $TenantId was not found in CIPP tenant list")
                }
            } catch {
                $Errors.Add("Failed to delete tenant from CIPP: $($_.Exception.message)")
            }
        }

        if ($Errors.Count -gt 0 -and $Results.Count -eq 0) {
            Write-LogMessage -headers $Headers -API $APIName -message "Offboarding failed: $($Errors -join '; ')" -Sev 'Error' -tenant $TenantFilter
        } elseif ($Errors.Count -gt 0) {
            Write-LogMessage -headers $Headers -API $APIName -message "Offboarding completed with $($Errors.Count) error(s): $($Errors -join '; ')" -Sev 'Warning' -tenant $TenantFilter
        } else {
            Write-LogMessage -headers $Headers -API $APIName -message 'Offboarding completed' -Sev 'Info' -tenant $TenantFilter
        }
        $StatusCode = if ($Tenant -and $TenantId -eq $env:TenantID) { [HttpStatusCode]::BadRequest } else { Get-CippBulkStatusCode -Total ($Results.Count + $Errors.Count) -Failed $Errors.Count }
        $body = [pscustomobject]@{
            'Results' = @($Results)
            'Errors'  = @($Errors)
        }
    } catch {
        Write-LogMessage -headers $Headers -API $APIName -message "Offboarding failed: $($_.Exception.Message)" -Sev 'Error' -tenant $TenantFilter -LogData (Get-CippException -Exception $_)
        $StatusCode = [HttpStatusCode]::InternalServerError
        $body = $_.Exception.message
    }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })

}
