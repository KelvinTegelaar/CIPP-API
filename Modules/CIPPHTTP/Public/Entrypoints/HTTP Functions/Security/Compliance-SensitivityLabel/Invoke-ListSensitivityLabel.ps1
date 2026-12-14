Function Invoke-ListSensitivityLabel {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.SensitivityLabel.Read
    .DESCRIPTION
        Lists sensitivity labels and label policies configured in the Security & Compliance Center for a tenant.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $TenantFilter = $Request.Query.tenantFilter

    try {
        $Labels = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-Label' -Compliance -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
        $Policies = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-LabelPolicy' -Compliance -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*

        $LabelsByGuid = @{}
        foreach ($Label in $Labels) {
            foreach ($Key in @($Label.Guid, $Label.ImmutableId)) {
                if ($Key -and -not $LabelsByGuid.ContainsKey("$Key")) { $LabelsByGuid["$Key"] = $Label }
            }
        }
        $PoliciesByLabel = @{}
        foreach ($Policy in $Policies) {
            foreach ($Entry in @($Policy.Labels; $Policy.ScopedLabels)) {
                if (-not $Entry) { continue }
                $Match = $LabelsByGuid["$Entry"]
                if (-not $Match) {
                    foreach ($Label in $Labels) {
                        if ($Label.Name -eq $Entry) { $Match = $Label; break }
                    }
                }
                if (-not $Match) { continue }
                $Key = "$($Match.Guid)"
                if (-not $PoliciesByLabel.ContainsKey($Key)) { $PoliciesByLabel[$Key] = [System.Collections.Generic.List[string]]::new() }
                if (-not $PoliciesByLabel[$Key].Contains($Policy.Name)) { $PoliciesByLabel[$Key].Add($Policy.Name) }
            }
        }

        $GraphRequest = $Labels | Select-Object *,
            @{l = 'PublishedInPolicies'; e = { foreach ($PolicyName in $PoliciesByLabel["$($_.Guid)"]) { $PolicyName } } },
            @{l = 'Color'; e = {
                    # The 'color' advanced setting is only exposed inside the read-only Settings array,
                    # either as a {Key, Value} object or as the serialized string '[color, #RRGGBB]'.
                    foreach ($Entry in @($_.Settings)) {
                        if ($null -eq $Entry) { continue }
                        if ($Entry -isnot [string] -and $Entry.PSObject.Properties['Key']) {
                            if ("$($Entry.Key)" -eq 'color') { "$($Entry.Value)"; break }
                        } elseif ("$Entry" -match '^\[\s*color\s*,\s*(.*?)\s*\]$') {
                            $Matches[1]; break
                        }
                    }
                }
            }

        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = [HttpStatusCode]::InternalServerError
        $GraphRequest = $ErrorMessage
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($GraphRequest)
        })

}
