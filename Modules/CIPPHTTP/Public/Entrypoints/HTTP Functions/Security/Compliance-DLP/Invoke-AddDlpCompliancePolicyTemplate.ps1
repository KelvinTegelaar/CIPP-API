Function Invoke-AddDlpCompliancePolicyTemplate {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.DlpCompliancePolicy.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $GUID = (New-Guid).GUID

        $Source = if ($Request.Body.PowerShellCommand) {
            $Request.Body.PowerShellCommand | ConvertFrom-Json
        } else {
            ConvertTo-Json -InputObject $Request.Body -Depth 50 -Compress | ConvertFrom-Json
        }

        $Captured = -not $Request.Body.PowerShellCommand -and $null -ne $Source.PSObject.Properties['AssociatedRules'] -and $null -eq $Source.PSObject.Properties['RuleParams']
        $TenantFilter = $Request.Body.tenantFilter
        $VerifiedCapture = $Captured -and $TenantFilter -is [string] -and -not [string]::IsNullOrWhiteSpace($TenantFilter) -and $TenantFilter -notin @('AllTenants', 'Template Tenant')
        if ($VerifiedCapture) {
            $PolicyName = [string]$Source.Name
            if ([string]::IsNullOrWhiteSpace($PolicyName)) { throw [System.ArgumentException]::new('A DLP policy name is required to capture a tenant policy.') }
            $Source = $null
            foreach ($Policy in New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpCompliancePolicy' -cmdParams @{ IncludeExtendedProperties = $true } -Compliance -ErrorAction Stop) {
                if ($Policy.Name -eq $PolicyName) { $Source = $Policy; break }
            }
            if (-not $Source) { throw [System.Management.Automation.ItemNotFoundException]::new("DLP policy '$PolicyName' was not found in '$TenantFilter'.") }
        }

        # A policy that is pending deletion can't be redeployed, so templating it would only capture an
        # undeployable snapshot - reject rather than store it.
        if (($Source.Mode ?? '') -eq 'PendingDeletion') {
            throw [System.ArgumentException]::new("DLP policy '$($Source.Name ?? $Source.name)' is pending deletion and cannot be saved as a template.")
        }

        $Clean = ConvertTo-CIPPDlpPolicyParams -Source $Source -ErrorAction Stop
        $ScopeStamp = $null
        if ($VerifiedCapture) {
            $ByAddress = ConvertTo-CIPPDlpPolicyParams -Source $Source -RequireAddress -ErrorAction Stop
            if ($ByAddress) {
                $ScopeStamp = Get-CIPPDlpScopeStamp -Template $ByAddress
                if ($ScopeStamp) { $Clean = $ByAddress }
            }
        }
        if (-not $Clean.ContainsKey('Mode') -and "$(@($Source.Mode))" -match '%[^%\s"]+%') { $Clean['Mode'] = $Source.Mode }

        # Capture the policy's detection rules into RuleParams so the template carries the actual
        # DLP logic (sensitive info types, severity, notifications) rather than just the policy shell.
        $SourceRules = if ($VerifiedCapture) {
            New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpComplianceRule' -cmdParams @{ Policy = $Source.Name } -Compliance -ErrorAction Stop
        } else {
            $Source.AssociatedRules
        }
        $AssociatedRules = @(foreach ($Rule in @($SourceRules)) { if ($Rule -and $Rule.Mode -ne 'PendingDeletion') { $Rule } })
        if ($AssociatedRules.Count -gt 0) {
            $RuleParams = foreach ($Rule in $AssociatedRules) {
                $RuleClean = ConvertTo-CIPPDlpRuleParams -Source $Rule -Copilot:$Clean.ContainsKey('Locations')
                $RuleClean.Remove('Policy') | Out-Null  # added at deploy time, not stored
                [pscustomobject]$RuleClean
            }
            $Clean['RuleParams'] = @($RuleParams)
        } elseif ($Source.RuleParams) {
            $Clean['RuleParams'] = @(foreach ($Rule in @($Source.RuleParams)) {
                    if (-not $Rule) { continue }
                    if ($Rule -isnot [System.Management.Automation.PSCustomObject]) { throw [System.ArgumentException]::new('Each rule in RuleParams must be a JSON object of settings.') }
                    $RuleClean = ConvertTo-CIPPDlpRuleParams -Source $Rule -KeepDefaults -Copilot:$Clean.ContainsKey('Locations')
                    $RuleClean.Remove('Policy') | Out-Null
                    [pscustomobject]$RuleClean
                })
        }

        $Ordered = [ordered]@{
            name     = $Clean['Name'] ?? $Source.Name ?? $Source.name
            comments = $Source.Comment ?? $Source.comments
        }
        foreach ($k in $Clean.Keys) {
            if ($Ordered.Contains($k)) { continue }
            $Ordered[$k] = $Clean[$k]
        }
        if ($ScopeStamp) { $Ordered['ScopeByAddressHash'] = $ScopeStamp }

        $Dropped = [System.Collections.Generic.List[string]]::new()
        if ($VerifiedCapture) {
            $Fields = Get-CIPPDlpComplianceFieldList
            if ($Source.Mode -and -not $Clean.ContainsKey('Mode')) { $Dropped.Add('policy: Mode') }
            foreach ($Field in @('SharePointLocation', 'SharePointLocationException', 'OneDriveLocation', 'OneDriveLocationException')) {
                foreach ($Location in @($Clean[$Field])) {
                    if ($Location -and $Location -ne 'All' -and $Location -notmatch '^https://') {
                        $Dropped.Add("policy: $Field (site address missing)")
                        break
                    }
                }
            }
            if ($null -eq $ByAddress) {
                $UnverifiedFields = @(foreach ($Location in $Fields.BindingWorkloads.Keys) {
                        foreach ($Field in @($Location, "$($Location)Exception")) {
                            if ($Clean.ContainsKey($Field)) { $Field }
                        }
                    })
                if ($UnverifiedFields.Count -eq 0) { $UnverifiedFields = @('Teams or device scope') }
                foreach ($Field in $UnverifiedFields) { $Dropped.Add("policy: $Field (sign-in name or email address missing)") }
            }
            foreach ($Name in Get-CIPPDlpUncopiedSetting -Item $Source -Carried $Fields.PolicyLookup -Copilot:$Clean.ContainsKey('Locations')) { $Dropped.Add("policy: $Name") }
            foreach ($Rule in @($AssociatedRules)) {
                foreach ($Name in Get-CIPPDlpUncopiedSetting -Item $Rule -Carried $Fields.RuleLookup -Copilot:$Clean.ContainsKey('Locations')) { $Dropped.Add("rule '$($Rule.Name)': $Name") }
            }
            foreach ($Rule in @($Ordered['RuleParams'])) {
                if ($null -eq $Rule) { continue }
                foreach ($SitField in @('ContentContainsSensitiveInformation', 'ExceptIfContentContainsSensitiveInformation', 'AdvancedRule')) {
                    if ($null -eq $Rule.$SitField) { continue }
                    $SitJson = if ($Rule.$SitField -is [string]) { $Rule.$SitField } else { [CIPP.CippJson]::ToJson($Rule.$SitField, 20) ?? (ConvertTo-Json -InputObject $Rule.$SitField -Depth 20 -Compress) }
                    foreach ($Match in [regex]::Matches($SitJson, '"classifiertype"\s*:\s*"([^"]*)"', 'IgnoreCase')) {
                        if ($Match.Groups[1].Value -ne 'Content') { $Dropped.Add("rule '$($Rule.Name)': $SitField (classifier $($Match.Groups[1].Value))"); break }
                    }
                    if ($SitJson -match '"classifiers"\s*:') { $Dropped.Add("rule '$($Rule.Name)': $SitField (classifiers)") }
                }
            }
        }

        $JSON = ([pscustomobject]$Ordered | ConvertTo-Json -Depth 50)
        $Entity = @{
            JSON         = "$JSON"
            RowKey       = "$GUID"
            PartitionKey = 'DlpCompliancePolicyTemplate'
        }
        if ($VerifiedCapture -and $Dropped.Count -eq 0) {
            $Entity.CompleteSnapshotHash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Entity.JSON))).ToLowerInvariant()
        }
        $Table = Get-CippTable -tablename 'templates'
        $Table.Force = $true
        Add-CIPPAzDataTableEntity @Table -Entity $Entity
        $Result = "Successfully created DLP Compliance Policy Template: $($Ordered['name']) with GUID $GUID"
        if ($VerifiedCapture -and $Dropped.Count -eq 0) {
            $Result = "$Result. It is a complete copy of the policy. Deploying it over an existing policy also clears settings and removes locations the template does not have."
        } elseif ($VerifiedCapture) {
            $Result = "$Result. It is a partial copy, because CIPP does not copy these completely: $($Dropped -join ', '). Deploying it adds and changes only what it holds and never clears or removes anything."
        } elseif ($Captured) {
            $Result = "$Result. It is a partial copy because CIPP could not verify the current tenant policy from the request."
        }
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to create DLP Compliance Policy Template: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{Results = $Result }
        })

}
