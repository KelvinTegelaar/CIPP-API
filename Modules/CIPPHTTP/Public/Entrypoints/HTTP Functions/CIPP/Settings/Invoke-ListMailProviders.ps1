function Invoke-ListMailProviders {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        CIPP.Core.Read
    .DESCRIPTION
        Lists the mail providers the Domain Analyser can detect from MX records, with their matching patterns.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    try {
        # The list is read right after a save, which another worker may have handled
        Register-CIPPMailProviders -Force
        $Table = Get-CIPPTable -tablename Config
        $RowKeys = @{}
        foreach ($Row in @(Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'MailProviders'" -Property PartitionKey, RowKey, Name)) {
            if ($Row.Name) { $RowKeys[[string]$Row.Name] = $Row.RowKey }
        }
        $ModuleBase = (Get-Module DNSHealth).ModuleBase
        $BuiltInNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($File in @(Get-ChildItem -Path (Join-Path $ModuleBase 'MailProviders') -Filter '*.json')) {
            if ($File.Name -eq '_template.json') { continue }
            try { [void]$BuiltInNames.Add([string](Get-Content -Raw -Path $File.FullName | ConvertFrom-Json).Name) } catch { continue }
        }

        $Providers = [System.Collections.Generic.List[object]]::new()
        foreach ($Provider in @(Get-MailProvider)) {
            $IsCustom = $Provider.Source -eq 'Custom'
            $Providers.Add([pscustomobject]@{
                    Name                = $Provider.Name
                    Source              = $Provider.Source
                    MxMatch             = $Provider.MxMatch
                    SpfInclude          = $Provider.SpfInclude
                    SpfMatch            = $Provider.SpfMatch
                    SpfReplace          = [string[]]@($Provider.SpfReplace).Where({ $_ })
                    Selectors           = [string[]]@($Provider.Selectors).Where({ $_ })
                    MinimumSelectorPass = $Provider.MinimumSelectorPass
                    MxComment           = $Provider._MxComment
                    SpfComment          = $Provider._SpfComment
                    DkimComment         = $Provider._DkimComment
                    RowKey              = if ($IsCustom) { $RowKeys[[string]$Provider.Name] } else { $null }
                    OverridesBuiltIn    = $IsCustom -and $BuiltInNames.Contains([string]$Provider.Name)
                })
        }
        # Add Unknown, the value the Domain Analyser stores when no provider matches, for pickers that filter on it
        if ($Request.Query.includeUnknown -eq $true) {
            $Providers.Add([pscustomobject]@{ Name = 'Unknown'; Source = 'BuiltIn'; OverridesBuiltIn = $false })
        }
        $Body = @($Providers | Sort-Object -Property Name)
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Body = @{ Results = "Failed to list mail providers: $($ErrorMessage.NormalizedError)" }
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
