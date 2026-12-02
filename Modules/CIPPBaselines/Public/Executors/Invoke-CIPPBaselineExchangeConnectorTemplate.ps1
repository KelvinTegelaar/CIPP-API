function Invoke-CIPPBaselineExchangeConnectorTemplate {
    <#
    .SYNOPSIS
        ExchangeConnectorTemplate executor: creates or rewrites the connector.
    .DESCRIPTION
        New- when absent, Set- when present, with the cmdlet noun picked by the template's
        direction (InboundConnector/OutboundConnector) - the classic's exact write. The full
        template body is applied on every remediation run, which pairs with
        checkBeforeRun:false: the rewrite also repairs settings the compare does not grade.

        The comment field runs through Get-CIPPTextReplacement first (tenant tokens like
        %tenantname%); a template without one leaves the connector's comment alone.

        On a rewrite, a template that sets any Enhanced Filtering field has the ones it
        omits sent as off, so a skip list left over from an earlier setting is cleared.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Remediate,
        $TenantFilter,
        $Current
    )

    $Body = $Current.connectorBody
    $Direction = "$($Current.direction)"
    if (-not $Body -or $Direction -notin @('inbound', 'outbound')) { return }

    if ([string]::IsNullOrWhiteSpace("$($Body.comment)")) {
        $Body = $Body | Select-Object -Property * -ExcludeProperty comment
    } else {
        $Body.comment = Get-CIPPTextReplacement -Text $Body.comment -TenantFilter $TenantFilter
    }

    if ($Current.deployed -eq $true) {
        $EnhancedFilteringFields = @('EFSkipLastIP', 'EFSkipIPs', 'EFUsers')
        $SetsEnhancedFiltering = [bool]($EnhancedFilteringFields | Where-Object { $null -ne $Body.PSObject.Properties[$_] })
        if ($Direction -eq 'inbound' -and $SetsEnhancedFiltering) {
            if ($null -eq $Body.PSObject.Properties['EFSkipLastIP']) { $Body | Add-Member -NotePropertyName 'EFSkipLastIP' -NotePropertyValue $false }
            foreach ($Field in @('EFSkipIPs', 'EFUsers')) {
                if ($null -eq $Body.PSObject.Properties[$Field]) { $Body | Add-Member -NotePropertyName $Field -NotePropertyValue ([string[]]@()) }
            }
        }
        # Exchange refuses Require TLS off while a sender certificate name is set, so a template
        # that turns it off without naming a certificate also clears the name.
        if ($Direction -eq 'inbound' -and $null -ne $Body.PSObject.Properties['RequireTls'] -and "$($Body.RequireTls)" -in @('False', 'false', '0') -and $null -eq $Body.PSObject.Properties['TlsSenderCertificateName']) {
            $Body | Add-Member -NotePropertyName 'TlsSenderCertificateName' -NotePropertyValue $null
        }
        $Body | Add-Member -NotePropertyName 'Identity' -NotePropertyValue "$($Current.existingIdentity)" -Force
        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet "Set-$($Direction)connector" -cmdParams $Body -useSystemMailbox $true
        Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Updated $Direction connector '$($Body.name)'." -Sev 'Info'
    } else {
        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet "New-$($Direction)connector" -cmdParams $Body -useSystemMailbox $true
        Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Created $Direction connector '$($Body.name)'." -Sev 'Info'
    }
}
