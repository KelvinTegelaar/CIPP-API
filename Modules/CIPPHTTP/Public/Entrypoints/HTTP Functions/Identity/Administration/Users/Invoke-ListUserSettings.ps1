function Invoke-ListUserSettings {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Identity.User.Read
    .DESCRIPTION
        Retrieves the current CIPP user's personal settings and preferences.
    #>
    param($Request, $TriggerMetadata)
    $Headers = $Request.Headers


    $Username = ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails

    try {
        $Resolved = Get-CIPPUserSettings -Username $Username
        $UserSettings = $Resolved.Settings

        if (@($UserSettings.PSObject.Properties).Count -eq 0) {
            $UserSettings = [pscustomobject]@{
                direction    = 'ltr'
                paletteMode  = 'light'
                currentTheme = @{ value = 'light'; label = 'light' }
                pinNav       = $true
                showDevtools = $false
            }
        }

        $UserSettings | Add-Member -NotePropertyMembers @{
            offboardingDefaultsSource = $Resolved.OffboardingDefaultsSource
            orgDefaults               = $Resolved.OrgDefaults
            enforcedSettings          = @($Resolved.Enforced)
        } -Force

        # Get user bookmarks
        try {
            $UserBookmarks = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'UserBookmarks' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Username)'"
            $UserBookmarks = $UserBookmarks.JSON | ConvertFrom-Json -Depth 10 -ErrorAction SilentlyContinue
            if ($UserBookmarks -and $UserBookmarks -isnot [System.Array]) {
                $UserBookmarks = @($UserBookmarks)
            }
        } catch {
            Write-Warning "Failed to convert UserBookmarks JSON: $($_.Exception.Message)"
        }

        # Branding is served by Invoke-ListBrandingSettings, not from here: it carries inline
        # images and its migration writes, neither of which belong on every page load.

        if ($UserBookmarks) {
            $UserSettings | Add-Member -MemberType NoteProperty -Name 'UserBookmarks' -Value $UserBookmarks -Force | Out-Null
        }

        $StatusCode = [HttpStatusCode]::OK
        $Results = $UserSettings
    } catch {
        $Results = "Function Error: $($_.Exception.Message)"
        $StatusCode = [HttpStatusCode]::InternalServerError
    }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Results
        })

}
