function Invoke-EditTenantOffboardingDefaults {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.Config.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers


    # Interact with query parameters or the body of the request.
    $customerId = $Request.Body.customerId
    # Older rows are keyed by domain; take it from the tenant, never the body, so a clear cannot reach another tenant's row
    $defaultDomainName = @(Get-Tenants -TenantFilter $customerId -IncludeErrors)[0].defaultDomainName
    $offboardingDefaults = $Request.Body.offboardingDefaults

    if (!$customerId) {
        $response = @{
            state      = 'error'
            resultText = 'Customer ID is required'
        }
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = $response
            })
        return
    }

    # AnyTenant: enforce tenant scope here; Get-Tenants is narrowed to the caller's allowed tenants
    $AllowedTenants = Test-CIPPAccess -Request $Request -TenantList
    if ($AllowedTenants -notcontains 'AllTenants' -and -not (Get-Tenants -TenantFilter $customerId)) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::Forbidden
                Body       = @{ state = 'error'; resultText = 'Access to this tenant is not allowed' }
            })
    }

    $PropertiesTable = Get-CippTable -TableName 'TenantProperties'

    try {
        # Keep only the licence id and name; the picker also sends the licence's assigned users.
        if ($offboardingDefaults.AddLicenses) {
            $offboardingDefaults.AddLicenses = @(foreach ($License in $offboardingDefaults.AddLicenses) {
                    [pscustomobject]@{ label = $License.label; value = $License.value }
                })
        }

        # Convert the offboarding defaults to JSON string and ensure it's treated as a string
        $jsonValue = [string]([CIPP.CippJson]::ToJson($offboardingDefaults, 10) ?? (ConvertTo-Json -InputObject $offboardingDefaults -Compress -Depth 10))

        if ($jsonValue -and $jsonValue -ne '{}' -and $jsonValue -ne 'null' -and $jsonValue -ne '') {
            # Save offboarding defaults
            $offboardingEntity = @{
                PartitionKey = [string]$customerId
                RowKey       = [string]'OffboardingDefaults'
                Value        = [string]$jsonValue
            }
            $null = Add-CIPPAzDataTableEntity @PropertiesTable -Entity $offboardingEntity -Force
            Write-LogMessage -headers $Headers -tenant $customerId -API $APIName -message "Updated tenant offboarding defaults" -Sev 'Info'

            $resultText = 'Tenant offboarding defaults updated successfully'
        } else {
            # Remove offboarding defaults if empty or null
            $partitionKeys = @($customerId, $defaultDomainName) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique
            $existingDefaults = Get-CIPPAzDataTableEntity @PropertiesTable -Filter "RowKey eq 'OffboardingDefaults'"
            $toRemove = $existingDefaults | Where-Object { $_.PartitionKey -in $partitionKeys }
            if ($toRemove) {
                foreach ($Entity in $toRemove) {
                    Remove-CIPPAzDataTableEntity @PropertiesTable -Entity $Entity
                }
                Write-LogMessage -headers $Headers -tenant $customerId -API $APIName -message "Removed tenant offboarding defaults for partition keys: $($partitionKeys -join ', ')" -Sev 'Info'
            }

            $resultText = 'Tenant offboarding defaults cleared successfully'
        }

        $response = @{
            state      = 'success'
            resultText = $resultText
        }

        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::OK
                Body       = $response
            })
    } catch {
        Write-LogMessage -headers $Headers -tenant $customerId -API $APINAME -message "Edit Tenant Offboarding Defaults failed. The error is: $($_.Exception.Message)" -Sev 'Error'
        $response = @{
            state      = 'error'
            resultText = $_.Exception.Message
        }
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::InternalServerError
                Body       = $response
            })
    }
}
