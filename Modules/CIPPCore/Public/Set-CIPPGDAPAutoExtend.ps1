function Set-CIPPGDAPAutoExtend {
    <#
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        $RelationShipid,
        [switch]$All,
        $APIName = 'Set GDAP Auto Exension',
        $Headers,
        [string]$PartnerTenantId
    )

    if (!$PartnerTenantId) { $PartnerTenantId = $env:TenantID }

    $ReturnedData = if ($All -eq $true) {
        # -All covers every configured partner's relationships
        foreach ($Partner in @(Get-CIPPPartnerTenant)) {
        $Relationships = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/tenantRelationships/delegatedAdminRelationships' -tenantid $Partner.RowKey -NoAuthCheck $true | Where-Object -Property autoExtendDuration -EQ 'PT0S'
        foreach ($Relation in $Relationships) {
            try {
                $AddedHeader = @{'If-Match' = $Relation.'@odata.etag' }
                if ($PSCmdlet.ShouldProcess($Relation.id, "Set auto renew for $($Relation.customer.displayName)")) {
                    $null = New-GraphPostRequest -uri "https://graph.microsoft.com/beta/tenantRelationships/delegatedAdminRelationships/$($Relation.id)" -tenantid $Partner.RowKey -type PATCH -body '{"autoExtendDuration":"P180D"}' -Verbose -NoAuthCheck $true -AddedHeaders $AddedHeader
                    Write-LogMessage -headers $Headers -API $APIName -message "Successfully set auto renew for tenant $($Relation.customer.displayName) with ID $($RelationShipid)" -Sev 'Info'
                    @("Successfully set auto renew for tenant $($Relation.customer.displayName) with ID $($Relation.id)" )
                }
            } catch {
                $ErrorMessage = $_.Exception.Message
                $CleanError = Get-NormalizedError -message $ErrorMessage
                Write-LogMessage -headers $Headers -API $APIName -message "Could not set auto renewal for $($Relation.id): $CleanError" -Sev 'Error' -LogData (Get-CippException -Exception $_)
                "Could not set auto renewal for $($Relation.id): $CleanError"
            }
        }
        }
    } else {
        try {
            $Relationship = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/tenantRelationships/delegatedAdminRelationships' -tenantid $PartnerTenantId -NoAuthCheck $true | Where-Object -Property id -EQ $RelationShipid
            $AddedHeader = @{'If-Match' = $Relationship.'@odata.etag' }
            if ($PSCmdlet.ShouldProcess($RelationShipid, "Set auto renew for $($Relationship.customer.displayName)")) {
                $null = New-GraphPostRequest -uri "https://graph.microsoft.com/beta/tenantRelationships/delegatedAdminRelationships/$($RelationShipid)" -tenantid $PartnerTenantId -type PATCH -body '{"autoExtendDuration":"P180D"}' -Verbose -NoAuthCheck $true -AddedHeaders $AddedHeader
                write-LogMessage -headers $Headers -API $APIName -message "Successfully set auto renew for tenant $($Relationship.customer.displayName) with ID $($RelationShipid)" -Sev 'Info'
                @("Successfully set auto renew for tenant $($Relationship.customer.displayName) with ID $($RelationShipid)" )
            }
        } catch {
            $ErrorMessage = $_.Exception.Message
            $CleanError = Get-NormalizedError -message $ErrorMessage
            Write-LogMessage -headers $Headers -API $APIName -message "Could not set auto renewal for $($RelationShipid): $CleanError" -Sev 'Error' -LogData (Get-CippException -Exception $_)
            "Could not set auto renewal for $($RelationShipid): $CleanError"
        }
    }
    return $ReturnedData
}
