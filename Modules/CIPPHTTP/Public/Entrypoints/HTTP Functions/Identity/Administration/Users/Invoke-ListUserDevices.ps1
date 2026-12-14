Function Invoke-ListUserDevices {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Identity.User.Read
    .DESCRIPTION
        Lists Intune-managed devices registered to a specific user, including compliance status and endpoint protection details.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Query.tenantFilter
    $UserID = $Request.Query.UserID

    try {
        $OwnedDevices = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/users/$UserID/ownedDevices?`$top=999" -Tenantid $TenantFilter
        # Most users own no device, so the Intune lookup only runs when there is something to match
        $EPMIDs = @{}
        if ($OwnedDevices) {
            foreach ($Managed in (New-GraphGetRequest -uri "https://graph.microsoft.com/beta/users/$UserID/managedDevices" -Tenantid $TenantFilter)) {
                if (-not $Managed.azureADDeviceId) { continue }
                # A device enrolled more than once has several Intune ids
                $EPMIDs[$Managed.azureADDeviceId] = if ($EPMIDs.ContainsKey($Managed.azureADDeviceId)) { @($EPMIDs[$Managed.azureADDeviceId]; $Managed.id) } else { $Managed.id }
            }
        }
        $GraphRequest = foreach ($Device in $OwnedDevices) {
            [PSCustomObject]@{
                ID                            = $Device.id
                accountEnabled                = $Device.accountEnabled
                approximateLastSignInDateTime = $Device.approximateLastSignInDateTime | Out-String
                createdDateTime               = $Device.createdDateTime | Out-String
                deviceOwnership               = $Device.deviceOwnership
                displayName                   = $Device.displayName
                enrollmentType                = $Device.enrollmentType
                isCompliant                   = $Device.isCompliant
                managementType                = $Device.managementType
                manufacturer                  = $Device.manufacturer
                model                         = $Device.model
                operatingSystem               = $Device.operatingSystem
                onPremisesSyncEnabled         = -not [string]::IsNullOrEmpty($Device.onPremisesSyncEnabled)
                operatingSystemVersion        = $Device.operatingSystemVersion
                trustType                     = $Device.trustType
                EPMID                         = if ($Device.deviceId) { $EPMIDs[$Device.deviceId] } else { $null }
            }
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $GraphRequest = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($GraphRequest)
        })

}
