Function Invoke-ListRetentionCompliancePolicy {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.RetentionCompliancePolicy.Read
    .DESCRIPTION
        Lists retention compliance policies and their associated rules from the Security & Compliance Center, including Teams, Viva Engage and Copilot (app retention) policies.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $TenantFilter = $Request.Query.tenantFilter

    # Get-RetentionCompliancePolicy only populates the per-location properties (ExchangeLocation, ...) when
    # -DistributionDetail is set. Without it the flat 'Workload' string it returns is a fixed superset
    # ('Exchange, SharePoint, OneDriveForBusiness, Skype, ModernGroup, DynamicScope') that does not reflect
    # the policy's real scope, so we derive the scope from the populated location fields instead.
    $LocationLabels = [ordered]@{
        ExchangeLocation      = 'Exchange'
        SharePointLocation    = 'SharePoint'
        OneDriveLocation      = 'OneDrive'
        ModernGroupLocation   = 'Microsoft 365 Groups'
        TeamsChatLocation     = 'Teams Chats'
        TeamsChannelLocation  = 'Teams Channels'
        SkypeLocation         = 'Skype'
        PublicFolderLocation  = 'Public Folders'
        AdaptiveScopeLocation = 'Adaptive Scope'
    }
    $ApplicationLabels = @{
        'User:TeamsChatUserInteractions'           = 'Teams Chats'
        'Group:MicrosoftTeams'                     = 'Teams Channel Messages'
        'User:MicrosoftTeamsChannelMessages'       = 'Teams Private Channel Messages'
        'User:MicrosoftTeamsCallLog'               = 'Teams Call Logs and Call Data Records'
        Yammer                                     = 'Viva Engage'
        VivaEngage                                 = 'Viva Engage'
        M365Copilot                                = 'Microsoft Copilot Experiences'
        CopilotStudio                              = 'Microsoft Copilot Experiences'
        CopilotForSecurity                         = 'Microsoft Copilot Experiences'
        CopilotinFabricPowerBI                     = 'Microsoft Copilot Experiences'
        CopilotinBusinessApplicationplatformsSales = 'Microsoft Copilot Experiences'
        SQLCopilot                                 = 'Microsoft Copilot Experiences'
        MicrosoftCopilotMemory                     = 'Microsoft Copilot Memory'
        Entrabased3PAIApps                         = 'Enterprise AI Apps'
        ChatGPTEnterprise                          = 'Enterprise AI Apps'
        AzureAIServices                            = 'Enterprise AI Apps'
        CloudAIAppChatGPTConsumer                  = 'Other AI Apps'
        CloudAIAppGoogleGemini                     = 'Other AI Apps'
        BingConsumer                               = 'Other AI Apps'
        DeepSeek                                   = 'Other AI Apps'
    }

    try {
        # Teams-scoped retention policies are not returned by the default call - they require -TeamsPolicyOnly.
        # Fetch every set (with distribution detail for the real location data) and merge, de-duped by Guid.
        $Read = 'retention policies'
        $Policies = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RetentionCompliancePolicy' -cmdParams @{ DistributionDetail = $true } -Compliance -AsApp -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
        $Read = 'Teams-only retention policies'
        $TeamsPolicies = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RetentionCompliancePolicy' -cmdParams @{ DistributionDetail = $true; TeamsPolicyOnly = $true } -Compliance -AsApp -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
        $Read = 'Teams, Viva Engage and Copilot retention policies'
        $AppPolicies = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-AppRetentionCompliancePolicy' -cmdParams @{ DistributionDetail = $true } -Compliance -AsApp -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*

        $SeenGuids = [System.Collections.Generic.HashSet[string]]::new()
        $AllPolicies = foreach ($Policy in @($Policies; $TeamsPolicies; $AppPolicies)) {
            if ($Policy -and $SeenGuids.Add([string]$Policy.Guid)) { $Policy }
        }

        $Read = 'retention rules'
        $Rules = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RetentionComplianceRule' -Compliance -AsApp -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
        $Read = 'Teams, Viva Engage and Copilot retention rules'
        $AppRules = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-AppRetentionComplianceRule' -Compliance -AsApp -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
        $Read = $null

        # Each family's rules join only its own policies, so a rule returned by both reads is never counted twice.
        $RulesByPolicy = @{}
        foreach ($Rule in @($Rules)) {
            if (-not $Rule.Policy) { continue }
            if (-not $RulesByPolicy.ContainsKey([string]$Rule.Policy)) { $RulesByPolicy[[string]$Rule.Policy] = [System.Collections.Generic.List[object]]::new() }
            $RulesByPolicy[[string]$Rule.Policy].Add($Rule)
        }
        $AppRulesByPolicy = @{}
        foreach ($Rule in @($AppRules)) {
            if (-not $Rule.Policy) { continue }
            if (-not $AppRulesByPolicy.ContainsKey([string]$Rule.Policy)) { $AppRulesByPolicy[[string]$Rule.Policy] = [System.Collections.Generic.List[object]]::new() }
            $AppRulesByPolicy[[string]$Rule.Policy].Add($Rule)
        }

        $GraphRequest = foreach ($Policy in $AllPolicies) {
            $IsAppPolicy = $Policy.Type -eq 'AppRetention'
            $RuleIndex = if ($IsAppPolicy) { $AppRulesByPolicy } else { $RulesByPolicy }
            # Get-RetentionComplianceRule reports its parent policy via the policy Guid, not the policy Name.
            $PolicyRules = @(foreach ($Rule in $RuleIndex[[string]$Policy.Guid]) { $Rule })
            $PrimaryRule = $PolicyRules | Select-Object -First 1

            # An app policy's ExchangeLocation holds the users it covers, so its scope comes from Applications.
            $Locations = if ($IsAppPolicy) {
                $Labels = [System.Collections.Generic.List[string]]::new()
                foreach ($Application in @($Policy.Applications)) {
                    $Scope, $Apps = ([string]$Application).Split(':', 2)
                    foreach ($App in "$Apps".Split(',')) {
                        if (-not $App.Trim()) { continue }
                        $Label = $ApplicationLabels["$($Scope):$($App.Trim())"] ?? $ApplicationLabels[$App.Trim()] ?? "$($Scope):$($App.Trim())"
                        if (-not $Labels.Contains($Label)) { $Labels.Add($Label) }
                    }
                }
                $Labels
            } else {
                # Real scope is the set of location fields that actually carry a value.
                foreach ($Field in $LocationLabels.Keys) {
                    if (@($Policy.$Field).Where({ $_ }).Count -gt 0) { $LocationLabels[$Field] }
                }
            }

            $RetentionDuration = if ($PrimaryRule) {
                if ([string]::IsNullOrEmpty([string]$PrimaryRule.RetentionDuration) -or $PrimaryRule.RetentionDuration -eq 'Unlimited') { 'Unlimited' } else { $PrimaryRule.RetentionDuration }
            } else { $null }

            # Note: Get-RetentionCompliancePolicy -DistributionDetail returns its own (empty) 'Locations'
            # property, so the derived scope summary is exposed as 'ScopedLocations' to avoid the collision
            # (Select-Object silently drops a computed property whose name already exists on the object).
            $Policy | Select-Object *,
            @{l = 'AssociatedRules'; e = { $PolicyRules } },
            @{l = 'RuleCount'; e = { $PolicyRules.Count } },
            @{l = 'ScopedLocations'; e = { @($Locations) -join ', ' } },
            @{l = 'RetentionAction'; e = { $PrimaryRule.RetentionComplianceAction } },
            @{l = 'RetentionDuration'; e = { $RetentionDuration } }
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = [HttpStatusCode]::InternalServerError
        $GraphRequest = if ($Read) { "Could not read the $($Read): $ErrorMessage" } else { $ErrorMessage }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($GraphRequest)
        })

}
