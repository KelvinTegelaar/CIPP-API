function Invoke-ListContacts {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Exchange.Contact.Read
    .DESCRIPTION
        Lists Exchange Online mail contacts for a tenant, with optional filtering by contact ID for detailed view. Supports UseReportDB=true to read the reporting database cache; AllTenants always reads the cache.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    # Get query parameters
    $TenantFilter = $Request.Query.tenantFilter
    $ContactID = $Request.Query.id
    # Serve from the reporting database cache instead of live Exchange. Required for AllTenants.
    $UseReportDB = $Request.Query.UseReportDB -eq $true

    # Early validation and exit
    if (-not $TenantFilter) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = 'tenantFilter is required'
            })
    }

    # Pre-compiled regex for MailTip cleaning
    $script:HtmlTagRegex ??= [regex]::new('<[^>]+>', [System.Text.RegularExpressions.RegexOptions]::Compiled)
    $script:LineBreakRegex ??= [regex]::new('\\n|\r\n|\r', [System.Text.RegularExpressions.RegexOptions]::Compiled)
    $script:SmtpPrefixRegex ??= [regex]::new('^SMTP:', [System.Text.RegularExpressions.RegexOptions]::Compiled -bor [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

    function ConvertTo-ContactObject {
        param($Contact, $MailContact)

        # Early exit if essential data missing
        if (!$Contact.Id) { return $null }

        $mailAddress = if ($MailContact.ExternalEmailAddress) {
            $script:SmtpPrefixRegex.Replace($MailContact.ExternalEmailAddress, [string]::Empty, 1)
        } else { $null }

        $cleanMailTip = if ($MailContact.MailTip -and $MailContact.MailTip.Length -gt 0) {
            $cleaned = $script:HtmlTagRegex.Replace($MailContact.MailTip, [string]::Empty)
            $cleaned = $script:LineBreakRegex.Replace($cleaned, "`n")
            $cleaned.Trim()
        } else { $null }

        $phoneCapacity = 0
        if ($Contact.Phone) { $phoneCapacity++ }
        if ($Contact.MobilePhone) { $phoneCapacity++ }

        $phones = if ($phoneCapacity -gt 0) {
            $phoneList = [System.Collections.Generic.List[hashtable]]::new($phoneCapacity)
            if ($Contact.Phone) {
                $phoneList.Add(@{ type = 'business'; number = $Contact.Phone })
            }
            if ($Contact.MobilePhone) {
                $phoneList.Add(@{ type = 'mobile'; number = $Contact.MobilePhone })
            }
            $phoneList.ToArray()
        } else { @() }

        return @{
            id                    = $Contact.Id
            displayName           = $Contact.DisplayName
            givenName             = $Contact.FirstName
            surname               = $Contact.LastName
            mail                  = $mailAddress
            companyName           = $Contact.Company
            jobTitle              = $Contact.Title
            website               = $Contact.WebPage
            notes                 = $Contact.Notes
            hidefromGAL           = $MailContact.HiddenFromAddressListsEnabled
            mailTip               = $cleanMailTip
            onPremisesSyncEnabled = $Contact.IsDirSynced
            addresses             = @(@{
                    street          = $Contact.StreetAddress
                    city            = $Contact.City
                    state           = $Contact.StateOrProvince
                    countryOrRegion = $Contact.CountryOrRegion
                    postalCode      = $Contact.PostalCode
                })
            phones                = $phones
        }
    }

    try {
        if (![string]::IsNullOrWhiteSpace($ContactID)) {
            # Single contact request - keep existing complex formatting
            Write-Information "Getting specific contact: $ContactID"

            $Contact = New-EXORequest -tenantid $TenantFilter -cmdlet 'Get-Contact' -cmdParams @{
                Identity = $ContactID
            }

            $MailContact = New-EXORequest -tenantid $TenantFilter -cmdlet 'Get-MailContact' -cmdParams @{
                Identity = $ContactID
            }

            if (!$Contact -or !$MailContact) {
                throw 'Contact not found or insufficient permissions'
            }

            $ContactResponse = ConvertTo-ContactObject -Contact $Contact -MailContact $MailContact

        } elseif ($TenantFilter -eq 'AllTenants' -or $UseReportDB) {
            $ReadContacts = {
                param($Tenant)
                $Rows = @(Get-CIPPDbItem -TenantFilter $Tenant -Type 'ExoMailContacts')
                if ($Rows.Count -eq 0) {
                    throw [System.Management.Automation.ItemNotFoundException]::new("No contacts cached for $Tenant. Sync the report data first.")
                }
                foreach ($Row in $Rows) {
                    if ($Row.RowKey -eq 'ExoMailContacts-Count') { continue }
                    try { [CIPP.CippJson]::ConvertFromJson($Row.Data, $null) } catch { continue }
                }
            }
            if ($Request.Query.manualPagination -eq $true) {
                # Cached rows per page, clamped between 250 and 10000. Defaults to 5000. Pages hold whole tenants.
                $PageSize = $Request.Query.PageSize -as [int]
                return ([HttpResponseContext]@{
                        StatusCode = [HttpStatusCode]::OK
                        # Continuation token from the previous page's Metadata.nextLink; opaque to callers.
                        Body       = Get-CIPPReportPage -TenantFilter $TenantFilter -Type 'ExoMailContacts' -PageSize $PageSize -ContinuationToken $Request.Query.nextLink -Report $ReadContacts
                    })
            }
            $ContactResponse = @(if ($TenantFilter -eq 'AllTenants') {
                    $ByTenant = Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'ExoMailContacts' -ByTenant
                    foreach ($Tenant in $ByTenant.Keys) {
                        foreach ($Row in $ByTenant[$Tenant]) {
                            $Contact = try { [CIPP.CippJson]::ConvertFromJson($Row.Data, $null) } catch { continue }
                            $Contact.PSObject.Properties.Add([psnoteproperty]::new('Tenant', $Tenant))
                            $Contact
                        }
                    }
                } else {
                    & $ReadContacts $TenantFilter
                })
        } else {
            # Get all contacts - simplified approach
            Write-Information 'Getting all contacts'

            $ContactResponse = New-EXORequest -tenantid $TenantFilter -cmdlet 'Get-Contact' -cmdParams @{
                Filter     = "RecipientTypeDetails -eq 'MailContact'"
                ResultSize = 'Unlimited'
            } | Select-Object -Property City, Company, Department, DisplayName, FirstName, LastName, IsDirSynced, Guid, WindowsEmailAddress

            # Add Graph ID to each contact based on email match
            $GraphContacts = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/contacts' -tenantid $TenantFilter
            foreach ($contact in $ContactResponse) {
                $GraphMatch = $GraphContacts | Where-Object { $_.mail -eq $contact.WindowsEmailAddress }
                if ($GraphMatch) {
                    $contact | Add-Member -MemberType NoteProperty -Name 'graphId' -Value $GraphMatch.id -Force
                }
            }

            # Return empty array if no contacts found
            if (!$ContactResponse) {
                $ContactResponse = @()
            }
        }

        $StatusCode = [HttpStatusCode]::OK

    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $ContactResponse = $ErrorMessage
        Write-Information "Error in ListContacts: $ErrorMessage"
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $ContactResponse
        })
}
