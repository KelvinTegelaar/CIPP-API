Function Invoke-RemoveSensitivityLabelPolicy {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.SensitivityLabel.ReadWrite
    .DESCRIPTION
        Deletes the sensitivity label policy identified by its GUID. Users lose the policy's labels in their apps within 24 hours; labels already on content stay.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Query.tenantFilter ?? $Request.Body.tenantFilter
    # Use the selected policy's GUID so a cached row cannot delete a replacement with the same name.
    $Guid = $Request.Query.Guid ?? $Request.Body.Guid

    $PolicyGuid = [guid]::Empty
    if (-not [guid]::TryParse([string]$Guid, [ref]$PolicyGuid) -or $PolicyGuid -eq [guid]::Empty) {
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message "No valid label policy GUID was given, so nothing was deleted." -Sev Warning
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'A valid policy GUID is required.' }
            })
    }
    $Identity = $PolicyGuid.ToString()

    try {
        $Policies = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-LabelPolicy' -Compliance -ErrorAction Stop
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Could not read the label policies of $TenantFilter, so nothing was deleted: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Error -LogData $ErrorMessage
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::InternalServerError
                Body       = @{ Results = $Result }
            })
    }

    $Policy = $null
    foreach ($Candidate in $Policies) {
        if ($Candidate.Guid -eq $Identity) { $Policy = $Candidate; break }
    }
    if (-not $Policy) {
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message "Label policy $Identity was not found, so nothing was deleted." -Sev Warning
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::NotFound
                Body       = @{ Results = 'This label policy no longer exists in the selected tenant. Refresh the list and try again.' }
            })
    }

    $Name = $Policy.Name
    try {
        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Remove-LabelPolicy' -cmdParams @{ Identity = $Identity } -Compliance -useSystemMailbox $true -ErrorAction Stop
        $Result = "Deleted label policy '$Name'. Users lose its labels in their apps within 24 hours."
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to delete label policy '$Name': $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Error -LogData $ErrorMessage
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
