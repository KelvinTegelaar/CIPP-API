function Invoke-ExecCippReplacemap {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.Config.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $Table = Get-CippTable -tablename 'CippReplacemap'
    $Action = $Request.Query.Action ?? $Request.Body.Action
    $TenantId = $Request.Query.tenantId ?? $Request.Body.tenantId

    try {
        # Usage answers "where else does this variable name exist", which is a question about every
        # partition at once rather than about one tenant - so it is handled before the tenant is
        # resolved, and needs no tenantId.
        if ($Action -eq 'Usage') {
            $AllRows = @(Get-CIPPAzDataTableEntity @Table -ErrorAction Stop)
            # Global and group rows apply across tenants; a tenant's own rows only reach callers whose roles cover it.
            $AllRows = @($AllRows.Where({ $_.PartitionKey -eq 'AllTenants' -or $_.PartitionKey -like 'group:*' })) + @($AllRows.Where({ $_.PartitionKey -ne 'AllTenants' -and $_.PartitionKey -notlike 'group:*' }) | Select-CippAllowedTenantData -TenantProperty 'PartitionKey')
            $GroupTable = Get-CIPPTable -tablename 'TenantGroups'
            $GroupNames = @{}
            foreach ($Group in @(Get-CIPPAzDataTableEntity @GroupTable -Filter "PartitionKey eq 'TenantGroup'")) { $GroupNames["group:$($Group.RowKey)"] = $Group.Name }

            $TenantLookup = @{}
            foreach ($KnownTenant in (Get-Tenants -IncludeAll)) {
                if ($KnownTenant.customerId) { $TenantLookup[$KnownTenant.customerId] = $KnownTenant }
            }

            # The table stores one row per tenant, but a variable name is the unit an operator thinks in
            # - the same %wallpaperpath% deployed to many tenants - so group by name.
            $ByName = @{}
            foreach ($Row in $AllRows) {
                if (-not $Row.RowKey) { continue }
                if (-not $ByName.ContainsKey($Row.RowKey)) {
                    $ByName[$Row.RowKey] = [System.Collections.Generic.List[object]]::new()
                }

                $IsGlobal = $Row.PartitionKey -eq 'AllTenants'
                $IsGroup = $Row.PartitionKey -like 'group:*'
                $KnownTenant = if ($IsGlobal -or $IsGroup) { $null } else { $TenantLookup[$Row.PartitionKey] }

                $ByName[$Row.RowKey].Add([pscustomobject]@{
                        Scope        = if ($IsGlobal) { 'Global' } elseif ($IsGroup) { 'Group' } else { 'Tenant' }
                        TenantId     = if ($IsGlobal) { 'AllTenants' } else { $Row.PartitionKey }
                        # Rows written before the customerId convention key on a domain name, and a
                        # tenant that has since been removed will not resolve at all. Fall back to the
                        # raw partition key so the row is still identifiable rather than blank.
                        TenantName   = if ($IsGlobal) {
                            'All Tenants'
                        } elseif ($IsGroup -and $GroupNames[$Row.PartitionKey]) {
                            "Group: $($GroupNames[$Row.PartitionKey])"
                        } elseif ($KnownTenant.displayName) {
                            $KnownTenant.displayName
                        } else {
                            $Row.PartitionKey
                        }
                        Value        = $Row.Value
                        VariableType = if ([string]::IsNullOrWhiteSpace($Row.VariableType)) { 'string' } else { $Row.VariableType }
                        Description  = $Row.Description
                    })
            }

            $Usage = foreach ($Name in ($ByName.Keys | Sort-Object)) {
                $Definitions = @($ByName[$Name] | Sort-Object -Property @{ Expression = { @('Global', 'Group', 'Tenant').IndexOf($_.Scope) } }, TenantName)
                $Types = @($Definitions | ForEach-Object { $_.VariableType } | Sort-Object -Unique)
                $GlobalDefinition = $Definitions | Where-Object { $_.Scope -eq 'Global' } | Select-Object -First 1

                [pscustomobject]@{
                    Name            = $Name
                    Variable        = "%$Name%"
                    # What a new definition of this name should default to. The global one wins because
                    # it is the closest thing to a canonical definition; otherwise the most common type
                    # across the tenants that already have it.
                    SuggestedType   = if ($GlobalDefinition) {
                        $GlobalDefinition.VariableType
                    } else {
                        ($Definitions | Group-Object VariableType | Sort-Object Count -Descending | Select-Object -First 1).Name
                    }
                    HasGlobal       = [bool]$GlobalDefinition
                    TenantCount     = @($Definitions | Where-Object { $_.Scope -eq 'Tenant' }).Count
                    GroupCount      = @($Definitions | Where-Object { $_.Scope -eq 'Group' }).Count
                    # The same name typed differently in different tenants substitutes differently in
                    # each, which is drift worth surfacing rather than silently reconciling.
                    TypesConsistent = ($Types.Count -le 1)
                    Types           = $Types
                    Definitions     = $Definitions
                }
            }

            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::OK
                    Body       = @{ Results = @($Usage) }
                })
        }

        # Without a tenantId the lookup below would match every tenant the caller can see.
        if ([string]::IsNullOrWhiteSpace($TenantId)) {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::BadRequest
                    Body       = @{ Results = 'Provide tenantId: a tenant ID or domain, or AllTenants for global variables.' }
                })
        }

        if ($TenantId -eq 'AllTenants') {
            $customerId = $TenantId
        } elseif ($TenantId -like 'group:*') {
            # A tenant group's variables apply to every tenant in it, between global and per-tenant values.
            $GroupTable = Get-CIPPTable -tablename 'TenantGroups'
            $GroupId = $TenantId.Substring(6)
            if (Get-CIPPAzDataTableEntity @GroupTable -Filter "PartitionKey eq 'TenantGroup' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $GroupId)'" -ErrorAction Stop) {
                $customerId = "group:$GroupId"
            }
        } else {
            # ensure we use a consistent id for the table storage
            $Tenant = Get-Tenants -TenantFilter $TenantId
            $customerId = $Tenant.customerId
        }

        if (!$customerId) {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::NotFound
                    Body       = @{ Results = "Tenant '$TenantId' was not found." }
                })
        }

        $AllowedPermissions = Get-CippRequestAllowedPermissions
        if ($customerId -eq 'AllTenants' -and $Action -in @('AddEdit', 'Delete') -and $AllowedPermissions -notcontains 'Tenant.GlobalVariables.ReadWrite') {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::Forbidden
                    Body       = @{ Results = 'Changing global variables requires the Tenant.GlobalVariables.ReadWrite permission.' }
                })
        }
        # Same rule as managing the group itself in ExecTenantGroup.
        if ($customerId -like 'group:*' -and $Action -in @('AddEdit', 'Delete') -and ($AllowedPermissions -notcontains 'Tenant.Groups.ReadWrite' -or (Test-CippAccess -Request $Request -GroupList) -notcontains 'AllGroups')) {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::Forbidden
                    Body       = @{ Results = 'Changing tenant group variables requires permission to manage tenant groups.' }
                })
        }

        $StatusCode = [HttpStatusCode]::OK
        switch ($Action) {
            'List' {
                $Variables = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq '$(ConvertTo-CIPPODataFilterValue -Value $customerId)'" -ErrorAction Stop | ForEach-Object {
                    $_ | Add-Member -NotePropertyName 'Scope' -NotePropertyValue $(if ($customerId -eq 'AllTenants') { 'Global' } elseif ($customerId -like 'group:*') { 'Group' } else { 'Tenant' }) -PassThru
                }
                if (!$Variables) {
                    $Variables = @()
                }
                # Also return the AllTenants-scoped variables alongside this tenant's own.
                $IncludeGlobal = ($Request.Query.includeGlobal -eq $true) -or ($Request.Body.includeGlobal -eq $true)
                if ($IncludeGlobal -and $customerId -ne 'AllTenants' -and $customerId -notlike 'group:*') {
                    $GlobalVariables = @(Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'AllTenants'" -ErrorAction Stop | ForEach-Object {
                            $_ | Add-Member -NotePropertyName 'Scope' -NotePropertyValue 'Global' -PassThru
                        })
                    # Groups that disagree resolve to the global value, so a conflict is listed without hiding it.
                    $GroupVariables = @(foreach ($Entry in (Get-CIPPTenantGroupVariables -CustomerId $customerId).GetEnumerator()) {
                            [pscustomobject]@{
                                RowKey        = $Entry.Key
                                Value         = $Entry.Value.Value
                                VariableType  = $Entry.Value.VariableType
                                JoinInherited = $Entry.Value.JoinInherited
                                Description   = if ($Entry.Value.Conflict) { 'These groups set different values, so the global value applies. Override it on this tenant to choose one.' } else { $Entry.Value.Description }
                                Scope         = if ($Entry.Value.Conflict) { 'Conflict' } else { 'Group' }
                                Groups        = $Entry.Value.Groups -join ', '
                            }
                        })
                    # A tenant value that shadows an inherited one is not simply 'Tenant': removing it
                    # restores the inherited value rather than deleting the variable.
                    $InheritedNames = @(($GlobalVariables + $GroupVariables).RowKey)
                    foreach ($Variable in $Variables) {
                        if ($Variable.RowKey -in $InheritedNames) {
                            $Variable.Scope = 'Overridden'
                        }
                    }

                    $TenantVarNames = @($Variables | ForEach-Object { $_.RowKey })
                    $GroupVariables = @($GroupVariables.Where({ $_.RowKey -notin $TenantVarNames }))
                    $GroupVarNames = @($GroupVariables.Where({ $_.Scope -eq 'Group' }).RowKey)
                    $GlobalVariables = @($GlobalVariables.Where({ $_.RowKey -notin $TenantVarNames -and $_.RowKey -notin $GroupVarNames }))
                    $Variables = @($Variables) + $GroupVariables + $GlobalVariables
                }
                $Body = @{ Results = @($Variables) }
            }
            'Preview' {
                # Text containing %variables% to resolve for this tenant
                $Text = [string]$Request.Body.Text
                if ($customerId -eq 'AllTenants' -or [string]::IsNullOrWhiteSpace($Text)) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    $Body = @{ Results = 'Provide a tenant and some text to preview.' }
                } else {
                    # JSON is resolved the way templates are, with values escaped for JSON.
                    $IsJson = Test-Json -Json $Text -ErrorAction SilentlyContinue
                    $Body = @{ Results = Get-CIPPTextReplacement -TenantFilter $customerId -Text $Text -EscapeForJson:$IsJson }
                }
            }
            # PreviewValue validates an unsaved variable exactly as AddEdit would, then shows it resolved instead of saving it.
            { $_ -in @('AddEdit', 'PreviewValue') } {
                $VariableName = [string]$Request.Body.RowKey
                if ($Action -eq 'PreviewValue' -and [string]::IsNullOrWhiteSpace($VariableName)) { $VariableName = 'variable' }
                # Same rule as the variables page: an empty name would make %% a token and rewrite every %% in a script.
                if ([string]::IsNullOrWhiteSpace($VariableName) -or $VariableName -match '[\s~`!#$%^&*+=\[\]\\'';,/{}|":<>?-]') {
                    return ([HttpResponseContext]@{
                            StatusCode = [HttpStatusCode]::BadRequest
                            Body       = @{ Results = "'$VariableName' is not a valid variable name. Use letters, numbers, underscores or dots, with no spaces." }
                        })
                }
                $VariableValue = $Request.Body.Value
                # An API caller can post a list or json value as a real array or object; keep it as JSON text, not [string]-joined.
                if ($VariableValue -is [array] -or $VariableValue -is [pscustomobject] -or $VariableValue -is [System.Collections.IDictionary]) {
                    $VariableValue = ConvertTo-Json -InputObject $VariableValue -Depth 100 -Compress
                }
                $VariableDescription = $Request.Body.Description

                # The type decides how the variable is written into a template. String is substituted as
                # text, exactly the way every variable always has been; integer, boolean and json are
                # written as JSON literals, so a numeric setting receives 300 rather than "300".
                #
                # Optional on purpose. Variables saved before this existed, and any caller that does not
                # send it, default to string and keep their original behaviour.
                #
                # The autocomplete that sets this posts {label, value}; a direct API call posts a plain
                # string. Accept either.
                $VariableType = $Request.Body.VariableType.value ?? $Request.Body.VariableType
                if ([string]::IsNullOrWhiteSpace($VariableType)) { $VariableType = 'string' }

                if ($VariableType -notin @('string', 'integer', 'boolean', 'json', 'list', 'collection')) {
                    return ([HttpResponseContext]@{
                            StatusCode = [HttpStatusCode]::BadRequest
                            Body       = @{ Results = "'$VariableType' is not a valid variable type. Use string, integer, boolean, json, list, or collection." }
                        })
                }

                # Rejected here rather than at deployment: a mistyped value would otherwise silently fall
                # back to being substituted as a string, in a template that may not be deployed for days.
                $TrimmedValue = ([string]$VariableValue).Trim()
                switch ($VariableType) {
                    'integer' {
                        $Parsed = [decimal]0
                        if (-not [decimal]::TryParse($TrimmedValue, [System.Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture, [ref]$Parsed)) {
                            return ([HttpResponseContext]@{
                                    StatusCode = [HttpStatusCode]::BadRequest
                                    Body       = @{ Results = "Variable '$VariableName' is typed as a number, but '$VariableValue' is not a number." }
                                })
                        }
                    }
                    'boolean' {
                        if ($TrimmedValue -notin @('true', 'false', '1', '0', 'yes', 'no')) {
                            return ([HttpResponseContext]@{
                                    StatusCode = [HttpStatusCode]::BadRequest
                                    Body       = @{ Results = "Variable '$VariableName' is typed as boolean, but '$VariableValue' is not true or false." }
                                })
                        }
                    }
                    'json' {
                        try {
                            $null = ConvertFrom-Json -InputObject $TrimmedValue -Depth 100 -ErrorAction Stop
                        } catch {
                            return ([HttpResponseContext]@{
                                    StatusCode = [HttpStatusCode]::BadRequest
                                    Body       = @{ Results = "Variable '$VariableName' is typed as json, but its value is not valid JSON: $($_.Exception.Message)" }
                                })
                        }
                    }
                    { $_ -in @('list', 'collection') } {
                        # One value per line is stored as the JSON array the substitution reads.
                        # A line may start with '[' ('[HQ] Office'), so only parseable or JSON-looking values count as JSON.
                        $IsJsonArray = $TrimmedValue.StartsWith('[') -and (Test-Json -Json $TrimmedValue -ErrorAction SilentlyContinue)
                        if (-not $IsJsonArray -and -not $TrimmedValue.StartsWith('{') -and -not $TrimmedValue.StartsWith('["')) {
                            $TrimmedValue = ConvertTo-Json -InputObject @($TrimmedValue -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -Compress
                            $VariableValue = $TrimmedValue
                        }
                        if (-not $TrimmedValue.StartsWith('[') -or -not (Test-Json -Json $TrimmedValue -ErrorAction SilentlyContinue)) {
                            return ([HttpResponseContext]@{
                                    StatusCode = [HttpStatusCode]::BadRequest
                                    Body       = @{ Results = "Variable '$VariableName' is typed as $VariableType, but its value is not a JSON array such as [""Site A"",""Site B""]." }
                                })
                        }
                    }
                }

                # A list or collection on a tenant group or tenant adds its entries to the inherited list instead of replacing it.
                $JoinInherited = $customerId -ne 'AllTenants' -and $VariableType -in @('list', 'collection') -and $Request.Body.JoinInherited -eq $true

                if ($Action -eq 'PreviewValue') {
                    $Token = '"%{0}%"' -f $VariableName
                    $PreviewVariable = @{ Name = $VariableName; Value = $VariableValue; VariableType = $VariableType; JoinInherited = $JoinInherited }
                    $PreviewTenant = if ($customerId -ne 'AllTenants' -and $customerId -notlike 'group:*') { $customerId } else { '' }
                    $Samples = [ordered]@{
                        'A field'               = $Token
                        'A list entry'          = '[{0}]' -f $Token
                        'An Intune list entry'  = '[{{"value":{0}}}]' -f $Token
                        'Inside text'           = '"Text {0} text"' -f $Token.Trim('"')
                    }
                    $Body = @{
                        Results = @(foreach ($Sample in $Samples.GetEnumerator()) {
                                $Resolved = Get-CIPPTextReplacement -TenantFilter $PreviewTenant -Text ('{{"v":{0}}}' -f $Sample.Value) -EscapeForJson -PreviewVariable $PreviewVariable
                                @{ Usage = $Sample.Key; Template = $Sample.Value; Result = $Resolved.Substring(5, $Resolved.Length - 6) }
                            })
                    }
                    break
                }

                $VariableEntity = @{
                    PartitionKey  = $customerId
                    RowKey        = $VariableName
                    Value         = $VariableValue
                    Description   = $VariableDescription
                    VariableType  = $VariableType
                    JoinInherited = $JoinInherited
                }

                Add-CIPPAzDataTableEntity @Table -Entity $VariableEntity -Force
                $Result = "Variable '$VariableName' saved successfully"
                Write-LogMessage -headers $Headers -API $APIName -tenant $customerId -message $Result -Sev 'Info'
                $Body = @{ Results = $Result }
            }
            'Delete' {
                $VariableName = $Request.Body.RowKey

                $VariableEntity = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq '$(ConvertTo-CIPPODataFilterValue -Value $customerId)' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $VariableName -Type String)'" -ErrorAction Stop
                if ($VariableEntity) {
                    Remove-CIPPAzDataTableEntity @Table -Entity $VariableEntity -Force
                    $Result = "Variable '$VariableName' deleted successfully"
                    Write-LogMessage -headers $Headers -API $APIName -tenant $customerId -message $Result -Sev 'Info'
                    $Body = @{ Results = $Result }
                } else {
                    $StatusCode = [HttpStatusCode]::NotFound
                    $Body = @{ Results = "Variable '$VariableName' not found" }
                }
            }
            default {
                $StatusCode = [HttpStatusCode]::BadRequest
                $Body = @{ Results = 'Invalid action' }
            }
        }

        # Dynamic tenant groups with a rule on this variable are re-evaluated now instead of at the next
        # scheduled run. Group variables are skipped: dynamic rules never read them.
        if ($Action -in @('AddEdit', 'Delete') -and $StatusCode -eq [HttpStatusCode]::OK -and $customerId -notlike 'group:*') {
            try {
                $GroupTable = Get-CIPPTable -tablename 'TenantGroups'
                $DynamicGroups = Get-CIPPAzDataTableEntity @GroupTable -Filter "PartitionKey eq 'TenantGroup' and GroupType eq 'dynamic'" -Property 'PartitionKey', 'RowKey', 'DynamicRules' -ErrorAction Stop
                $AffectedGroups = @(foreach ($Group in $DynamicGroups) {
                        if (-not $Group.DynamicRules) { continue }
                        # An unreadable rule set on one group must not stop the others from updating
                        try { $Rules = @($Group.DynamicRules | ConvertFrom-Json -ErrorAction Stop) } catch { continue }
                        foreach ($Rule in $Rules) {
                            if ($Rule.property -eq 'customVariable' -and ($Rule.value.variableName.value ?? $Rule.value.variableName) -eq $VariableName) {
                                $Group.RowKey
                                break
                            }
                        }
                    })
                if ($AffectedGroups) {
                    # A tenant's own variable can only move that tenant; a global one can move any.
                    $null = Start-TenantDynamicGroupOrchestrator -GroupId $AffectedGroups -TenantFilter $(if ($customerId -ne 'AllTenants') { $customerId })
                    $Body.Results = "$($Body.Results). Dynamic tenant groups using this variable will be updated in the background."
                    Write-LogMessage -headers $Headers -API $APIName -tenant $customerId -message "Queued $($AffectedGroups.Count) dynamic tenant group(s) for re-evaluation after a change to variable '$VariableName'" -Sev 'Info'
                }
            } catch {
                $Body.Results = "$($Body.Results). Dynamic tenant groups using this variable could not be updated now and will follow at the next scheduled run."
                Write-LogMessage -headers $Headers -API $APIName -tenant $customerId -message "Variable '$VariableName' was changed, but its dynamic tenant groups could not be queued for re-evaluation: $($_.Exception.Message)" -Sev 'Error' -LogData (Get-CippException -Exception $_)
            }
        }

        return ([HttpResponseContext]@{
                StatusCode = $StatusCode
                Body       = $Body
            })
    } catch {
        $ErrorMsg = "Failed to process the variables request: $($_.Exception.Message)"
        $ErrorStatus = Get-CippErrorStatusCode -ErrorRecord $_
        Write-LogMessage -headers $Headers -API $APIName -tenant ($customerId ?? 'Global') -message $ErrorMsg -Sev ([int]$ErrorStatus -ge 500 ? 'Error' : 'Warning') -LogData (Get-CippException -Exception $_)
        return ([HttpResponseContext]@{
                StatusCode = $ErrorStatus
                Body       = @{ Results = $ErrorMsg }
            })
    }
}
