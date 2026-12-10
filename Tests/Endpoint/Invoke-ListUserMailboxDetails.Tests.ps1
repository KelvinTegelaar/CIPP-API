# Pester tests for the forwarding fields of Invoke-ListUserMailboxDetails.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function Get-CIPPTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter) }
    function ConvertTo-CIPPODataFilterValue { param($Value) $Value }
    function New-GraphGetRequest { param($uri, $tenantid, $scope, $noPagination, $AsApp, $extraHeaders) }
    function New-GraphPOSTRequest { param($uri, $tenantid, $body) }
    function New-ExoBulkRequest { param($TenantId, $CmdletArray, $returnWithCommand, [int]$BatchSize, [int]$MaxConcurrency) }
    function Get-CIPPAutoExpandingArchiveState { param($MailboxAutoExpandingArchiveEnabled, $OrgAutoExpandingArchiveEnabled) }
    function Get-ExoOnlineStringBytes { param($SizeString) 0 }
    function Get-Tenants { param($TenantFilter) [pscustomobject]@{ customerId = 'tenant-guid' } }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields, $Id) }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Identity/Administration/Users/Invoke-ListUserMailboxDetails.ps1'
    $EndpointScript = [ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw))
    . $EndpointScript

    function New-DetailsRequest {
        [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'ListUserMailboxDetails' }
            Headers = @{}
            Query   = [pscustomobject]@{ tenantFilter = 'contoso.com'; UserID = 'user-guid'; userMail = 'sseck@contoso.com' }
        }
    }

    function Set-Mailbox {
        param($ForwardingAddress, $ForwardingSmtpAddress)
        $script:Mailbox = [pscustomobject]@{
            ArchiveGuid           = '00000000-0000-0000-0000-000000000000'
            ForwardingAddress     = $ForwardingAddress
            ForwardingSmtpAddress = $ForwardingSmtpAddress
            EmailAddresses        = @('SMTP:sseck@contoso.com')
        }
    }
}

Describe 'Invoke-ListUserMailboxDetails - forwarding' {
    BeforeEach {
        Set-Mailbox
        $script:Contacts = @()
        Mock -CommandName Get-CIPPTable -MockWith { @{} }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { $null }
        Mock -CommandName New-CIPPDbRequest -MockWith { $null }
        Mock -CommandName Get-CIPPAutoExpandingArchiveState -MockWith { @{ AutoExpandingArchive = $false; AutoExpandingArchiveScope = $null } }
        Mock -CommandName New-ExoBulkRequest -MockWith { [pscustomobject]@{ 'Get-Mailbox' = $script:Mailbox } }
        Mock -CommandName New-GraphGetRequest -MockWith {
            @([pscustomobject]@{ userPrincipalName = 'boss@contoso.com' })
        } -ParameterFilter { $uri -like "*/v1.0/users?*mailNickname eq 'boss'*" }
        Mock -CommandName New-GraphGetRequest -MockWith { @() } -ParameterFilter { $uri -like '*/v1.0/users?*' -and $uri -notlike "*mailNickname eq 'boss'*" }
        Mock -CommandName New-GraphPOSTRequest -MockWith {
            $Ids = ($body | ConvertFrom-Json).ids
            [pscustomobject]@{ value = @(@(
                        [pscustomobject]@{ id = '11111111-1111-1111-1111-111111111111'; userPrincipalName = 'boss@contoso.com' }
                        [pscustomobject]@{ id = '22222222-2222-2222-2222-222222222222'; userPrincipalName = 'delegate@contoso.com' }
                    ).Where({ $_.id -in $Ids })) }
        } -ParameterFilter { $uri -like '*/directoryObjects/getByIds*' }
        Mock -CommandName New-GraphGetRequest -MockWith { $script:Contacts } -ParameterFilter { $uri -like '*/beta/contacts*' }
        Mock -CommandName New-GraphGetRequest -MockWith { [pscustomobject]@{ ItemCount = 0; TotalItemSize = '0 GB' } } -ParameterFilter { $uri -like '*GetMailboxStatistics*' }
    }

    It 'returns the contact with its object ID when the forward resolves to a contact' {
        Set-Mailbox -ForwardingAddress 'Ann Contact'
        $script:Contacts = @([pscustomobject]@{ id = 'contact-guid'; displayName = 'Ann Contact'; mail = 'ann@gmail.com'; mailNickname = 'AnnContact' })

        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        $Body.ForwardingAddress | Should -Be 'ann@gmail.com'
        $Body.ForwardingContact.id | Should -Be 'contact-guid'
        $Body.ForwardingContact.displayName | Should -Be 'Ann Contact'
        $Body.ForwardingContact.mail | Should -Be 'ann@gmail.com'
        @($Body.ForwardingContact.PSObject.Properties.Name) | Should -Be @('id', 'displayName', 'mail')
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter { $uri -like '*/beta/contacts*' -and $uri -like '*$select=id,*' }
    }

    It 'sends every Exchange cmdlet in its own batch, all at once' {
        $null = Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)

        Should -Invoke New-ExoBulkRequest -Times 1 -Exactly -ParameterFilter {
            $BatchSize -eq 1 -and @($CmdletArray).Count -gt 1 -and $MaxConcurrency -eq @($CmdletArray).Count
        }
    }

    It 'selects the mailbox by object id and only routes the statistics call by it' {
        $null = Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)

        Should -Invoke New-ExoBulkRequest -Times 1 -Exactly -ParameterFilter {
            $Ids = @(@($CmdletArray).Where({ $_.CmdletInput.Parameters.Identity }).CmdletInput.Parameters.Identity)
            $Ids.Count -ge 6 -and @($Ids | Sort-Object -Unique) -eq 'user-guid'
        }
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter {
            $uri -like "*/Mailbox('user-guid')/Exchange.GetMailboxStatistics()" -and $extraHeaders['X-AnchorMailbox'] -eq 'Oid:user-guid@tenant-guid'
        }
    }

    It 'resolves an object-id forward and send-on-behalf trustees with one lookup, never reading every user' {
        Set-Mailbox -ForwardingAddress '11111111-1111-1111-1111-111111111111'
        $script:Mailbox | Add-Member -NotePropertyName GrantSendOnBehalfTo -NotePropertyValue @('22222222-2222-2222-2222-222222222222', '33333333-3333-3333-3333-333333333333') -Force

        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        $Body.ForwardingAddress | Should -Be 'boss@contoso.com'
        @($Body.Permissions.Where({ $_.AccessRights -eq 'SendOnBehalf' }).User) | Should -Be @('delegate@contoso.com', '33333333-3333-3333-3333-333333333333')
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter { $uri -like '*/directoryObjects/getByIds*' }
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly -ParameterFilter { $uri -like '*/users?*' }
    }

    It 'resolves cached users from the users cache and asks Graph only for the rest' {
        Set-Mailbox -ForwardingAddress '11111111-1111-1111-1111-111111111111'
        $script:Mailbox | Add-Member -NotePropertyName GrantSendOnBehalfTo -NotePropertyValue @('22222222-2222-2222-2222-222222222222') -Force
        Mock -CommandName New-CIPPDbRequest -MockWith {
            [pscustomobject]@{ id = '11111111-1111-1111-1111-111111111111'; userPrincipalName = 'boss@contoso.com' }
        } -ParameterFilter { $Type -eq 'Users' -and @($Id) -eq '11111111-1111-1111-1111-111111111111' }

        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        $Body.ForwardingAddress | Should -Be 'boss@contoso.com'
        @($Body.Permissions.Where({ $_.AccessRights -eq 'SendOnBehalf' }).User) | Should -Be @('delegate@contoso.com')
        Should -Invoke New-CIPPDbRequest -Times 2 -Exactly -ParameterFilter { @($Id).Count -eq 1 }
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $uri -like '*/directoryObjects/getByIds*' -and "$(($body | ConvertFrom-Json).ids)" -eq '22222222-2222-2222-2222-222222222222'
        }
    }

    It 'makes no Graph lookup when every referenced user is cached' {
        $script:Mailbox | Add-Member -NotePropertyName GrantSendOnBehalfTo -NotePropertyValue @('22222222-2222-2222-2222-222222222222') -Force
        Mock -CommandName New-CIPPDbRequest -MockWith { [pscustomobject]@{ id = $Id[0]; userPrincipalName = 'delegate@contoso.com' } }

        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        @($Body.Permissions.Where({ $_.AccessRights -eq 'SendOnBehalf' }).User) | Should -Be @('delegate@contoso.com')
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }

    It 'makes no user lookup when the mailbox has no forwarding or delegates' {
        $null = Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)

        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly -ParameterFilter { $uri -like '*/directoryObjects/getByIds*' }
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly -ParameterFilter { $uri -like '*/users?*' }
    }

    It 'returns the UPN and no contact when the forward resolves to a user' {
        Set-Mailbox -ForwardingAddress 'boss'

        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        $Body.ForwardingAddress | Should -Be 'boss@contoso.com'
        $Body.ForwardingContact | Should -BeNullOrEmpty
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly -ParameterFilter { $uri -like '*/beta/contacts*' }
    }

    It 'passes an internal forward that is already an address through, with no contact' {
        Set-Mailbox -ForwardingAddress 'shared@contoso.com'

        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        $Body.ForwardingAddress | Should -Be 'shared@contoso.com'
        $Body.ForwardingContact | Should -BeNullOrEmpty
    }

    It 'keeps the raw value and no contact when nothing matches' {
        Set-Mailbox -ForwardingAddress 'Unknown Recipient'

        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        $Body.ForwardingAddress | Should -Be 'Unknown Recipient'
        $Body.ForwardingContact | Should -BeNullOrEmpty
    }

    It 'keeps the raw value and no contact when the contact lookup fails' {
        Set-Mailbox -ForwardingAddress 'Ann Contact'
        Mock -CommandName New-GraphGetRequest -MockWith { throw 'Graph down' } -ParameterFilter { $uri -like '*/beta/contacts*' }

        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        $Body.ForwardingAddress | Should -Be 'Ann Contact'
        $Body.ForwardingContact | Should -BeNullOrEmpty
    }

    It 'returns the external address unchanged and no contact for external forwarding' {
        Set-Mailbox -ForwardingSmtpAddress 'smtp:someone@external.com'

        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        $Body.ForwardingAddress | Should -Be 'someone@external.com'
        $Body.ForwardingContact | Should -BeNullOrEmpty
    }

    It 'returns nothing for either field when forwarding is off' {
        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        $Body.ForwardingAddress | Should -BeNullOrEmpty
        $Body.ForwardingContact | Should -BeNullOrEmpty
        $Body.Contains('ForwardingContact') | Should -BeTrue
    }
}

Describe 'Invoke-ListUserMailboxDetails - regional settings' {
    BeforeEach {
        Set-Mailbox
        Mock -CommandName Get-CIPPTable -MockWith { @{} }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { $null }
        Mock -CommandName New-CIPPDbRequest -MockWith { $null }
        Mock -CommandName Get-CIPPAutoExpandingArchiveState -MockWith { @{ AutoExpandingArchive = $false; AutoExpandingArchiveScope = $null } }
        Mock -CommandName New-ExoBulkRequest -MockWith { [pscustomobject]@{ 'Get-Mailbox' = $script:Mailbox } }
        Mock -CommandName New-GraphGetRequest -MockWith { [pscustomobject]@{ ItemCount = 0; TotalItemSize = '0 GB' } }
    }

    It 'returns language, time zone and working hours read app-only' {
        Mock -CommandName New-GraphGetRequest -ParameterFilter { $uri -like '*/users/user-guid/mailboxSettings' } -MockWith {
            [pscustomobject]@{
                language     = [pscustomobject]@{ locale = 'en-GB'; displayName = 'English (United Kingdom)' }
                timeZone     = 'GMT Standard Time'
                workingHours = [pscustomobject]@{ daysOfWeek = @('tuesday', 'thursday'); startTime = '07:30:00.0000000'; endTime = '15:30:00.0000000'; timeZone = [pscustomobject]@{ name = 'GMT Standard Time' } }
            }
        }

        $Regional = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0].RegionalConfiguration

        $Regional.Language | Should -Be 'English (United Kingdom)'
        $Regional.TimeZone | Should -Be 'GMT Standard Time'
        $Regional.WorkDays | Should -Be @('tuesday', 'thursday')
        $Regional.WorkingHoursStart | Should -Be '07:30'
        $Regional.WorkingHoursEnd | Should -Be '15:30'
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter { $uri -like '*/mailboxSettings' -and $AsApp -eq $true }
    }

    It 'still returns the mailbox when the settings cannot be read' {
        Mock -CommandName New-GraphGetRequest -ParameterFilter { $uri -like '*/mailboxSettings' } -MockWith { throw 'Access denied' }

        $Body = (Invoke-ListUserMailboxDetails -Request (New-DetailsRequest)).Body[0]

        $Body.RegionalConfiguration.TimeZone | Should -BeNullOrEmpty
        @($Body.RegionalConfiguration.WorkDays).Count | Should -Be 0
    }
}
