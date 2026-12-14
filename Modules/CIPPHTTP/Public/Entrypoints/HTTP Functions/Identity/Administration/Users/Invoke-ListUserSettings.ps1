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
        $Table = Get-CippTable -tablename 'UserSettings'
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

        # Organisation bookmark groups assigned to everyone or to one of the caller's roles
        $OrgBookmarks = [System.Collections.Generic.List[object]]::new()
        try {
            $OrgRow = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'OrgBookmarks' and RowKey eq 'groups'"
            if ($OrgRow.JSON) {
                $CallerRoles = @(Get-CIPPAccessRole -Request $Request)
                foreach ($Group in @($OrgRow.JSON | ConvertFrom-Json -Depth 10)) {
                    $GroupRoles = @($Group.roles)
                    if ($GroupRoles.Count -eq 0 -or $GroupRoles.Where({ $_ -in $CallerRoles }).Count -gt 0) {
                        $OrgBookmarks.Add([pscustomobject]@{ name = $Group.name; bookmarks = @($Group.bookmarks) })
                    }
                }
            }
        } catch {
            Write-Warning "Failed to read organisation bookmarks: $($_.Exception.Message)"
        }
        $UserSettings | Add-Member -MemberType NoteProperty -Name 'OrgBookmarks' -Value $OrgBookmarks.ToArray() -Force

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
