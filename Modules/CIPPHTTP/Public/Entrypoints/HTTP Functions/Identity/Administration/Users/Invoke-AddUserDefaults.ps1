function Invoke-AddUserDefaults {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Identity.User.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        # Extract data from request body - matching CippAddEditUser.jsx field names
        $TenantFilter = $Request.Body.tenantFilter
        $TemplateName = $Request.Body.templateName
        $DefaultForTenant = $Request.Body.defaultForTenant

        Write-Information "Creating template '$TemplateName' for tenant: $TenantFilter"

        # User fields
        $GivenName = $Request.Body.givenName
        $Surname = $Request.Body.surname
        $DisplayName = $Request.Body.displayName

        # Handle autocomplete fields - extract value if it's an object
        $UsernameFormat = if ($Request.Body.usernameFormat -is [string]) {
            $Request.Body.usernameFormat
        } else {
            $Request.Body.usernameFormat.value
        }

        $UsernameSpaceHandling = if ($Request.Body.usernameSpaceHandling -is [string]) {
            $Request.Body.usernameSpaceHandling
        } else {
            $Request.Body.usernameSpaceHandling.value
        }

        $UsernameSpaceReplacement = $Request.Body.usernameSpaceReplacement

        $PrimDomain = if ($Request.Body.primDomain -is [string]) {
            $Request.Body.primDomain
        } else {
            $Request.Body.primDomain.value
        }

        $AddedAliases = $Request.Body.addedAliases

        # Settings
        $Autopassword = $Request.Body.Autopassword
        $Password = $Request.Body.password
        $MustChangePass = [System.Convert]::ToBoolean($Request.Body.MustChangePass)
        $PerUserMfa = [System.Convert]::ToBoolean($Request.Body.perUserMfa)

        $UsageLocation = if ($Request.Body.usageLocation -is [string]) {
            $Request.Body.usageLocation
        } else {
            $Request.Body.usageLocation.value
        }

        $Licenses = $Request.Body.licenses
        $RemoveLicenses = $Request.Body.removeLicenses

        # Job and Location fields
        $JobTitle = $Request.Body.jobTitle
        $StreetAddress = $Request.Body.streetAddress
        $City = $Request.Body.city
        $State = $Request.Body.state
        $PostalCode = $Request.Body.postalCode
        $Country = $Request.Body.country
        $CompanyName = $Request.Body.companyName
        $Department = $Request.Body.department

        # Contact fields
        $MobilePhone = $Request.Body.mobilePhone
        $BusinessPhones = @(
            if ($null -ne $Request.Body.businessPhones) {
                $Request.Body.businessPhones | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
            } elseif ($null -ne $Request.Body.'businessPhones[0]') {
                $Request.Body.'businessPhones[0]' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
            }
        )
        $OtherMails = $Request.Body.otherMails

        # User relations
        $SetManager = $Request.Body.setManager
        $SetSponsor = $Request.Body.setSponsor
        $CopyFrom = $Request.Body.copyFrom

        # Groups
        $GroupMemberships = if ($Request.Body.addToGroups) { $Request.Body.addToGroups } else { $Request.Body.groupMemberships }

        # Shared calendars new users get an invitation to
        $SharedCalendars = $Request.Body.sharedCalendars
        $SharedCalendarPermission = if ($Request.Body.sharedCalendarPermission -is [string]) {
            $Request.Body.sharedCalendarPermission
        } else {
            $Request.Body.sharedCalendarPermission.value
        }

        # Shared mailboxes new users get access to. The permission is a multi-select (Full Access and
        # Send As are commonly granted together), so it is stored as posted.
        $SharedMailboxes = $Request.Body.sharedMailboxes
        $SharedMailboxPermission = $Request.Body.sharedMailboxPermission

        # SharePoint sites new users are added to, with one role for all of them
        $SharePointSites = $Request.Body.sharePointSites
        $SharePointSiteRole = if ($Request.Body.sharePointSiteRole -is [string]) {
            $Request.Body.sharePointSiteRole
        } else {
            $Request.Body.sharePointSiteRole.value
        }

        # Mailbox and OneDrive setup defaults for the onboarding wizard
        $MailboxLocale = if ($Request.Body.mailboxLocale -is [string]) {
            $Request.Body.mailboxLocale
        } else {
            $Request.Body.mailboxLocale.value
        }
        $MailboxTimeZone = if ($Request.Body.mailboxTimeZone -is [string]) {
            $Request.Body.mailboxTimeZone
        } else {
            $Request.Body.mailboxTimeZone.value
        }
        $WorkDays = @($Request.Body.workDays | Where-Object { $_ } | ForEach-Object { if ($_ -is [string]) { $_ } else { $_.value } })
        $WorkHoursStart = if ($Request.Body.workHoursStart -is [string]) { $Request.Body.workHoursStart } else { $Request.Body.workHoursStart.value }
        $WorkHoursEnd = if ($Request.Body.workHoursEnd -is [string]) { $Request.Body.workHoursEnd } else { $Request.Body.workHoursEnd.value }

        # Create template object with all fields from CippAddEditUser
        $TemplateObject = @{
            tenantFilter             = $TenantFilter
            templateName             = $TemplateName
            defaultForTenant         = [bool]$DefaultForTenant
            givenName                = $GivenName
            surname                  = $Surname
            displayName              = $DisplayName
            usernameFormat           = $UsernameFormat
            usernameSpaceHandling    = $UsernameSpaceHandling
            usernameSpaceReplacement = $UsernameSpaceReplacement
            primDomain               = $PrimDomain
            addedAliases             = $AddedAliases
            Autopassword             = $Autopassword
            password                 = $Password
            MustChangePass           = $MustChangePass
            perUserMfa               = $PerUserMfa
            usageLocation            = $UsageLocation
            licenses                 = $Licenses
            removeLicenses           = $RemoveLicenses
            jobTitle                 = $JobTitle
            streetAddress            = $StreetAddress
            city                     = $City
            state                    = $State
            postalCode               = $PostalCode
            country                  = $Country
            companyName              = $CompanyName
            department               = $Department
            mobilePhone              = $MobilePhone
            businessPhones           = $BusinessPhones
            otherMails               = $OtherMails
            setManager               = $SetManager
            setSponsor               = $SetSponsor
            copyFrom                 = $CopyFrom
            groupMemberships         = $GroupMemberships
            sharedCalendars          = $SharedCalendars
            sharedCalendarPermission = $SharedCalendarPermission
            sharedMailboxes          = $SharedMailboxes
            sharedMailboxPermission  = $SharedMailboxPermission
            sharePointSites          = $SharePointSites
            sharePointSiteRole       = $SharePointSiteRole
            defaultAttributes        = $Request.Body.defaultAttributes
            provisionOneDrive        = [System.Convert]::ToBoolean($Request.Body.provisionOneDrive)
            enableArchive            = [System.Convert]::ToBoolean($Request.Body.enableArchive)
            mailboxLocale            = $MailboxLocale
            mailboxTimeZone          = $MailboxTimeZone
            workDays                 = $WorkDays
            workHoursStart           = $WorkHoursStart
            workHoursEnd             = $WorkHoursEnd
        }

        # Use existing GUID if editing, otherwise generate new one
        $GUID = if ($Request.Body.GUID) { $Request.Body.GUID } else { (New-Guid).GUID }

        # Convert to JSON
        $JSON = ConvertTo-Json -InputObject $TemplateObject -Depth 100 -Compress

        # Store in table
        $Table = Get-CippTable -tablename 'templates'
        $Table.Force = $true
        Add-CIPPAzDataTableEntity @Table -Entity @{
            JSON         = "$JSON"
            RowKey       = "$GUID"
            PartitionKey = 'UserDefaultTemplate'
            GUID         = "$GUID"
        }

        $Action = if ($Request.Body.GUID) { 'Updated' } else { 'Created' }
        $Result = "$Action User Default Template '$($TemplateName)' with GUID $GUID"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK

    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to create User Default Template: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -message $Result -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{'Results' = "$Result" }
        })
}
