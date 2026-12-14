function Get-CIPPBaselineExchangeConnectorTemplateState {
    <#
    .SYNOPSIS
        Prepare hook for ExchangeConnectorTemplate: is this instance's connector deployed.
    .DESCRIPTION
        One instance grades ONE template. The connector is found BY NAME (Identity); once
        found, the settings the template carries are graded against it. Only settings the
        template names are graded, so a hand-tuned setting the template is silent on is
        not drift. The executor still reapplies the full template on every remediation run
        (checkBeforeRun:false).

        Values are normalised on both sides before the compare: lists are sorted, lower-cased
        and stripped of Exchange's address-space wrapping (smtp:contoso.com;1), and an empty
        list, null and a missing value all read as empty. IP ranges, IPv4 and IPv6, are reduced
        to their network address and a full-length prefix to the bare address, because Exchange
        stores them that way (185.58.84.77/24 comes back as 185.58.84.0/24). Certificate and TLS domains compare
        case-insensitively. A template that sets any Enhanced
        Filtering field is graded on all three, with the ones it omits read as off - the
        connector form drops empty lists when it saves a template.

        Not graded: the name (it is the identity), a blank comment, sender rewriting on
        anything but an on-premises connector (Exchange reports it on for every outbound
        connector), and settings Microsoft reserves or sets itself. A template that names
        trusted organisations is not graded on sender IP addresses or Require TLS: Exchange
        clears the first and forces the second on such a connector.

        The connector's DIRECTION lives as a column on the template ENTITY, not inside its
        JSON - the classic read $Template.direction off the row - and it decides both which
        cache is consulted (ExoInboundConnector vs ExoOutboundConnector) and which cmdlet
        family the executor calls.

        Template resolution stays per-family: PartitionKey 'ExConnectorTemplate' - one of
        the three partitions that do NOT match their standard name.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Item,
        $TenantFilter
    )

    $Reference = $Item.Variables.exConnectorTemplate
    if ($Reference -is [System.Management.Automation.PSCustomObject] -and $Reference.PSObject.Properties.Name -contains 'value') { $Reference = $Reference.value }
    if ([string]::IsNullOrWhiteSpace("$Reference")) { return @{ Current = $null; ConfigError = $true } }

    $Table = Get-CippTable -tablename 'templates'
    $SafeReference = ConvertTo-CIPPODataFilterValue -Value "$Reference"
    $Entity = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'ExConnectorTemplate' and RowKey eq '$SafeReference'" | Select-Object -First 1
    if (-not $Entity -or [string]::IsNullOrWhiteSpace($Entity.JSON)) { return @{ Current = $null; ConfigError = $true } }
    $Body = $(try { $Entity.JSON | ConvertFrom-Json -Depth 20 -ErrorAction Stop } catch { $null })
    $Direction = "$($Entity.direction)".ToLower()
    $ConnectorName = "$($Body.name)"
    if (-not $Body -or [string]::IsNullOrWhiteSpace($ConnectorName) -or $Direction -notin @('inbound', 'outbound')) { return @{ Current = $null; ConfigError = $true } }

    $CacheType = if ($Direction -eq 'inbound') { 'ExoInboundConnector' } else { 'ExoOutboundConnector' }
    $Connectors = @(Get-CIPPBaselineCacheRows -TenantFilter $TenantFilter -Type $CacheType)
    if ($Connectors.Count -eq 0 -and -not (Test-CIPPBaselineCacheCollected -TenantFilter $TenantFilter -Type $CacheType)) {
        return @{ Current = $null }
    }

    $Existing = $Connectors | Where-Object { "$($_.Identity)" -eq $ConnectorName } | Select-Object -First 1

    $Expected = [PSCustomObject]@{ deployed = $true }
    $Current = [PSCustomObject]@{ deployed = [bool]$Existing }

    if ($Existing) {
        $GradedFields = [ordered]@{
            Enabled = 'switch'; ConnectorType = 'text'; Comment = 'text'
        }
        if ($Direction -eq 'inbound') {
            $DirectionFields = [ordered]@{
                SenderDomains = 'list'; SenderIPAddresses = 'iplist'; TlsSenderCertificateName = 'domain'; RequireTls = 'switch'
                RestrictDomainsToIPAddresses = 'switch'; RestrictDomainsToCertificate = 'switch'; TreatMessagesAsInternal = 'switch'
                AssociatedAcceptedDomains = 'list'; TrustedOrganizations = 'list'
                EFSkipLastIP = 'switch'; EFSkipIPs = 'iplist'; EFUsers = 'list'
            }
        } else {
            $DirectionFields = [ordered]@{
                RecipientDomains = 'list'; UseMXRecord = 'switch'; SmartHosts = 'list'; TlsSettings = 'text'; TlsDomain = 'domain'
                IsTransportRuleScoped = 'switch'; TestMode = 'switch'; MtaStsMode = 'text'; SmtpDaneMode = 'text'
                RouteAllMessagesViaOnPremises = 'switch'; AllAcceptedDomains = 'switch'; CloudServicesMailEnabled = 'switch'
                SenderRewritingEnabled = 'switch'
            }
        }
        foreach ($Field in $DirectionFields.Keys) { $GradedFields[$Field] = $DirectionFields[$Field] }

        $Normalize = {
            param($Value, $Kind)
            switch ($Kind) {
                'switch' {
                    # A hand-written template may carry the flag as text; [bool]'false' is true.
                    if ($Value -is [string]) { $Value.Trim() -in @('true', '1', '$true') } else { [bool]$Value }
                }
                { $_ -in 'list', 'iplist' } {
                    $Entries = @($Value) | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") } | ForEach-Object {
                        $Entry = ("$_".Trim() -replace '^smtp:', '' -replace ';\d+$', '').ToLower()
                        if ($Kind -eq 'iplist') {
                            $AddressText, $PrefixText = $Entry -split '/', 2
                            $Address = [System.Net.IPAddress]::None
                            if ([System.Net.IPAddress]::TryParse($AddressText, [ref]$Address)) {
                                $Bytes = $Address.GetAddressBytes()
                                $Bits = $Bytes.Length * 8
                                $Prefix = $Bits
                                if ($PrefixText -match '^\d{1,3}$' -and [int]$PrefixText -le $Bits) { $Prefix = [int]$PrefixText }
                                for ($Index = 0; $Index -lt $Bytes.Length; $Index++) {
                                    $Keep = [Math]::Min(8, [Math]::Max(0, $Prefix - ($Index * 8)))
                                    $Bytes[$Index] = $Bytes[$Index] -band ((0xFF -shl (8 - $Keep)) -band 0xFF)
                                }
                                # IPAddress prints IPv6 compressed and lower-case, the form Exchange stores.
                                $Entry = ([System.Net.IPAddress]::new($Bytes)).ToString()
                                if ($Prefix -lt $Bits) { $Entry = "$Entry/$Prefix" }
                            }
                        }
                        $Entry
                    } | Sort-Object -Unique
                    @($Entries) -join ', '
                }
                'domain' { "$Value".Trim().ToLower() }
                default { "$Value".Trim() }
            }
        }

        $EnhancedFilteringFields = @('EFSkipLastIP', 'EFSkipIPs', 'EFUsers')
        $GradesEnhancedFiltering = [bool]($EnhancedFilteringFields | Where-Object { $null -ne $Body.PSObject.Properties[$_] })
        $TrustsOrganizations = [bool](@($Body.TrustedOrganizations) | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
        foreach ($Field in $GradedFields.Keys) {
            $Kind = $GradedFields[$Field]
            $Property = $Body.PSObject.Properties[$Field]
            $TemplateValue = $Property.Value
            if ($null -eq $Property -and -not ($GradesEnhancedFiltering -and $Field -in $EnhancedFilteringFields)) { continue }
            if ($Field -eq 'Comment') {
                if ([string]::IsNullOrWhiteSpace("$TemplateValue")) { continue }
                $TemplateValue = Get-CIPPTextReplacement -Text "$TemplateValue" -TenantFilter $TenantFilter
            }
            if ($Field -eq 'SenderRewritingEnabled' -and "$($Body.ConnectorType)" -ne 'OnPremises') { continue }
            if ($TrustsOrganizations -and $Field -in @('SenderIPAddresses', 'RequireTls')) { continue }
            $Expected | Add-Member -NotePropertyName $Field -NotePropertyValue (& $Normalize $TemplateValue $Kind)
            $Current | Add-Member -NotePropertyName $Field -NotePropertyValue (& $Normalize $Existing.$Field $Kind)
        }
    }

    # Carried for the executor, not graded.
    $Current | Add-Member -NotePropertyName 'connectorBody' -NotePropertyValue $Body
    $Current | Add-Member -NotePropertyName 'direction' -NotePropertyValue $Direction
    $Current | Add-Member -NotePropertyName 'existingIdentity' -NotePropertyValue "$($Existing.Identity)"

    @{
        Expected = $Expected
        Current  = $Current
    }
}
