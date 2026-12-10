Function Invoke-ExecSensitivityLabelPolicyRetry {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.SensitivityLabel.ReadWrite
    .DESCRIPTION
        Asks Microsoft to distribute the sensitivity label policy identified by its GUID to users again. Use it only when distribution failed.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Query.tenantFilter ?? $Request.Body.tenantFilter
    # Use the selected policy's GUID so a cached row cannot retry a replacement with the same name.
    $Guid = $Request.Query.Guid ?? $Request.Body.Guid

    $PolicyGuid = [guid]::Empty
    if (-not [guid]::TryParse([string]$Guid, [ref]$PolicyGuid) -or $PolicyGuid -eq [guid]::Empty) {
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message "No valid label policy GUID was given, so distribution was not retried." -Sev Warning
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
        $Result = "Could not read the label policies of $TenantFilter, so distribution was not retried: $($ErrorMessage.NormalizedError)"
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
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message "Label policy $Identity was not found, so distribution was not retried." -Sev Warning
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::NotFound
                Body       = @{ Results = 'This label policy no longer exists in the selected tenant. Refresh the list and try again.' }
            })
    }

    $Name = $Policy.Name
    if (-not $Policy.DistributionSyncStatus -or $Policy.DistributionSyncStatus -in @('Success', 'Pending', 'Unknown')) {
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message "Label policy '$Name' has not reported a distribution error, so distribution was not retried." -Sev Warning
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = "Label policy '$Name' has not reported a distribution error, so Microsoft would ignore a retry." }
            })
    }

    try {
        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-LabelPolicy' -cmdParams @{ Identity = $Identity; RetryDistribution = $true } -Compliance -useSystemMailbox $true -ErrorAction Stop
        $Result = "Asked Microsoft to distribute label policy '$Name' again. It can take up to 24 hours to reach users."
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to retry distribution of label policy '$Name': $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Error -LogData $ErrorMessage
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
