Function Invoke-ListTenantDetails {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        CIPP.Core.Read
    .DESCRIPTION
        Retrieves detailed organization information for a tenant, including addresses, assigned plans, sync status, and custom properties.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers


    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Query.tenantFilter

    try {
        $org = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/organization' -tenantid $TenantFilter | Select-Object displayName, id, city, country, countryLetterCode, street, state, postalCode,
        @{ Name = 'businessPhones'; Expression = { $_.businessPhones -join ', ' } },
        @{ Name = 'technicalNotificationMails'; Expression = { $_.technicalNotificationMails -join ', ' } },
        tenantType, createdDateTime, onPremisesLastPasswordSyncDateTime, onPremisesLastSyncDateTime, onPremisesSyncEnabled, assignedPlans

        $customProperties = Get-TenantProperties -customerId $TenantFilter
        $org | Add-Member -MemberType NoteProperty -Name 'customProperties' -Value $customProperties

        $Groups = (Get-TenantGroups -TenantFilter $TenantFilter -SkipCache) ?? @()
        # A caller who can edit this tenant also sees, by name only, its groups that EditTenant lets them change
        $EditableTenants = @()
        try {
            $EditRequest = [pscustomobject]@{ Params = @{ CIPPEndpoint = 'EditTenant' }; Headers = $Request.Headers; Query = [pscustomobject]@{}; Body = [pscustomobject]@{} }
            $EditableTenants = @(Test-CIPPAccess -Request $EditRequest -TenantList)
        } catch {
            $EditableTenants = @()
        }
        # Not caught here: a save from a page missing these would remove the tenant from them
        $GroupStubs = @()
        if ($org.id -and ($EditableTenants -contains 'AllTenants' -or $EditableTenants -contains $org.id)) {
            $ListedIds = @(foreach ($Group in $Groups) { $Group.Id })
            $GroupStubs = @(foreach ($Stub in @(Get-CippTenantGroupStub -CustomerId $org.id)) {
                    if ($ListedIds -notcontains $Stub.Id) { $Stub }
                })
        }
        $org | Add-Member -MemberType NoteProperty -Name 'Groups' -Value @($Groups; $GroupStubs)
        $StatusCode = [HttpStatusCode]::OK

    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $org = "Failed to retrieve tenant details: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -message $org -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $org
        })
}
