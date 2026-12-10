Function Invoke-AddDlpCompliancePolicy {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.DlpCompliancePolicy.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $Template = try { $Request.Body.PowerShellCommand | ConvertFrom-Json -ErrorAction Stop } catch { $null }
    if ($Template -isnot [System.Management.Automation.PSCustomObject] -or [string]::IsNullOrWhiteSpace($Template.Name)) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'PowerShellCommand must be the DLP policy as JSON, with a Name.' }
            })
    }
    $Template.PSObject.Properties.Remove('CompleteSnapshot')
    $Tenants = ($Request.Body.selectedTenants).value

    # Tenant scope: a scoped role must not reach tenants outside its allowed set through selectedTenants.
    $AllowedTenants = Test-CippAccess -Request $Request -TenantList
    if ('AllTenants' -notin $AllowedTenants) {
        $AllowedTenantList = (Get-Tenants -IncludeErrors) | Where-Object { $_.customerId -in $AllowedTenants }
        $Tenants = $Tenants | Where-Object { $_ -in $AllowedTenantList.defaultDomainName }
    }

    $RequiredCapabilities = Get-CIPPDlpTemplateRequirement -Template $Template
    $LicenceNames = @{
        COMMUNICATIONS_DLP   = 'Microsoft Purview Data Loss Prevention for Teams (included in Microsoft 365 E5 and in Microsoft Purview Suite for Business Premium)'
        MICROSOFTENDPOINTDLP = 'Microsoft Purview Endpoint Data Loss Prevention (included in Microsoft 365 E5 and in Microsoft Purview Suite for Business Premium)'
    }

    $Failed = 0
    $Result = foreach ($TenantFilter in $Tenants) {
        $DeployResult = Set-CIPPDlpCompliancePolicy -TenantFilter $TenantFilter -Template $Template -APIName $APIName -Headers $Headers
        $State = if ("$DeployResult" -match '^(Could not deploy|Failed)') { $Failed++; 'error' } else { 'success' }
        $LicenceError = $null
        $Skipped = $DeployResult -like "DLP compliance policy '*' is a Microsoft built-in and cannot be modified *"
        $LicenceNote = if ($State -eq 'success' -and -not $Skipped -and $RequiredCapabilities.Count -gt 0) {
            try {
                $Capabilities = Get-CIPPTenantCapabilities -TenantFilter $TenantFilter
                $Missing = @(foreach ($Group in $RequiredCapabilities) { if (-not $Group.Where({ $Capabilities.$_ -eq $true })) { $LicenceNames[$Group[0]] } })
                if ($Missing.Count -gt 0) { "Microsoft's licence terms require $($Missing -join ' and ') for this policy, which $TenantFilter does not have." }
            } catch {
                $LicenceError = Get-CippException -Exception $_
                "CIPP could not check whether $TenantFilter has $(@(foreach ($Group in $RequiredCapabilities) { $LicenceNames[$Group[0]] }) -join ' and '), which Microsoft's licence terms require for this policy: $($_.Exception.Message)."
            }
        }
        if ($LicenceNote) {
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $LicenceNote -sev Warning -LogData $LicenceError
            $State = 'warning'
            $DeployResult = "$DeployResult $LicenceNote"
        }
        [pscustomobject]@{ resultText = "$DeployResult"; state = $State }
    }

    return ([HttpResponseContext]@{
            StatusCode = Get-CippBulkStatusCode -Total @($Result).Count -Failed $Failed
            Body       = @{Results = @($Result) }
        })
}
