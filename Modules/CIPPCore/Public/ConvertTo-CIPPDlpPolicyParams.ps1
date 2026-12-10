function ConvertTo-CIPPDlpPolicyParams {
    <#
    .SYNOPSIS
        Build the DLP policy parameters from a template, a list row or a Get-DlpCompliancePolicy result.
    .DESCRIPTION
        Shared by template capture, deploy and drift comparison. Filters through the allowlist, drops a Mode the
        cmdlets do not accept, writes each sender or sharer scope entry as its SMTP address (a group that is not
        mail-enabled as its directory object id), takes SharePoint sites from the ExtendedProperties bindings
        (their URLs) when the source carries them. Locations and EnforcementPlanes are kept only when Locations holds the
        Copilot location and nothing else and the policy is not restricted to administrative units (PolicyRBACScopes or
        PolicyConstraints); Locations is then compact JSON with the location by its id, each user by
        sign-in name and each group by object id, without the fields Microsoft adds for display.
    .PARAMETER Source
        The policy object.
    .PARAMETER Reference
        The template's policy parameters. A site the template names by title keeps its title here.
    .PARAMETER ByAddress
        Read the Teams and device users and groups from the bindings: each by sign-in name or email address, one without
        an address or of another kind by the name Purview shows. Without it they are kept as Purview shows them.
    .PARAMETER RequireAddress
        For capture, return no parameters unless every Teams and device entry has an address or is the everyone binding.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Source,
        $Reference,
        [switch] $ByAddress,
        [switch] $RequireAddress
    )

    $Fields = Get-CIPPDlpComplianceFieldList
    $Params = Format-CIPPCompliancePolicyParams -Source $Source -AllowedFields $Fields.Policy -LocationFields $Fields.Location
    if ($Params.ContainsKey('Mode') -and $Params['Mode'] -notin $Fields.ValidPolicyModes) {
        $Params.Remove('Mode') | Out-Null
    }

    foreach ($Field in $Fields.Scope) {
        if (-not $Params.ContainsKey($Field)) { continue }
        $Params[$Field] = @(foreach ($Entry in @($Params[$Field])) {
                $Recipient = if ($Entry -is [string] -and $Entry.TrimStart().StartsWith('{')) { [CIPP.CippJson]::ConvertFromJson($Entry) } else { $Entry }
                $Address = if ($Recipient -is [string]) { $Recipient } elseif ($Recipient.PrimarySmtpAddress) { $Recipient.PrimarySmtpAddress } else { $Recipient.ExternalDirectoryObjectId }
                if ([string]::IsNullOrWhiteSpace($Address)) { throw [System.ArgumentException]::new("DLP scope '$Field' contains an entry with neither an email address nor a directory object id.") }
                $Address
            })
    }

    $Bindings = $null
    if ($Source.ExtendedProperties) {
        $Bindings = [CIPP.CippJson]::ConvertFromJson([string]$Source.ExtendedProperties).DlpBindings
        foreach ($Side in @(@{ Field = 'SharePointLocation'; List = $Bindings.Inclusions }, @{ Field = 'SharePointLocationException'; List = $Bindings.Exclusions })) {
            $ReferenceSites = @(if ($Reference) { $Reference[$Side.Field] })
            $Titles = @(foreach ($Site in $ReferenceSites) { if ($Site -and $Site -ne 'All' -and $Site -notmatch '^https://') { $Site } })
            $Sites = @(foreach ($Binding in @($Side.List)) {
                    if ($Binding.Workload -ne 2 -or -not $Binding.Name) { continue }
                    $Site = [string]$Binding.Name
                    if ($Site.TrimEnd('/') -notin $ReferenceSites -and $Binding.DisplayName -in $Titles) { [string]$Binding.DisplayName } else { $Site }
                })
            if ($Sites.Count -eq 0) { continue }
            $Params[$Side.Field] = if ($Sites -contains 'All') { 'All' } else { $Sites }
        }
    }

    if ($ByAddress -or $RequireAddress) {
        foreach ($Location in $Fields.BindingWorkloads.Keys) {
            foreach ($Side in @(@{ Field = $Location; List = $Bindings.Inclusions }, @{ Field = "$($Location)Exception"; List = $Bindings.Exclusions })) {
                $Members = @(foreach ($Binding in @($Side.List)) { if ($Binding.Workload -eq $Fields.BindingWorkloads[$Location]) { $Binding } })
                $Incomplete = $Params.ContainsKey($Side.Field) -and @($Params[$Side.Field]).Count -gt $Members.Count
                if ($Members.Count -eq 0 -and -not $Incomplete) { continue }

                $Everyone = $false
                $Addresses = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                $Names = @(foreach ($Binding in $Members) {
                        $Name = [string]$Binding.Name
                        $Type = [string]$Binding.Type
                        $NameIsGroupDisplayName = $Type -eq '3' -and $Name -eq $Binding.DisplayName
                        if ($Type -eq '1' -and $Name -ceq 'All') {
                            $Everyone = $true
                        } elseif ($Type -notin @('0', '3') -or -not $Name.Contains('@') -or $NameIsGroupDisplayName) {
                            $Incomplete = $true
                            [string]$Binding.DisplayName
                            continue
                        }
                        $null = $Addresses.Add($Name)
                        $Name
                    })
                if ($RequireAddress -and ($Incomplete -or ($Everyone -and $Names.Count -ne 1))) { return }
                if ($Incomplete -and $Reference -and $Reference.ContainsKey($Side.Field)) {
                    foreach ($Expected in @($Reference[$Side.Field])) {
                        if (-not $Addresses.Contains($Expected)) {
                            throw "Purview could not verify the addresses in $($Side.Field). Check who the policy applies to in Purview before deploying the template."
                        }
                    }
                }
                if ($Members.Count -gt 0) { $Params[$Side.Field] = if ($Everyone) { 'All' } else { $Names } }
            }
        }
    }

    foreach ($Field in @('SharePointLocation', 'SharePointLocationException')) {
        if (-not $Params.ContainsKey($Field) -or 'All' -in @($Params[$Field])) { continue }
        $Params[$Field] = @(foreach ($Site in @($Params[$Field])) {
                if ($Site -match '^https://') { $Site.TrimEnd('/') } else { $Site }
            })
    }

    $Value = $Source.Locations
    if ($Value -is [string]) { $Value = try { [CIPP.CippJson]::ConvertFromJson($Value) } catch { $null } }
    $Locations = @(foreach ($Entry in @($Value)) {
            if ($null -eq $Entry) { continue }
            $Location = [string]$Entry.Location
            if ($Location -in $Fields.CopilotLocationNames) { $Location = $Fields.CopilotLocationNames[0] }
            $Clean = [ordered]@{ Workload = [string]$Entry.Workload; Location = $Location }
            foreach ($Side in @('Inclusions', 'Exclusions')) {
                $Scope = @(foreach ($Member in @($Entry.$Side)) {
                        if ($null -eq $Member) { continue }
                        $Identity = if ([string]$Member.Type -eq 'IndividualResource' -and $Member.Name) { [string]$Member.Name } else { [string]$Member.Identity }
                        [ordered]@{ Type = [string]$Member.Type; Identity = $Identity }
                    })
                if ($Scope.Count -gt 0 -or $Side -eq 'Inclusions') { $Clean[$Side] = $Scope }
            }
            $Clean
        })
    if ($Locations.Count -eq 1 -and $Locations[0].Location -eq $Fields.CopilotLocationNames[0] -and @(Get-CIPPDlpUncopiedSetting -Item ([pscustomobject]@{ PolicyRBACScopes = $Source.PolicyRBACScopes; PolicyConstraints = $Source.PolicyConstraints }) -Carried $Fields.PolicyLookup -KnownOnly).Count -eq 0) {
        $Params['Locations'] = [CIPP.CippJson]::ToJson($Locations, 10) ?? (ConvertTo-Json -InputObject $Locations -Depth 10 -Compress)
        $Planes = @(foreach ($Plane in @($Source.EnforcementPlanes)) { if ($Plane) { [string]$Plane } })
        if ($Planes.Count -gt 0) { $Params['EnforcementPlanes'] = $Planes }
    }

    return $Params
}
