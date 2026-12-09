function New-ExoRequest {
    <#
    .FUNCTIONALITY
    Internal
    #>
    [CmdletBinding(DefaultParameterSetName = 'ExoRequest')]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = 'ExoRequest')]
        [string]$cmdlet,

        [Parameter(Mandatory = $false, ParameterSetName = 'ExoRequest')]
        $cmdParams,

        [Parameter(Mandatory = $false, ParameterSetName = 'ExoRequest')]
        [string]$Select,

        [Parameter(Mandatory = $false, ParameterSetName = 'ExoRequest')]
        [string]$Anchor,

        [Parameter(Mandatory = $false, ParameterSetName = 'ExoRequest')]
        [bool]$useSystemMailbox,

        [string]$tenantid = $env:TenantID,

        [bool]$NoAuthCheck,

        [switch]$Compliance,
        [ValidateSet('v1.0', 'beta')]
        [string]$ApiVersion = 'beta',

        [Parameter(ParameterSetName = 'AvailableCmdlets')]
        [switch]$AvailableCmdlets,

        $ModuleVersion = '3.9.2',
        [switch]$AsApp,
        [switch]$UseCertificate,
        # Emit each page as @{ Value } as it arrives instead of returning every page at the end
        [switch]$StreamPages,
        # Send the body as given, for callers that have already filled in the tenant's variables
        [switch]$SkipTextReplacement
    )
    if ((Get-AuthorisedRequest -TenantID $tenantid) -or $NoAuthCheck -eq $True) {
        if ($Compliance.IsPresent) {
            $Resource = 'https://ps.compliance.protection.outlook.com'
        } else {
            $Resource = 'https://outlook.office365.com'
        }
        # -UseCertificate authenticates the app with the SAM certificate instead of the
        # client secret: delegated (refresh token) by default, app-only with -AsApp
        $token = Get-GraphToken -Tenantid $tenantid -scope "$Resource/.default" -AsApp:$AsApp.IsPresent -UseCertificate:$UseCertificate

        if ($cmdParams) {
            #if cmdParams is a pscustomobject, convert to hashtable, otherwise leave as is
            $Params = $cmdParams
        } else {
            $Params = @{}
        }
        $ExoBody = ConvertTo-Json -Depth 20 -Compress -InputObject @{
            CmdletInput = @{
                CmdletName = $cmdlet
                Parameters = $Params
            }
        }
        if (-not $SkipTextReplacement) { $ExoBody = Get-CIPPTextReplacement -TenantFilter $tenantid -Text $ExoBody -EscapeForJson }

        $Tenant = @(Get-Tenants -IncludeErrors -TenantFilter $tenantid)[0]
        if (-not $Tenant -and $NoAuthCheck -eq $true) {
            $Tenant = [PSCustomObject]@{
                customerId = $tenantid
            }
        }
        if (!$Anchor) {
            $MailboxGuid = 'bb558c35-97f1-4cb9-8ff7-d53741dc928c'
            if ($cmdlet -in 'Set-AdminAuditLogConfig') {
                $MailboxGuid = '8cc370d3-822a-4ab8-a926-bb94bd0641a9'
            }
            if ($Compliance.IsPresent) {
                $Anchor = "UPN:SystemMailbox{$MailboxGuid}@$($tenant.initialDomainName)"
            } else {
                $Anchor = "APP:SystemMailbox{$MailboxGuid}@$($tenant.customerId)"
            }
        }
        #if the anchor is a GUID, try looking up the user.
        if ($Anchor -match '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') {
            Write-Verbose "Anchor is a GUID, looking up user. GUID is $Anchor"
            $NewAnchor = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/users/$Anchor/?`$select=UserPrincipalName,id" -tenantid $tenantid -NoAuthCheck $NoAuthCheck
            if ($NewAnchor) {
                $Anchor = $NewAnchor.UserPrincipalName
                Write-Verbose "Found GUID, using $Anchor"
            } else {
                Write-Error "Failed to find user with GUID $Anchor"
            }
        }

        Write-Verbose "Using $Anchor"

        $Headers = @{
            Authorization     = $Token.Authorization
            Prefer            = 'odata.maxpagesize=1000'
            'X-AnchorMailbox' = $Anchor
        }

        # Compliance API trickery. Capture Location headers on redirect, extract subdomain and prepend to compliance URL
        if ($Compliance.IsPresent) {
            if (!$Tenant.ComplianceUrl) {
                Write-Verbose "Getting Compliance URL for $($tenant.defaultDomainName)"
                $URL = "$Resource/adminapi/$ApiVersion/$($tenant.customerId)/EXOBanner('AutogenSession')?Version=$ModuleVersion"
                Invoke-CIPPRestMethod -ResponseHeadersVariable ComplianceHeaders -MaximumRedirection 0 -ErrorAction SilentlyContinue -Uri $URL -Headers $Headers -SkipHttpErrorCheck | Out-Null
                $RedirectedHost = ([System.Uri]($ComplianceHeaders.Location | Select-Object -First 1)).Host
                if ($RedirectedHost) {
                    $RedirectedHostname = '{0}.ps.compliance.protection.outlook.com' -f ($RedirectedHost -split '\.' | Select-Object -First 1)
                    $Resource = "https://$($RedirectedHostname)"
                    try {
                        $null = [System.Uri]$Resource
                        $Tenant | Add-Member -MemberType NoteProperty -Name ComplianceUrl -Value $Resource
                        $TenantTable = Get-CIPPTable -tablename 'Tenants'
                        Add-CIPPAzDataTableEntity @TenantTable -Entity $Tenant -Force
                    } catch {
                        Write-Error "Failed to get the Compliance URL for $($tenant.defaultDomainName), invalid URL - check the Anchor and try again."
                        return
                    }
                }
            } else {
                $Resource = $Tenant.ComplianceUrl
            }
            Write-Verbose "Redirecting to $Resource"
        }

        if ($PSCmdlet.ParameterSetName -eq 'AvailableCmdlets') {
            $Headers.CommandName = '*'
            $URL = "$Resource/adminapi/v1.0/$($tenant.customerId)/EXOModuleFile?Version=$ModuleVersion"
            Write-Verbose "GET [ $URL ]"
            return (Invoke-CIPPRestMethod -Uri $URL -Headers $Headers).value.exportedCmdlets -split ',' | Where-Object { $_ } | Sort-Object
        }

        if ($PSCmdlet.ParameterSetName -eq 'ExoRequest') {
            try {
                if ($Select) { $Select = "?`$select=$Select" }
                $URL = "$Resource/adminapi/$ApiVersion/$($tenant.customerId)/InvokeCommand$Select"

                Write-Information "POST [ $URL ] | tenant: $tenantid | cmdlet: $cmdlet"
                Write-Verbose "Request Body: $ExoBody"
                if ($StreamPages) {
                    do {
                        $Return = Invoke-CIPPRestMethod -Uri $URL -Method POST -Body $ExoBody -Headers $Headers -ContentType 'application/json; charset=utf-8'
                        $URL = $Return.'@odata.nextLink'
                        [PSCustomObject]@{ Value = $Return.value }
                    } until ($null -eq $URL)
                    return
                }
                $ReturnedData = do {
                    $ExoRequestParams = @{
                        Uri         = $URL
                        Method      = 'POST'
                        Body        = $ExoBody
                        Headers     = $Headers
                        ContentType = 'application/json; charset=utf-8'
                    }

                    $Return = Invoke-CIPPRestMethod @ExoRequestParams -ResponseHeadersVariable ResponseHeaders
                    $URL = $Return.'@odata.nextLink'
                    $Return
                } until ($null -eq $URL)

                if ($VerbosePreference -ne 'SilentlyContinue') { Write-Verbose "Response Headers: $($ResponseHeaders | ConvertTo-Json -Depth 5 -Compress)" }
                if ($ReturnedData.'@adminapi.warnings' -and $null -eq $ReturnedData.value) {
                    $ReturnedData.value = $ReturnedData.'@adminapi.warnings'
                }
            } catch {
                $ErrorMess = $($_.Exception.Message)
                try {
                    $ReportedError = ($_.ErrorDetails.Message | ConvertFrom-Json -ErrorAction SilentlyContinue)
                    $Message = if ($ReportedError.error.details.message) {
                        $ReportedError.error.details.message
                    } elseif ($ReportedError.error.innererror) {
                        # Not every innererror carries an internalException; fall through to its own
                        # message and then the top-level one rather than losing the body entirely.
                        $ReportedError.error.innererror.internalException.message ?? $ReportedError.error.innererror.message ?? $ReportedError.error.message
                    } elseif ($ReportedError.error.message) { $ReportedError.error.message }
                } catch { $Message = $_.ErrorDetails }
                if ($null -eq $Message) { $Message = $ErrorMess }
                throw $Message
            }
            return $ReturnedData.value
        }
    } else {
        throw (Get-AuthorisedRequestError -TenantID $tenantid -Context 'Exchange request')
    }
}
