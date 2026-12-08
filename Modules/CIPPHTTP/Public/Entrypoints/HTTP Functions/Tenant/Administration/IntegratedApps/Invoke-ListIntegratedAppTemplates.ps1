function Invoke-ListIntegratedAppTemplates {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.IntegratedApps.Read
    .SYNOPSIS
        List Integrated app templates
    .DESCRIPTION
        Lists the saved Integrated app templates (store or custom apps and who gets them). Pass ID for one template.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Table = Get-CippTable -tablename 'templates'
    $Filter = "PartitionKey eq 'IntegratedAppTemplate'"
    # Template GUID, to read one template
    $ID = "$($Request.Query.ID ?? $Request.Query.id)"
    $ParsedId = [guid]::Empty
    if ($ID -and -not [guid]::TryParse($ID, [ref]$ParsedId)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'ID is not a valid template id' } })
    }
    if ($ID) { $Filter = "$Filter and RowKey eq '$ParsedId'" }

    try {
        $Rows = foreach ($Entity in (Get-CIPPAzDataTableEntity @Table -Filter $Filter)) {
            $Template = try { $Entity.JSON | ConvertFrom-Json -Depth 10 } catch { continue }
            [PSCustomObject]@{
                GUID             = $Entity.RowKey
                displayName      = $Template.displayName
                description      = $Template.description
                appKind          = $Template.appKind
                appTitle         = $Template.store.title ?? $Template.custom.title
                version          = $Template.custom.version
                assignmentType   = $Template.assignment.type
                assignmentGroups = @($Template.assignment.groups) -join ', '
                store            = $Template.store
                custom           = $Template.custom
                assignment       = $Template.assignment
            }
        }
        $Body = @($Rows)
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Body = @{ Results = "Failed to list integrated app templates: $($ErrorMessage.NormalizedError)" }
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
