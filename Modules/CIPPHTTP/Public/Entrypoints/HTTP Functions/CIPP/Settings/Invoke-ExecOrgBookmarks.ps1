function Invoke-ExecOrgBookmarks {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.AppSettings.ReadWrite
    .DESCRIPTION
        Lists or saves the organisation's bookmark groups and the CIPP roles each group is shown to.
    #>
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $MaxGroups = 10
    $MaxBookmarks = 25

    try {
        $Table = Get-CippTable -tablename 'UserSettings'

        if ($null -eq $Request.Body.groups) {
            $Row = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'OrgBookmarks' and RowKey eq 'groups'"
            $Groups = $Row.JSON ? @($Row.JSON | ConvertFrom-Json -Depth 10) : @()
            return [HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::OK
                Body       = @{ Results = $Groups }
            }
        }

        $Groups = [System.Collections.Generic.List[object]]::new()
        foreach ($Group in $Request.Body.groups) {
            $Name = "$($Group.name)".Trim()
            if (-not $Name -or $Groups.Count -ge $MaxGroups) { continue }
            $Seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $Bookmarks = [System.Collections.Generic.List[object]]::new()
            foreach ($Bookmark in $Group.bookmarks) {
                $Path = "$($Bookmark.path)".Trim()
                # In-app pages only, never an external or script link
                if ($Path -notmatch '^/(?![/\\])' -or $Bookmarks.Count -ge $MaxBookmarks -or -not $Seen.Add($Path)) { continue }
                $Label = "$($Bookmark.label)".Trim()
                $Bookmarks.Add([ordered]@{
                        path     = $Path
                        label    = $Label ? $Label : $Path
                        category = "$($Bookmark.category)"
                    })
            }
            $Roles = [System.Collections.Generic.List[string]]::new()
            foreach ($Role in $Group.roles) {
                if (-not [string]::IsNullOrWhiteSpace($Role)) { $Roles.Add("$Role") }
            }
            $Groups.Add([ordered]@{
                    name      = $Name
                    # No roles means every user
                    roles     = $Roles.ToArray()
                    bookmarks = $Bookmarks.ToArray()
                })
        }

        $Table.Force = $true
        Add-CIPPAzDataTableEntity @Table -Entity @{
            JSON         = "$(ConvertTo-Json -InputObject $Groups.ToArray() -Compress -Depth 10)"
            RowKey       = 'groups'
            PartitionKey = 'OrgBookmarks'
        }
        $StatusCode = [HttpStatusCode]::OK
        $Result = 'Successfully saved the organisation bookmarks'
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
    } catch {
        $Result = "Failed to save the organisation bookmarks: $(Get-NormalizedError -message $_.Exception.Message)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error'
        $StatusCode = [HttpStatusCode]::InternalServerError
    }
    return [HttpResponseContext]@{
        StatusCode = $StatusCode
        Body       = @{ Results = $Result }
    }
}
