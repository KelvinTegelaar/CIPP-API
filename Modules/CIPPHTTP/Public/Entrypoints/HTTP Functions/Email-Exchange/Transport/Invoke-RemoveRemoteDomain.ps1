function Invoke-RemoveRemoteDomain {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Exchange.RemoteDomain.ReadWrite
    .DESCRIPTION
        Deletes a remote domain from Exchange Online. The Default remote domain cannot be deleted.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Body.tenantFilter
    # Name or GUID of the remote domain to delete.
    $Identity = $Request.Body.Identity

    if ([string]::IsNullOrWhiteSpace($Identity)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Identity is required' } })
    }
    if ([string]::IsNullOrWhiteSpace($TenantFilter)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'tenantFilter is required' } })
    }

    try {
        $Domain = $null
        foreach ($Candidate in New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RemoteDomain') {
            if ("$($Candidate.Guid)" -eq $Identity -or $Candidate.Name -eq $Identity) { $Domain = $Candidate; break }
        }
        if (-not $Domain) { throw [System.Management.Automation.ItemNotFoundException]::new('The remote domain was not found.') }
        if ($Domain.DomainName -eq '*') { throw [System.ArgumentException]::new('The Default remote domain cannot be deleted.') }
        $Identity = $Domain.DomainName
        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Remove-RemoteDomain' -cmdParams @{ Identity = "$($Domain.Guid)" } -useSystemMailbox $true
        $Result = "Deleted remote domain $Identity."
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to delete remote domain $($Identity): $($ErrorMessage.NormalizedError)"
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Severity = if ([int]$StatusCode -lt 500) { 'Warning' } else { 'Error' }
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev $Severity -LogData $ErrorMessage
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
