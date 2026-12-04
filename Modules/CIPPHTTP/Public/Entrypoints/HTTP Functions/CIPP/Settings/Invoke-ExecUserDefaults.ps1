function Invoke-ExecUserDefaults {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.AppSettings.ReadWrite
    .DESCRIPTION
        Saves the organisation's default user preferences and which of them users cannot change.
    #>
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $User = ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails
        $Resolved = Get-CIPPUserSettings -Username $User

        $Row = [ordered]@{}
        foreach ($Property in $Resolved.OrgDefaults.PSObject.Properties) { $Row[$Property.Name] = $Property.Value }
        foreach ($Key in $Resolved.ManagedKeys) {
            $Value = $Request.Body.currentSettings.$Key
            # An emptied field clears the organisation default
            if ($null -ne $Value) { $Row[$Key] = $Value } else { $Row.Remove($Key) }
        }
        if ($Row['portalLinks']) {
            # The login hint is each user's own choice
            $Row['portalLinks'] = $Row['portalLinks'] | Select-Object * -ExcludeProperty Login_Hint
        }
        # Setting names users are not allowed to change for themselves
        $Row['enforcedSettings'] = @(foreach ($Key in $Request.Body.enforcedSettings) { if ($Key -in $Resolved.EnforceableKeys) { $Key } })

        $Table = Get-CippTable -tablename 'UserSettings'
        $Table.Force = $true
        Add-CIPPAzDataTableEntity @Table -Entity @{
            JSON         = "$(ConvertTo-Json -InputObject $Row -Compress -Depth 10)"
            RowKey       = 'allUsers'
            PartitionKey = 'UserSettings'
        }
        $StatusCode = [HttpStatusCode]::OK
        $Result = 'Successfully saved the organisation defaults'
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
    } catch {
        $Result = "Failed to save the organisation defaults: $(Get-NormalizedError -message $_.Exception.Message)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error'
        $StatusCode = [HttpStatusCode]::InternalServerError
    }
    return [HttpResponseContext]@{
        StatusCode = $StatusCode
        Body       = @{ Results = $Result }
    }
}
