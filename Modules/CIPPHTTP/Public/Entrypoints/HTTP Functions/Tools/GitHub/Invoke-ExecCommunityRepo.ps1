function Invoke-ExecCommunityRepo {
    <#
    .SYNOPSIS
        Make changes to a community repository
    .DESCRIPTION
        This function makes changes to a community repository in table storage
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.TemplateLibrary.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $Action = $Request.Body.Action
    $Id = $Request.Body.Id
    if ($Request.Body.Id) {
        $Filter = "PartitionKey eq 'CommunityRepos' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Id)'"
    } elseif ($Request.Body.FullName) {
        $Filter = "PartitionKey eq 'CommunityRepos' and FullName eq '$(ConvertTo-CIPPODataFilterValue -Value $Request.Body.FullName)'"
    } else {
        $Results = @(
            @{
                resultText = 'Id or FullName required'
                state      = 'error'
            }
        )
        $Body = @{
            Results = $Results
        }

        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = $Body
            })
        return
    }

    $Table = Get-CIPPTable -TableName CommunityRepos
    $RepoEntity = Get-CIPPAzDataTableEntity @Table -Filter $Filter

    $StatusCode = [HttpStatusCode]::OK
    switch ($Action) {
        'Add' {
            try {
                if ($Id) {
                    if ("$Id" -cnotmatch '^[0-9]+\z') { throw [System.ArgumentException]::new("'$Id' is not a GitHub repository id.") }
                    $Repo = Invoke-GitHubApiRequest -Path "repositories/$($Id)"
                } else {
                    if (-not (Test-CIPPRepoSource -Source $Request.Body.FullName)) { throw [System.ArgumentException]::new("'$($Request.Body.FullName)' is not a GitHub repository (owner/repo).") }
                    $Repo = Invoke-GitHubApiRequest -Path "repos/$($Request.Body.FullName)"
                }
                # The anonymous fallback answers a 404 with a null result instead of throwing;
                # writing that would create a row with an empty RowKey and no name.
                if (-not $Repo.id) {
                    $FailCode = [HttpStatusCode]::NotFound
                    throw "Repository '$($Request.Body.FullName ?? $Id)' was not found on GitHub. Check the owner/repo spelling; a private repository needs the GitHub integration configured with access to it."
                }
                $RepoEntity = @{
                    PartitionKey  = 'CommunityRepos'
                    RowKey        = [string]$Repo.id
                    Name          = [string]$Repo.name
                    Description   = [string]$Repo.description
                    URL           = [string]$Repo.html_url
                    FullName      = [string]$Repo.full_name
                    Owner         = [string]$Repo.owner.login
                    Visibility    = [string]$Repo.visibility
                    WriteAccess   = [bool]$Repo.permissions.push
                    DefaultBranch = [string]$Repo.default_branch
                    Permissions   = [string]($Repo.permissions | ConvertTo-Json -Compress)
                }
                if ($Request.Body.TemplateTypes) {
                    $RepoEntity.TemplateTypes = [string](ConvertTo-Json -InputObject @($Request.Body.TemplateTypes) -Compress)
                }

                Add-CIPPAzDataTableEntity @Table -Entity $RepoEntity -Force | Out-Null

                $Results = @{
                    resultText = "Community repository '$($Repo.name)' added"
                    state      = 'success'
                }
            } catch {
                $StatusCode = $FailCode ?? (Get-CippErrorStatusCode -ErrorRecord $_)
                $Results = @{
                    resultText = "Unable to add repository: $($_.Exception.Message)"
                    state      = 'error'
                }
            }
        }
        'SetTemplateTypes' {
            if (!$RepoEntity) {
                $StatusCode = [HttpStatusCode]::NotFound
                $Results = @{
                    resultText = "Repository $($Id) not found"
                    state      = 'error'
                }
            } else {
                $TemplateTypesJson = [string](ConvertTo-Json -InputObject @($Request.Body.TemplateTypes) -Compress)
                $RepoEntity | Add-Member -NotePropertyName 'TemplateTypes' -NotePropertyValue $TemplateTypesJson -Force
                $null = Add-CIPPAzDataTableEntity @Table -Entity $RepoEntity -Force

                $Results = @{
                    resultText = "Template types updated for $($RepoEntity.Name)"
                    state      = 'success'
                }
            }
        }
        'Update' {
            if ($RepoEntity) {
                if ("$Id" -cnotmatch '^[0-9]+\z') { throw [System.ArgumentException]::new("'$Id' is not a GitHub repository id.") }
                $Repo = Invoke-GitHubApiRequest -Path "repositories/$($Id)"
                if (-not $Repo.id) { throw "Repository $($Id) was not found on GitHub." }
                $Update = @{
                    PartitionKey  = 'CommunityRepos'
                    RowKey        = [string]$Repo.id
                    Name          = [string]$Repo.name
                    Description   = [string]$Repo.description
                    URL           = [string]$Repo.html_url
                    FullName      = [string]$Repo.full_name
                    Owner         = [string]$Repo.owner.login
                    Visibility    = [string]$Repo.visibility
                    WriteAccess   = [bool]$Repo.permissions.push
                    DefaultBranch = [string]$Repo.default_branch
                    Permissions   = [string]($Repo.permissions | ConvertTo-Json -Compress)
                    ETag          = $RepoEntity.ETag
                }

                Update-CIPPAzDataTableEntity @Table -Entity $Update

                $Results = @{
                    resultText = "Repository $($Repo.name) updated"
                    state      = 'success'
                }
            } else {
                $StatusCode = [HttpStatusCode]::NotFound
                $Results = @{
                    resultText = "Repository $($Repo.name) not found"
                    state      = 'error'
                }
            }
        }
        'Delete' {
            if ($RepoEntity) {
                $Delete = $RepoEntity | Select-Object PartitionKey, RowKey, ETag
                Remove-CIPPAzDataTableEntity @Table -Entity $Delete
            }
            $Results = @{
                resultText = "Repository $($RepoEntity.Name) deleted"
                state      = 'success'
            }
        }
        'UploadTemplate' {
            $Branch = $RepoEntity.UploadBranch ?? $RepoEntity.DefaultBranch
            try {
                $Results = Push-CIPPTemplateToRepo -GUID $Request.Body.GUID -FullName $Request.Body.FullName -Message $Request.Body.Message -Branch $Branch
            } catch {
                $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
                $Results = @{ resultText = $_.Exception.Message; state = 'error' }
            }
        }
        'UploadBaseline' {
            # A baseline is not a templates-table row: Export-CIPPBaselineTemplate
            # assembles the portable set - the BaselineTemplate file plus one standard
            # template file per referenced CA/Intune template (packages expanded to
            # their current members). Related templates are separate files, exactly the
            # shape UploadTemplate writes, so they import through the untouched path.
            $Branch = $RepoEntity.UploadBranch ?? $RepoEntity.DefaultBranch
            try {
                $Results = Push-CIPPBaselineToRepo -GUID $Request.Body.GUID -FullName $Request.Body.FullName -Message $Request.Body.Message -Branch $Branch
            } catch {
                $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
                $Results = @{ resultText = $_.Exception.Message; state = 'error' }
            }
        }
        'SetBranch' {
            if (!$RepoEntity) {
                $StatusCode = [HttpStatusCode]::NotFound
                $Results = @{
                    resultText = "Repository $($Id) not found"
                    state      = 'error'
                }
            } else {
                $Branch = $Request.Body.Branch
                if (!$RepoEntity.UploadBranch) {
                    $RepoEntity | Add-Member -NotePropertyName 'UploadBranch' -NotePropertyValue $Branch
                } else {
                    $RepoEntity.UploadBranch = $Branch
                }
                $null = Add-CIPPAzDataTableEntity @Table -Entity $RepoEntity -Force

                $Results = @{
                    resultText = "Branch set to $Branch"
                    state      = 'success'
                }
            }
        }
        'ImportTemplate' {
            $Path = $Request.Body.Path
            $FullName = $Request.Body.FullName
            $Branch = $Request.Body.Branch
            $Force = [bool]$Request.Body.Force
            try {
                $Template = Get-GitHubFileContents -FullName $FullName -Path $Path -Branch $Branch

                $Content = $Template.content | ConvertFrom-Json
                if ($Content.TemplateType -eq 'BaselineTemplate') {
                    # Baseline files carry a referencedTemplates manifest: the importer
                    # fetches every related template from this repo first (the same
                    # related-items pattern as CA named locations), then creates the
                    # baseline itself. Never a templates-table write.
                    $User = $(try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Request.Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null })
                    $ImportResult = Import-CIPPBaselineTemplate -Baseline $Content -FullName $FullName -Branch $Branch -SHA $Template.sha -Path $Path -User $User -Force:$Force
                    $Results = @{
                        resultText = $ImportResult ?? 'Baseline imported'
                        state      = 'success'
                    }
                } else {
                    if ($Content.'@odata.type' -like '*conditionalAccessPolicy*') {
                        $Files = (Get-GitHubFileTree -FullName $FullName -Branch $Branch).tree | Where-Object { $_.path -match '.json$' -and $_.path -notmatch 'NativeImport' } | Select-Object *, @{n = 'html_url'; e = { "https://github.com/$($SplatParams.FullName)/tree/$($SplatParams.Branch)/$($_.path)" } }, @{n = 'name'; e = { ($_.path -split '/')[ -1 ] -replace '\.json$', '' } }

                        $MigrationTable = $Files | Where-Object { $_.name -eq 'MigrationTable' } | Select-Object -Last 1
                        if ($MigrationTable) {
                            Write-Information "Found a migration table, getting contents for $FullName"
                            $MigrationTable = (Get-GitHubFileContents -FullName $FullName -Branch $Branch -Path $MigrationTable.path).content | ConvertFrom-Json
                        }

                        $NamedLocations = $Files | Where-Object { $_.name -match 'ALLOWED COUNTRIES' }
                        $LocationData = foreach ($Location in $NamedLocations) {
                            (Get-GitHubFileContents -FullName $FullName -Branch $Branch -Path $Location.path).content | ConvertFrom-Json
                        }
                    }
                    # A template pushed with the templates it links carries their repo paths: bring them first, keeping their GUIDs
                    $LinkedImported = 0
                    $LinkedFailures = [System.Collections.Generic.List[string]]::new()
                    $LinkedManifest = $Content.LinkedTemplates
                    if ($LinkedManifest -is [string]) { $LinkedManifest = $LinkedManifest | ConvertFrom-Json }
                    foreach ($Linked in @($LinkedManifest).Where({ $_.path })) {
                        try {
                            $LinkedFile = Get-GitHubFileContents -FullName $FullName -Path $Linked.path -Branch $Branch
                            $null = Import-CommunityTemplate -Template ($LinkedFile.content | ConvertFrom-Json) -SHA $LinkedFile.sha -Source $FullName -Path $Linked.path -Force:$Force -ManualImport
                            $LinkedImported++
                        } catch {
                            $LinkedFailures.Add("$($Linked.path): $($_.Exception.Message)")
                        }
                    }
                    $ImportResult = Import-CommunityTemplate -Template $Content -SHA $Template.sha -MigrationTable $MigrationTable -LocationData $LocationData -Source $FullName -Path $Path -Force:$Force -ManualImport

                    $Results = @{
                        resultText = "$($ImportResult ?? 'Template imported')$(if ($LinkedImported) { " Imported $LinkedImported linked template(s)." })$(if ($LinkedFailures.Count) { " Linked templates that could not be imported: $($LinkedFailures -join '; ')" })"
                        state      = $LinkedFailures.Count ? 'warning' : 'success'
                    }
                }
            } catch {
                $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
                $Results = @{
                    resultText = "Error importing template: $($_.Exception.Message)"
                    state      = 'error'
                }
            }
        }
        'UploadScript' {
            $ScriptGuid = $Request.Body.GUID
            $ScriptTable = Get-CippTable -tablename 'CustomPowershellScripts'
            $ScriptFilter = "PartitionKey eq 'CustomScript' and ScriptGuid eq '$(ConvertTo-CIPPODataFilterValue -Value $ScriptGuid)'"
            $ScriptVersions = @(Get-CIPPAzDataTableEntity @ScriptTable -Filter $ScriptFilter)
            $Branch = $RepoEntity.UploadBranch ?? $RepoEntity.DefaultBranch

            if ($ScriptVersions.Count -gt 0) {
                $LatestScript = $ScriptVersions | Sort-Object -Property Version -Descending | Select-Object -First 1
                $ExportData = @{
                    ScriptName           = $LatestScript.ScriptName
                    ScriptContent        = $LatestScript.ScriptContent
                    Description          = $LatestScript.Description
                    Category             = $LatestScript.Category
                    Risk                 = $LatestScript.Risk
                    Pillar               = $LatestScript.Pillar
                    ImplementationEffort = $LatestScript.ImplementationEffort
                    UserImpact           = $LatestScript.UserImpact
                    ReturnType           = $LatestScript.ReturnType
                    MarkdownTemplate     = $LatestScript.MarkdownTemplate
                    ResultSchema         = $LatestScript.ResultSchema
                    ResultMode           = $LatestScript.ResultMode
                }

                $Basename = $LatestScript.ScriptName -replace '\s', '_' -replace '[^\w\d_]', ''
                $Path = 'CustomTests/{0}.json' -f $Basename
                $null = Push-GitHubContent -FullName $Request.Body.FullName -Path $Path -Content ($ExportData | ConvertTo-Json -Depth 10) -Message $Request.Body.Message -Branch $Branch

                $Results = @{
                    resultText = "Custom test '$($LatestScript.ScriptName)' uploaded"
                    state      = 'success'
                }
            } else {
                $StatusCode = [HttpStatusCode]::NotFound
                $Results = @{
                    resultText = "Custom test '$($ScriptGuid)' not found"
                    state      = 'error'
                }
            }
        }
        'ImportScript' {
            $Path = $Request.Body.Path
            $FullName = $Request.Body.FullName
            $Branch = $Request.Body.Branch
            try {
                $FileContent = Get-GitHubFileContents -FullName $FullName -Path $Path -Branch $Branch
                $ScriptData = $FileContent.content | ConvertFrom-Json

                if (-not $ScriptData.ScriptName -or -not $ScriptData.ScriptContent) {
                    $FailCode = [HttpStatusCode]::BadRequest
                    throw 'Invalid custom test file: ScriptName and ScriptContent are required'
                }

                try { Test-CustomScriptSecurity -ScriptContent $ScriptData.ScriptContent } catch { $FailCode = [HttpStatusCode]::BadRequest; throw }

                $ScriptTable = Get-CippTable -tablename 'CustomPowershellScripts'
                $ScriptGuid = (New-Guid).ToString()
                $Version = 1
                $RowKey = '{0}-v{1}' -f $ScriptGuid, $Version

                $Entity = @{
                    PartitionKey         = 'CustomScript'
                    RowKey               = $RowKey
                    ScriptGuid           = $ScriptGuid
                    ScriptName           = $ScriptData.ScriptName
                    Version              = $Version
                    ScriptContent        = $ScriptData.ScriptContent
                    Description          = $ScriptData.Description ?? ''
                    Category             = $ScriptData.Category ?? ''
                    Risk                 = $ScriptData.Risk ?? 'Medium'
                    Pillar               = $ScriptData.Pillar ?? 'Identity'
                    ImplementationEffort = $ScriptData.ImplementationEffort ?? 'Medium'
                    UserImpact           = $ScriptData.UserImpact ?? 'Low'
                    Enabled              = $false
                    AlertOnFailure       = $false
                    ReturnType           = $ScriptData.ReturnType ?? 'JSON'
                    MarkdownTemplate     = $ScriptData.MarkdownTemplate ?? ''
                    ResultSchema         = $ScriptData.ResultSchema ?? ''
                    ResultMode           = $ScriptData.ResultMode ?? 'Auto'
                    CreatedBy            = 'GitHub Import'
                    CreatedDate          = (Get-Date).ToUniversalTime().ToString('o')
                }

                Add-CIPPAzDataTableEntity @ScriptTable -Entity $Entity -Force

                $Results = @{
                    resultText = "Custom test '$($ScriptData.ScriptName)' imported (disabled by default)"
                    state      = 'success'
                }
            } catch {
                $StatusCode = $FailCode ?? (Get-CippErrorStatusCode -ErrorRecord $_)
                $Results = @{
                    resultText = "Error importing custom test: $($_.Exception.Message)"
                    state      = 'error'
                }
            }
        }
        default {
            $StatusCode = [HttpStatusCode]::BadRequest
            $Results = @{
                resultText = "Action $Action not supported"
                state      = 'error'
            }
        }
    }

    if ($Results) {
        if ($Results.state -eq 'success') {
            Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Results.resultText -Sev 'Info'
        } elseif ($Results.state -eq 'error') {
            if ($StatusCode -eq [HttpStatusCode]::OK) { $StatusCode = [HttpStatusCode]::InternalServerError }
            Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Results.resultText -Sev 'Error'
        }
    }

    $Body = @{
        Results = @($Results)
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
