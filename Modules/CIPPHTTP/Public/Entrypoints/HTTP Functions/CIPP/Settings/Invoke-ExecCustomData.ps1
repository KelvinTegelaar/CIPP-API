function Invoke-ExecCustomData {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.AppSettings.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $Action = $Request.Query.Action ?? $Request.Body.Action
    $StatusCode = $null
    $CustomDataTable = Get-CippTable -TableName 'CustomData'
    $CustomDataMappingsTable = Get-CippTable -TableName 'CustomDataMappings'

    Write-Information "Executing action '$Action'"

    # AnyTenant: mapping writes re-register per-tenant sync tasks estate-wide, and schema and
    # directory extension writes change the partner tenant, so anything but a read requires
    # an unrestricted tenant scope
    if ($Action -notin @('ListSchemaExtensions', 'ListDirectoryExtensions', 'ListAvailableAttributes', 'ListMappings', 'GetMapping')) {
        $AllowedTenants = Test-CIPPAccess -Request $Request -TenantList
        if ($AllowedTenants -notcontains 'AllTenants') {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::Forbidden
                    Body       = @{ Results = @(@{ state = 'error'; resultText = 'Editing custom data requires unrestricted tenant access' }) }
                })
        }
    }

    switch ($Action) {
        'ListSchemaExtensions' {
            try {
                $SchemaExtensions = Get-CIPPAzDataTableEntity @CustomDataTable -Filter "PartitionKey eq 'SchemaExtension'" | Select-Object -ExpandProperty JSON | ConvertFrom-Json
                if (!$SchemaExtensions -or $SchemaExtensions.id -notmatch '_') {
                    $SchemaExtensions = Get-CIPPSchemaExtensions | Sort-Object id
                }
                $Body = @{
                    Results = @($SchemaExtensions)
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = "Failed to retrieve schema extensions: $($_.Exception.Message)"
                        }
                    )
                }
            }
        }
        'AddSchemaExtension' {
            try {
                $SchemaExtension = $Request.Body.schemaExtension
                if (!$SchemaExtension) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'SchemaExtension data is missing in the request body.'
                }

                $Entity = @{
                    PartitionKey = 'SchemaExtension'
                    RowKey       = $SchemaExtension.id
                    JSON         = [string]($SchemaExtension | ConvertTo-Json -Depth 5 -Compress)
                }

                Add-CIPPAzDataTableEntity @CustomDataTable -Entity $Entity -Force
                $SchemaExtensions = Get-CIPPSchemaExtensions | Where-Object { $_.id -eq $SchemaExtension.id }

                $Result = "Schema extension '$($SchemaExtension.id)' added successfully."
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
                $Body = @{
                    Results = @{
                        state      = 'success'
                        resultText = $Result
                    }
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Result = "Failed to add schema extension: $($_.Exception.Message)"
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error'
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = $Result
                        }
                    )
                }
            }
        }
        'DeleteSchema' {
            try {
                $SchemaId = $Request.Body.id
                if (!$SchemaId) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Schema ID is missing in the request body.'
                }
                if ($SchemaId -notmatch '^[\w-]+\z') {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Schema ID can only contain letters, numbers, underscores and hyphens.'
                }

                # Retrieve the schema extension entity
                $SchemaEntity = Get-CIPPAzDataTableEntity @CustomDataTable -Filter "PartitionKey eq 'SchemaExtension'" | Where-Object { ($_.JSON | ConvertFrom-Json).id -ceq $SchemaId }
                if (!$SchemaEntity) {
                    $StatusCode = [HttpStatusCode]::NotFound
                    throw "Schema extension with ID '$SchemaId' not found."
                }

                # Ensure the schema is in 'InDevelopment' state before deletion
                $SchemaDefinition = $SchemaEntity.JSON | ConvertFrom-Json
                if ($SchemaDefinition.status -ne 'InDevelopment') {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw "Schema extension '$SchemaId' cannot be deleted because it is not in 'InDevelopment' state."
                }

                try {
                    $null = New-GraphPOSTRequest -Type DELETE -Uri "https://graph.microsoft.com/v1.0/schemaExtensions/$SchemaId" -AsApp $true -NoAuthCheck $true -tenantid $env:TenantID -Verbose
                } catch {
                    $GraphErrorCode = try { ([string]$_.Exception.Data['RawErrorBody'] | ConvertFrom-Json -ErrorAction Stop).error.code } catch { $null }
                    if ($GraphErrorCode -notin 'Request_ResourceNotFound', 'ResourceNotFound') { throw }
                    Write-Warning "Schema extension '$SchemaId' not found in Microsoft Graph."
                }


                # Delete the schema extension entity
                Remove-CIPPAzDataTableEntity @CustomDataTable -Entity $SchemaEntity

                $Result = "Schema extension '$SchemaId' deleted successfully."
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
                $Body = @{
                    Results = @{
                        state      = 'success'
                        resultText = $Result
                    }
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Result = "Failed to delete schema extension: $($_.Exception.Message)"
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error'
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = $Result
                        }
                    )
                }
            }
        }
        'AddSchemaProperty' {
            try {
                $SchemaId = $Request.Body.id
                $Name = $Request.Body.name
                $Type = $Request.Body.type
                $NewProperty = @{
                    name = $Name
                    type = $Type
                }
                if (!$SchemaId) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Schema ID is missing in the request body.'
                }
                if (!$Name -or !$Type) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Property data is missing or incomplete in the request body.'
                }

                # Retrieve the schema extension entity
                $SchemaEntity = Get-CIPPAzDataTableEntity @CustomDataTable -Filter "PartitionKey eq 'SchemaExtension'" | Where-Object { $SchemaId -match $_.RowKey }
                if (!$SchemaEntity) {
                    $StatusCode = [HttpStatusCode]::NotFound
                    throw "Schema extension with ID '$SchemaId' not found."
                }

                # Parse the schema definition
                $SchemaDefinition = $SchemaEntity.JSON | ConvertFrom-Json

                if ($SchemaDefinition.status -eq 'Deprecated') {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw "Properties cannot be added to schema extension '$SchemaId' because it is in the 'Deprecated' state."
                }

                # Check if the property already exists
                if ($SchemaDefinition.properties | Where-Object { $_.name -eq $NewProperty.name }) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw "Property with name '$($NewProperty.name)' already exists in schema extension '$SchemaId'."
                }

                # Add the new property
                $Properties = [System.Collections.Generic.List[object]]::new()
                foreach ($Property in $SchemaDefinition.properties) {
                    $Properties.Add($Property)
                }
                $Properties.Add($NewProperty)
                $SchemaDefinition.properties = $Properties

                # Update the schema extension entity
                $SchemaEntity.JSON = [string]($SchemaDefinition | ConvertTo-Json -Depth 5 -Compress)
                Add-CIPPAzDataTableEntity @CustomDataTable -Entity $SchemaEntity -Force
                try { $null = Get-CIPPSchemaExtensions } catch {}

                $Result = "Property '$($NewProperty.name)' added to schema extension '$SchemaId' successfully."
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
                $Body = @{
                    Results = @{
                        state      = 'success'
                        resultText = $Result
                    }
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Result = "Failed to add property to schema extension: $($_.Exception.Message)"
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error'
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = $Result
                        }
                    )
                }
            }
        }
        'ChangeSchemaState' {
            try {
                $SchemaId = $Request.Body.id
                $NewStatus = $Request.Body.status
                if (!$SchemaId) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Schema ID is missing in the request body.'
                }
                if (!$NewStatus) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'New status is missing in the request body.'
                }

                # Retrieve the schema extension entity
                $SchemaEntity = Get-CIPPAzDataTableEntity @CustomDataTable -Filter "PartitionKey eq 'SchemaExtension'" | Where-Object { $SchemaId -match $_.RowKey }
                if (!$SchemaEntity) {
                    $StatusCode = [HttpStatusCode]::NotFound
                    throw "Schema extension with ID '$SchemaId' not found."
                }

                # Parse the schema definition
                $SchemaDefinition = $SchemaEntity.JSON | ConvertFrom-Json

                # Check if the status is already the same
                if ($SchemaDefinition.status -eq $NewStatus) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw "Schema extension '$SchemaId' is already in the '$NewStatus' state."
                }

                # Update the status
                $SchemaDefinition.status = $NewStatus

                # Update the schema extension entity
                $SchemaEntity.JSON = [string]($SchemaDefinition | ConvertTo-Json -Depth 5 -Compress)
                Add-CIPPAzDataTableEntity @CustomDataTable -Entity $SchemaEntity -Force
                $null = Get-CIPPSchemaExtensions

                $Result = "Schema extension '$SchemaId' status changed to '$NewStatus' successfully."
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
                $Body = @{
                    Results = @{
                        state      = 'success'
                        resultText = $Result
                    }
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Result = "Failed to change schema extension status: $($_.Exception.Message)"
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error'
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = $Result
                        }
                    )
                }
            }
        }
        'ListDirectoryExtensions' {
            try {
                $Uri = "https://graph.microsoft.com/beta/applications(appId='$($env:ApplicationID)')/extensionProperties"
                $DirectoryExtensions = New-GraphGetRequest -uri $Uri -AsApp $true -NoAuthCheck $true -tenantid $env:TenantID
                $Existing = Get-CIPPAzDataTableEntity @CustomDataTable -Filter "PartitionKey eq 'DirectoryExtension'"

                foreach ($DirectoryExtension in $DirectoryExtensions) {
                    if ($Existing -match $DirectoryExtension.name) {
                        continue
                    }
                    $Entity = @{
                        PartitionKey = 'DirectoryExtension'
                        RowKey       = $DirectoryExtension.name
                        JSON         = [string](ConvertTo-Json $DirectoryExtension -Compress -Depth 5)
                    }
                    Add-CIPPAzDataTableEntity @CustomDataTable -Entity $Entity -Force
                }

                $Body = @{
                    Results = @($DirectoryExtensions)
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = "Failed to retrieve directory extensions: $($_.Exception.Message)"
                        }
                    )
                }
            }
        }
        'AddDirectoryExtension' {
            try {
                $ExtensionName = $Request.Body.name
                $DataType = $Request.Body.dataType
                $TargetObjects = $Request.Body.targetObjects
                $IsMultiValued = $Request.Body.isMultiValued -eq $true

                if (!$ExtensionName -or !$DataType -or !$TargetObjects) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Extension name, data type, and target objects are required.'
                }

                $AppId = $env:ApplicationID # Replace with your application ID
                $Uri = "https://graph.microsoft.com/beta/applications(appId='$AppId')/extensionProperties"

                $BodyContent = @{
                    name          = $ExtensionName
                    dataType      = $DataType
                    targetObjects = $TargetObjects
                    isMultiValued = $IsMultiValued
                } | ConvertTo-Json -Depth 5 -Compress

                $Response = New-GraphPOSTRequest -Uri $Uri -Body $BodyContent -AsApp $true -NoAuthCheck $true -tenantid $env:TenantID

                # store the extension in the custom data table
                $Entity = @{
                    PartitionKey = 'DirectoryExtension'
                    RowKey       = $Response.name
                    JSON         = [string](ConvertTo-Json $Response -Compress -Depth 5)
                }
                Add-CIPPAzDataTableEntity @CustomDataTable -Entity $Entity -Force

                $Result = "Directory extension '$ExtensionName' added successfully."
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
                $Body = @{
                    Results = @{
                        state      = 'success'
                        resultText = $Result
                        extension  = $Response
                    }
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Result = "Failed to add directory extension: $($_.Exception.Message)"
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error'
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = $Result
                        }
                    )
                }
            }
        }
        'DeleteDirectoryExtension' {
            try {
                $ExtensionName = $Request.Body.name
                $ExtensionId = [guid]::Empty
                if (!$ExtensionName) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Extension name is missing in the request body.'
                }
                if (-not [guid]::TryParse([string]$Request.Body.id, [ref]$ExtensionId)) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Extension ID is missing or is not a valid object ID.'
                }
                $AppId = $env:ApplicationID # Replace with your application ID
                $Uri = "https://graph.microsoft.com/beta/applications(appId='$AppId')/extensionProperties/$ExtensionId"

                # Delete the directory extension from Microsoft Graph
                $null = New-GraphPOSTRequest -Type DELETE -Uri $Uri -AsApp $true -NoAuthCheck $true -tenantid $env:TenantID
                try {
                    $CustomDataTable = Get-CippTable -TableName 'CustomData'
                    $ExtensionEntity = Get-CIPPAzDataTableEntity @CustomDataTable -Filter "PartitionKey eq 'DirectoryExtension' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $ExtensionName)'"
                    # Remove the extension from the custom data table
                    if ($ExtensionEntity) {
                        Remove-CIPPAzDataTableEntity @CustomDataTable -Entity $ExtensionEntity
                    }
                } catch {
                    Write-Warning "Failed to delete directory extension from custom data table: $($_.Exception.Message)"
                }

                $Result = "Directory extension '$ExtensionName' deleted successfully."
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
                $Body = @{
                    Results = @{
                        state      = 'success'
                        resultText = $Result
                    }
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Result = "Failed to delete directory extension: $($_.Exception.Message)"
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error'
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = $Result
                        }
                    )
                }
            }
        }
        'ListAvailableAttributes' {
            $TargetObject = $Request.Query.targetObject ?? 'All'
            $AvailableAttributes = Get-CippCustomDataAttributes -TargetObject $TargetObject
            $Body = @{
                Results = @($AvailableAttributes)
            }
        }
        'ListMappings' {
            try {
                # AnyTenant: restricted callers only see mappings for tenants in scope
                $AllowedTenants = Test-CIPPAccess -Request $Request -TenantList
                $Restricted = $AllowedTenants -notcontains 'AllTenants'
                if ($Restricted) {
                    $AllowedIdentifiers = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    foreach ($Tenant in (Get-Tenants -IncludeErrors)) {
                        foreach ($Value in @($Tenant.customerId, $Tenant.defaultDomainName)) {
                            if ($Value) { [void]$AllowedIdentifiers.Add([string]$Value) }
                        }
                    }
                }
                $Mappings = Get-CIPPAzDataTableEntity @CustomDataMappingsTable | ForEach-Object {
                    $Mapping = $_.JSON | ConvertFrom-Json -AsHashtable
                    if ($Restricted -and -not (@($Mapping.tenantFilter.value) | Where-Object { $_ -and $AllowedIdentifiers.Contains([string]$_) })) {
                        return
                    }

                    Write-Information ($Mapping | ConvertTo-Json -Depth 5)
                    [PSCustomObject]@{
                        id                  = $_.RowKey
                        tenant              = $Mapping.tenantFilter.label
                        dataset             = $Mapping.extensionSyncDataset.label ?? 'N/A'
                        sourceType          = $Mapping.sourceType.label
                        directoryObject     = $Mapping.directoryObjectType.label
                        syncProperty        = $Mapping.extensionSyncProperty.label ?? ($Mapping.extensionSyncDataset ? @($Mapping.extensionSyncDataset.addedFields.select -split ',') : 'N/A')
                        customDataAttribute = $Mapping.customDataAttribute.label
                    }
                }
                $Body = @{
                    Results = @($Mappings)
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = "Failed to retrieve mappings: $($_.Exception.Message)"
                        }
                    )
                }
            }
        }
        'AddEditMapping' {
            try {
                $Mapping = $Request.Body.Mapping
                if (!$Mapping) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Mapping data is missing in the request body.'
                }
                $MappingId = $Request.Body.id ?? [Guid]::NewGuid().ToString()
                $Entity = @{
                    PartitionKey = 'Mapping'
                    RowKey       = [string]$MappingId
                    JSON         = [string]($Mapping | ConvertTo-Json -Depth 5 -Compress)
                }

                Add-CIPPAzDataTableEntity @CustomDataMappingsTable -Entity $Entity -Force
                Register-CIPPExtensionScheduledTasks

                $Result = 'Mapping saved successfully.'
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
                $Body = @{
                    Results = @{
                        state      = 'success'
                        resultText = $Result
                    }
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Result = "Failed to add mapping: $($_.Exception.Message)"
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error'
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = $Result
                        }
                    )
                }
            }
        }
        'DeleteMapping' {
            try {
                $MappingId = $Request.Body.id
                if (!$MappingId) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Mapping ID is missing in the request body.'
                }

                # Retrieve the mapping entity
                $MappingEntity = Get-CIPPAzDataTableEntity @CustomDataMappingsTable -Filter "PartitionKey eq 'Mapping' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $MappingId)'"
                if (!$MappingEntity) {
                    $StatusCode = [HttpStatusCode]::NotFound
                    throw "Mapping with ID '$MappingId' not found."
                }

                # Delete the mapping entity
                Remove-CIPPAzDataTableEntity @CustomDataMappingsTable -Entity $MappingEntity
                Register-CIPPExtensionScheduledTasks
                $Result = 'Mapping deleted successfully.'
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
                $Body = @{
                    Results = @{
                        state      = 'success'
                        resultText = $Result
                    }
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Result = "Failed to delete mapping: $($_.Exception.Message)"
                Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error'
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = $Result
                        }
                    )
                }
            }
        }
        'GetMapping' {
            try {
                $MappingId = $Request.Query.id
                if (!$MappingId) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    throw 'Mapping ID is missing in the request query.'
                }

                # Retrieve the mapping entity
                $MappingEntity = Get-CIPPAzDataTableEntity @CustomDataMappingsTable -Filter "PartitionKey eq 'Mapping' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $MappingId)'"
                if (!$MappingEntity) {
                    $StatusCode = [HttpStatusCode]::NotFound
                    throw "Mapping with ID '$MappingId' not found."
                }

                $Mapping = $MappingEntity.JSON | ConvertFrom-Json
                try {
                    Assert-CippTenantAccess -Request $Request -TenantFilter $Mapping.tenantFilter
                } catch {
                    $StatusCode = [HttpStatusCode]::Forbidden
                    throw
                }
                $Body = @{
                    Results = $Mapping
                }
            } catch {
                $StatusCode ??= [HttpStatusCode]::InternalServerError
                $Body = @{
                    Results = @(
                        @{
                            state      = 'error'
                            resultText = "Failed to retrieve mapping: $($_.Exception.Message)"
                        }
                    )
                }
            }
        }

        default {
            $StatusCode = [HttpStatusCode]::BadRequest
            $Body = @{
                Results = @(
                    @{
                        state      = 'error'
                        resultText = 'Invalid action specified.'
                    }
                )
            }
        }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode ?? [HttpStatusCode]::OK
            Body       = $Body
        })
}
