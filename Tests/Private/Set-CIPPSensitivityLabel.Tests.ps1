# Pester tests for Set-CIPPSensitivityLabel
# Regression guard for https://github.com/CyberDrain/CIPP/issues/775: a captured label with template-based
# encryption failed to deploy because EncryptionRightsDefinitions was sent as a JSON array of
# 'identity:rights' strings. The cmdlet parameter is a single EncryptionRightsDefinitionsParameter value
# ('Identity1:Rights;Identity2:Rights'), so the AdminApi could not bind the List[string] it deserialized.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'

    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, $useSystemMailbox) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [PSCustomObject]@{ NormalizedError = "$($Exception.Exception.Message)" } }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text) $Text -replace '%defaultdomain%', 'target.onmicrosoft.com' }

    . (Join-Path $Public 'Get-CIPPSensitivityLabelField.ps1')
    . (Join-Path $Public 'ConvertTo-CIPPSensitivityLabelRights.ps1')
    . (Join-Path $Public 'ConvertTo-CIPPSensitivityLabelParams.ps1')
    . (Join-Path $Public 'Format-CIPPCompliancePolicyParams.ps1')
    . (Join-Path $Public 'ConvertTo-CIPPComplianceSetParams.ps1')
    . (Join-Path $Public 'ConvertTo-CIPPExoHashtable.ps1')
    . (Join-Path $Public 'Set-CIPPSensitivityLabel.ps1')

    # The label from the issue report, as captured by Get-Label and stored as a template.
    $script:IssueTemplate = @'
{"DisplayName":"Confidential","Name":"Confidential","Comment":"Client data","Settings":["[isparent, False]","[contenttype, File, Email, Teamwork]","[tooltip, Client data]","[displayname, Confidential]","[color, #EAA300]"],"LabelActions":["{\"Type\":\"encrypt\",\"SubType\":null,\"Settings\":[{\"Key\":\"protectiontype\",\"Value\":\"template\"},{\"Key\":\"disabled\",\"Value\":\"false\"},{\"Key\":\"templateid\",\"Value\":\"2dcacb2f-6b6b-49d1-9625-c0ae349ac5c9\"},{\"Key\":\"templatearchived\",\"Value\":\"False\"},{\"Key\":\"linkedtemplateid\",\"Value\":\"2dcacb2f-6b6b-49d1-9625-c0ae349ac5c9\"},{\"Key\":\"contentexpiredondateindaysornever\",\"Value\":\"Never\"},{\"Key\":\"offlineaccessdays\",\"Value\":\"-1\"},{\"Key\":\"rightsdefinitions\",\"Value\":\"[{\\\"Identity\\\":\\\"%defaultdomain%\\\",\\\"Rights\\\":\\\"VIEW,VIEWRIGHTSDATA,DOCEDIT,EDIT,PRINT,EXTRACT,REPLY,REPLYALL,FORWARD,OBJMODEL\\\"}]\"},{\"Key\":\"disableautomaticownerrights\",\"Value\":\"False\"}]}","{\"Type\":\"applycontentmarking\",\"SubType\":\"footer\",\"Settings\":[{\"Key\":\"text\",\"Value\":\"Confidential\"},{\"Key\":\"fontsize\",\"Value\":\"10\"},{\"Key\":\"fontcolor\",\"Value\":\"#000000\"},{\"Key\":\"alignment\",\"Value\":\"Left\"},{\"Key\":\"margin\",\"Value\":\"5\"},{\"Key\":\"placement\",\"Value\":\"Footer\"},{\"Key\":\"disabled\",\"Value\":\"false\"}]}"],"Conditions":[],"LocaleSettings":[],"ParentId":null,"Tooltip":"Client data","ContentType":"File, Email, Teamwork","ParentLabelDisplayName":null,"Priority":2,"Disabled":false,"GUID":"6d4cdb63-adb4-4d2c-a988-3f7f5a4b99b9"}
'@ | ConvertFrom-Json
}

Describe 'Set-CIPPSensitivityLabel encryption rights (issue #775)' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -in @('Get-Label', 'Get-LabelPolicy')) { return @() }
        }
    }

    It 'sends EncryptionRightsDefinitions to New-Label as a single string, not an array' {
        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:IssueTemplate -APIName 'Test'

        $Result | Should -BeLike 'Created sensitivity label*'
        $NewLabel = $script:Calls | Where-Object { $_.Cmdlet -eq 'New-Label' } | Select-Object -First 1
        $NewLabel | Should -Not -BeNullOrEmpty

        $Rights = $NewLabel.Params['EncryptionRightsDefinitions']
        $Rights | Should -BeOfType [string]
        $Rights | Should -Be 'target.onmicrosoft.com:VIEW,VIEWRIGHTSDATA,DOCEDIT,EDIT,PRINT,EXTRACT,REPLY,REPLYALL,FORWARD,OBJMODEL'

        # The tenant-scoped RMS template ids must not travel with the label.
        $NewLabel.Params.ContainsKey('EncryptionTemplateId') | Should -BeFalse
        $NewLabel.Params.ContainsKey('EncryptionLinkedTemplateId') | Should -BeFalse
        $NewLabel.Params['EncryptionProtectionType'] | Should -Be 'Template'
        $NewLabel.Params['ApplyContentMarkingFooterText'] | Should -Be 'Confidential'
    }

    It 'joins several grants with ";" into one value' {
        $Template = [PSCustomObject]@{
            Name                        = 'Multi'
            DisplayName                 = 'Multi'
            EncryptionEnabled           = $true
            EncryptionProtectionType    = 'Template'
            EncryptionRightsDefinitions = @('AuthenticatedUsers:VIEW', 'admin@contoso.com:VIEW,EDIT,PRINT')
        }

        $null = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $Template -APIName 'Test'

        $NewLabel = $script:Calls | Where-Object { $_.Cmdlet -eq 'New-Label' } | Select-Object -First 1
        $NewLabel.Params['EncryptionRightsDefinitions'] | Should -BeOfType [string]
        $NewLabel.Params['EncryptionRightsDefinitions'] | Should -Be 'AuthenticatedUsers:VIEW;admin@contoso.com:VIEW,EDIT,PRINT'
    }

    It 'passes a manually authored single-string value through unchanged' {
        $Template = [PSCustomObject]@{
            Name                        = 'Manual'
            DisplayName                 = 'Manual'
            EncryptionEnabled           = $true
            EncryptionProtectionType    = 'Template'
            EncryptionRightsDefinitions = 'AuthenticatedUsers:VIEW;admin@contoso.com:EDIT'
        }

        $null = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $Template -APIName 'Test'

        $NewLabel = $script:Calls | Where-Object { $_.Cmdlet -eq 'New-Label' } | Select-Object -First 1
        $NewLabel.Params['EncryptionRightsDefinitions'] | Should -Be 'AuthenticatedUsers:VIEW;admin@contoso.com:EDIT'
    }

    It 'uses the same single-string shape on the Set-Label update path' {
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq 'Get-Label') { return @([PSCustomObject]@{ Name = 'Confidential'; DisplayName = 'Confidential'; Guid = 'abc'; ImmutableId = 'abc' }) }
            if ($cmdlet -eq 'Get-LabelPolicy') { return @() }
        }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:IssueTemplate -APIName 'Test'

        $Result | Should -BeLike 'Updated sensitivity label*'
        $SetLabel = $script:Calls | Where-Object { $_.Cmdlet -eq 'Set-Label' -and $_.Params.ContainsKey('EncryptionRightsDefinitions') } | Select-Object -First 1
        $SetLabel | Should -Not -BeNullOrEmpty
        $SetLabel.Params['EncryptionRightsDefinitions'] | Should -BeOfType [string]
        $SetLabel.Params['EncryptionRightsDefinitions'] | Should -Be 'target.onmicrosoft.com:VIEW,VIEWRIGHTSDATA,DOCEDIT,EDIT,PRINT,EXTRACT,REPLY,REPLYALL,FORWARD,OBJMODEL'
    }
}

Describe 'Set-CIPPSensitivityLabel label groups (issue #895)' {
    BeforeAll {
        # A captured label group: Get-Label reports ContentType 'None' and the template keep-list drops IsLabelGroup.
        $script:GroupTemplate = [PSCustomObject]@{
            DisplayName  = 'Confidential'
            Name         = 'Confidential'
            Settings     = @('[isparent, True]', '[contenttype, None]')
            LabelActions = @()
            ContentType  = 'None'
            Tooltip      = 'Sensitive business data'
            Priority     = 5
        }
    }

    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
    }

    It 'creates the group with -IsLabelGroup and without ContentType' {
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -in @('Get-Label', 'Get-LabelPolicy')) { return @() }
        }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:GroupTemplate -APIName 'Test'

        $Result | Should -BeLike 'Created sensitivity label*'
        $NewLabel = $script:Calls | Where-Object { $_.Cmdlet -eq 'New-Label' } | Select-Object -First 1
        $NewLabel.Params['IsLabelGroup'] | Should -BeTrue
        $NewLabel.Params.ContainsKey('ContentType') | Should -BeFalse
    }

    It 'updates an existing group without ContentType or IsLabelGroup' {
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq 'Get-Label') { return @([PSCustomObject]@{ Name = 'Confidential'; DisplayName = 'Confidential'; Guid = 'abc'; ImmutableId = 'abc' }) }
            if ($cmdlet -eq 'Get-LabelPolicy') { return @() }
        }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:GroupTemplate -APIName 'Test'

        $Result | Should -BeLike 'Updated sensitivity label*'
        foreach ($Call in @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-Label' })) {
            $Call.Params.ContainsKey('ContentType') | Should -BeFalse
            $Call.Params.ContainsKey('IsLabelGroup') | Should -BeFalse
        }
    }
}

Describe 'Set-CIPPSensitivityLabel label policy' {
    BeforeAll {
        $script:PolicyTemplate = [PSCustomObject]@{
            Name         = 'Internal'
            DisplayName  = 'Internal'
            ContentType  = 'File, Email'
            PolicyParams = [PSCustomObject]@{ Name = 'Company Labels'; Settings = [PSCustomObject]@{ requiredowngradejustification = 'true' } }
        }
        $script:Policy = [PSCustomObject]@{ Name = 'Company Labels'; Labels = @('Public', 'Internal') }
    }

    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:Policies = @()
        $script:Labels = @()
        Mock Write-LogMessage { }
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq 'Get-Label') { return $script:Labels }
            if ($cmdlet -eq 'Get-LabelPolicy') { return $script:Policies }
        }
    }

    It 'does not re-add a label the policy already publishes' {
        $script:Policies = @($script:Policy)

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:PolicyTemplate -APIName 'Test'

        $Result | Should -BeLike 'Created sensitivity label*'
        $SetPolicy = @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-LabelPolicy' })
        $SetPolicy.Count | Should -Be 1
        $SetPolicy[0].Params.ContainsKey('AddLabels') | Should -BeFalse
        $SetPolicy[0].Params['Identity'] | Should -Be 'Company Labels'
    }

    It 'adds a label the policy does not publish yet' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Company Labels'; Labels = @('Public') })

        $null = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:PolicyTemplate -APIName 'Test'

        $SetPolicy = @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-LabelPolicy' })
        @($SetPolicy[0].Params['AddLabels']) | Should -Be @('Internal')
    }

    It 'recognizes a published portal-created label when the template uses its display name' {
        $LabelName = '88864dd9-ede2-4f2c-9684-0a8e47e1ae5b'
        $script:Labels = @([PSCustomObject]@{ Name = $LabelName; DisplayName = 'Internal' })
        $script:Policies = @([PSCustomObject]@{ Name = 'Company Labels'; Labels = $LabelName })

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:PolicyTemplate -APIName 'Test'

        $Result | Should -BeLike 'Updated sensitivity label*'
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-Label' -and $cmdParams['Identity'] -eq $LabelName }
        $SetPolicy = @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-LabelPolicy' })
        $SetPolicy.Count | Should -Be 1
        $SetPolicy[0].Params.ContainsKey('AddLabels') | Should -BeFalse
    }

    It 'filters published labels requested by GUID or display name and still adds unpublished labels' {
        $PublishedGuid = '5c4c8f75-a2ce-40c8-94ac-678a10c59f1d'
        $PortalLabelName = '88864dd9-ede2-4f2c-9684-0a8e47e1ae5b'
        $script:Labels = @(
            [PSCustomObject]@{ Name = 'Public'; DisplayName = 'Public'; Guid = $PublishedGuid }
            [PSCustomObject]@{ Name = $PortalLabelName; DisplayName = "Confidential`u{200b}" }
        )
        $script:Policies = @([PSCustomObject]@{ Name = 'Company Labels'; Labels = @('Public', $PortalLabelName) })
        $Template = [PSCustomObject]@{
            Name         = 'Internal'
            DisplayName  = 'Internal'
            ContentType  = 'File, Email'
            PolicyParams = [PSCustomObject]@{ Name = 'Company Labels'; Labels = @($PublishedGuid, 'Confidential', 'Internal') }
        }

        $null = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $Template -APIName 'Test'

        $SetPolicy = @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-LabelPolicy' })
        @($SetPolicy[0].Params['AddLabels']) | Should -Be @('Internal')
    }

    It 'matches a display name with a zero-width space the way -eq does (<Case>)' -ForEach @(
        @{ Case = 'in the tenant'; TenantDisplayName = "Confidential$([char]0x200B)"; Requested = 'Confidential' }
        @{ Case = 'in the template'; TenantDisplayName = 'Confidential'; Requested = "Confidential$([char]0x200B)" }
    ) {
        $PortalLabelName = '88864dd9-ede2-4f2c-9684-0a8e47e1ae5b'
        $script:Labels = @([PSCustomObject]@{ Name = $PortalLabelName; DisplayName = $TenantDisplayName })
        $script:Policies = @([PSCustomObject]@{ Name = 'Company Labels'; Labels = @($PortalLabelName) })
        $Template = [PSCustomObject]@{
            Name         = 'Internal'
            DisplayName  = 'Internal'
            ContentType  = 'File, Email'
            PolicyParams = [PSCustomObject]@{ Name = 'Company Labels'; Labels = @($Requested, 'Internal') }
        }

        $null = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $Template -APIName 'Test'

        $TenantDisplayName -eq $Requested | Should -BeTrue
        $SetPolicy = @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-LabelPolicy' })
        @($SetPolicy[0].Params['AddLabels']) | Should -Be @('Internal')
    }

    It 'refuses a template whose display name matches more than one label' {
        $script:Labels = @(
            [PSCustomObject]@{ Name = '88864dd9-ede2-4f2c-9684-0a8e47e1ae5b'; DisplayName = 'Internal' }
            [PSCustomObject]@{ Name = 'b3c1e6a2-6f0e-4f43-9d55-2f7d1c0a9e11'; DisplayName = 'Internal' }
        )

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:PolicyTemplate -APIName 'Test'

        $Result | Should -BeLike "Could not deploy sensitivity label 'Internal'*More than one sensitivity label*"
        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -like 'New-*' -or $cmdlet -like 'Set-*' }
    }

    It 'sends no Set-LabelPolicy when the label is published and nothing else would change' {
        $script:Policies = @($script:Policy)
        $Template = [PSCustomObject]@{ Name = 'Internal'; DisplayName = 'Internal'; ContentType = 'File, Email'; PolicyParams = [PSCustomObject]@{ Name = 'Company Labels' } }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $Template -APIName 'Test'

        $Result | Should -BeLike 'Created sensitivity label*'
        @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-LabelPolicy' }).Count | Should -Be 0
    }

    It 'leaves the label unpublished, without failing, when the policy does not exist and the template names no location' {
        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:PolicyTemplate -APIName 'Test'

        $Result | Should -BeLike "Created sensitivity label 'Internal'*not published yet*'Company Labels' does not exist*"
        @($script:Calls | Where-Object { $_.Cmdlet -eq 'New-LabelPolicy' }).Count | Should -Be 0
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Warning' -and $message -like '*not published yet*' }
    }

    It 'does not count a location exception as a location' {
        $Template = [PSCustomObject]@{
            Name         = 'Internal'
            DisplayName  = 'Internal'
            ContentType  = 'File, Email'
            PolicyParams = [PSCustomObject]@{ Name = 'Company Labels'; ExchangeLocationException = 'user@contoso.com' }
        }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $Template -APIName 'Test'

        $Result | Should -BeLike '*not published yet*'
        @($script:Calls | Where-Object { $_.Cmdlet -eq 'New-LabelPolicy' }).Count | Should -Be 0
    }

    It 'creates the policy when the template names a location' {
        $Template = [PSCustomObject]@{
            Name         = 'Public'
            DisplayName  = 'Public'
            ContentType  = 'File, Email'
            PolicyParams = [PSCustomObject]@{ Name = 'Company Labels'; ExchangeLocation = 'user@contoso.com' }
        }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $Template -APIName 'Test'

        $Result | Should -Be "Created sensitivity label 'Public' in target.onmicrosoft.com."
        $NewPolicy = @($script:Calls | Where-Object { $_.Cmdlet -eq 'New-LabelPolicy' })
        $NewPolicy.Count | Should -Be 1
        @($NewPolicy[0].Params['Labels']) | Should -Be @('Public')
    }

    It 'fails the deploy when the policy cannot be read, instead of treating it as absent' {
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq 'Get-Label') { return @() }
            if ($cmdlet -eq 'Get-LabelPolicy') { throw 'The operation could not be performed.' }
        }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:PolicyTemplate -APIName 'Test'

        $Result | Should -BeLike 'Could not deploy sensitivity label*The operation could not be performed.'
    }

    It 'does not send writes if the target label lookup failed' {
        Mock New-ExoRequest {
            if ($cmdlet -eq 'Get-Label') { throw 'The operation could not be performed.' }
        }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:PolicyTemplate -APIName 'Test'

        $Result | Should -BeLike 'Could not deploy sensitivity label*The operation could not be performed.'
        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -like 'New-*' -or $cmdlet -like 'Set-*' }
    }

    It 'reports a policy refusal as a failed deploy' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Company Labels'; Labels = @('Public') })
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq 'Get-Label') { return @() }
            if ($cmdlet -eq 'Get-LabelPolicy') { return $script:Policies }
            if ($cmdlet -eq 'Set-LabelPolicy') { throw 'LabelAlreadyPublishedException' }
        }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:PolicyTemplate -APIName 'Test'

        $Result | Should -BeLike 'Could not deploy sensitivity label*LabelAlreadyPublishedException'
    }
}

Describe 'Set-CIPPSensitivityLabel parent link on update' {
    BeforeAll {
        $script:ChildTemplate = [PSCustomObject]@{
            Name                   = 'Child'
            DisplayName            = 'Child'
            ContentType            = 'File, Email'
            ParentId               = '1f2e3d4c-5b6a-4978-8a9b-0c1d2e3f4a5b'
            ParentLabelDisplayName = 'Group'
        }
        $script:Group = [PSCustomObject]@{ Name = 'Group'; DisplayName = 'Group'; Guid = '8f9385cc-40a6-449a-802f-f0864324d80b'; ImmutableId = '8f9385cc-40a6-449a-802f-f0864324d80b'; ParentId = $null }
    }

    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:Labels = @()
        Mock Write-LogMessage { }
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq 'Get-Label') { return $script:Labels }
        }
    }

    It 'links an existing top-level label to its parent' {
        $script:Labels = @($script:Group, [PSCustomObject]@{ Name = 'Child'; DisplayName = 'Child'; Guid = 'ff6d3cab-5ced-4ee7-811b-28616a29f48a'; ImmutableId = 'ff6d3cab-5ced-4ee7-811b-28616a29f48a'; ParentId = $null })

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:ChildTemplate -APIName 'Test'

        $Result | Should -BeLike 'Updated sensitivity label*'
        $SetLabel = @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-Label' })
        $SetLabel.Count | Should -Be 2
        $SetLabel[0].Params.ContainsKey('ParentId') | Should -BeFalse
        $SetLabel[1].Params.Keys.Count | Should -Be 2
        $SetLabel[1].Params['Identity'] | Should -Be 'Child'
        $SetLabel[1].Params['ParentId'] | Should -Be '8f9385cc-40a6-449a-802f-f0864324d80b'
    }

    It 'does not send the parent when the label already sits under it' {
        $script:Labels = @($script:Group, [PSCustomObject]@{ Name = 'Child'; DisplayName = 'Child'; Guid = 'ff6d3cab-5ced-4ee7-811b-28616a29f48a'; ImmutableId = 'ff6d3cab-5ced-4ee7-811b-28616a29f48a'; ParentId = '8f9385cc-40a6-449a-802f-f0864324d80b' })

        $null = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:ChildTemplate -APIName 'Test'

        $SetLabel = @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-Label' })
        $SetLabel.Count | Should -Be 1
        $SetLabel[0].Params.ContainsKey('ParentId') | Should -BeFalse
    }

    It 'finds the group when Purview migration reused the old parent GUID for a sublabel' {
        $script:Labels = @(
            [PSCustomObject]@{ Name = 'LegacyGroup'; DisplayName = 'Group'; Guid = $script:ChildTemplate.ParentId; ParentId = $script:Group.Guid }
            $script:Group
            [PSCustomObject]@{ Name = 'Child'; DisplayName = 'Child'; ParentId = $null }
        )

        $null = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:ChildTemplate -APIName 'Test'

        $Link = @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-Label' -and $_.Params.ContainsKey('ParentId') })
        $Link.Count | Should -Be 1
        $Link[0].Params['ParentId'] | Should -Be $script:Group.Guid
    }

    It 'leaves an existing label where it is when the parent is not in the tenant' {
        $script:Labels = @([PSCustomObject]@{ Name = 'Child'; DisplayName = 'Child'; Guid = 'ff6d3cab-5ced-4ee7-811b-28616a29f48a'; ImmutableId = 'ff6d3cab-5ced-4ee7-811b-28616a29f48a'; ParentId = $null })

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:ChildTemplate -APIName 'Test'

        $Result | Should -BeLike 'Updated sensitivity label*'
        @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-Label' })[0].Params.ContainsKey('ParentId') | Should -BeFalse
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Warning' -and $message -like "The parent label for 'Child' does not exist*" }
    }

    It 'reports a refused parent link as a failed deploy' {
        $script:Labels = @($script:Group, [PSCustomObject]@{ Name = 'Child'; DisplayName = 'Child'; Guid = 'ff6d3cab-5ced-4ee7-811b-28616a29f48a'; ImmutableId = 'ff6d3cab-5ced-4ee7-811b-28616a29f48a'; ParentId = $null })
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq 'Get-Label') { return $script:Labels }
            if ($cmdlet -eq 'Set-Label' -and $cmdParams.ContainsKey('ParentId')) { throw "The label 'Group' is not a label group; a sub-label can only be created under a label group in the modern label scheme." }
        }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $script:ChildTemplate -APIName 'Test'

        $Result | Should -BeLike "Could not deploy sensitivity label 'Child'*is not a label group*"
        @($script:Calls | Where-Object { $_.Cmdlet -eq 'Set-Label' -and -not $_.Params.ContainsKey('ParentId') }).Count | Should -Be 1
    }

    It 'still applies priority and publishes the existing label when Purview refuses the parent link' {
        $script:Labels = @($script:Group, [PSCustomObject]@{ Name = 'Child'; DisplayName = 'Child'; ParentId = $null })
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq 'Get-Label') { return $script:Labels }
            if ($cmdlet -eq 'Get-LabelPolicy') { return [PSCustomObject]@{ Name = 'Company Labels'; Labels = $null } }
            if ($cmdlet -eq 'Set-Label' -and $cmdParams.ContainsKey('ParentId')) { throw 'The parent is not a label group.' }
        }
        $Template = [PSCustomObject]@{
            Name                   = 'Child'
            DisplayName            = 'Child'
            ContentType            = 'File, Email'
            ParentId               = $script:ChildTemplate.ParentId
            ParentLabelDisplayName = 'Group'
            Priority               = 1
            PolicyParams           = [PSCustomObject]@{ Name = 'Company Labels' }
        }

        $Result = Set-CIPPSensitivityLabel -TenantFilter 'target.onmicrosoft.com' -Template $Template -APIName 'Test'

        $Result | Should -BeLike "Could not deploy sensitivity label 'Child'*The parent is not a label group."
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-Label' -and $cmdParams.ContainsKey('Priority') }
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-LabelPolicy' -and 'Child' -in $cmdParams['AddLabels'] }
    }
}
