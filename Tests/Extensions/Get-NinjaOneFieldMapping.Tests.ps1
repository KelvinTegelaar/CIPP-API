BeforeAll {
    . "$PSScriptRoot/../../Modules/CippExtensions/Public/NinjaOne/Get-NinjaOneFieldMapping.ps1"

    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    # No Get-AzDataTableEntity stub: a raw read of Extensionsconfig misses a split row, so it must fail here too.
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function Get-ExtensionMapping { param($Extension) }
    function Get-NinjaOneToken { param($configuration) @{ access_token = 'x' } }
}

Describe 'Get-NinjaOneFieldMapping' {
    BeforeEach {
        Mock Get-CIPPAzDataTableEntity { if ($TableName -eq 'Extensionsconfig') { [pscustomobject]@{ config = '{"NinjaOne":{"Instance":"eu.ninjarmm.com"}}' } } }
        Mock Invoke-WebRequest { throw "unexpected request to $Uri" }
        Mock Invoke-WebRequest -ParameterFilter { $Uri -like 'https://eu.ninjarmm.com/*scopes=organization*' } { [pscustomobject]@{ content = '[]' } }
    }

    It 'offers mapped write-only fields as options typed like the CIPP field they belong to' {
        Mock Invoke-WebRequest -ParameterFilter { $Uri -like 'https://eu.ninjarmm.com/*scopes=node*' } { [pscustomobject]@{ content = '[{"label":"Microsoft 365 Device Links","name":"microsoft365DeviceLinks","type":"WYSIWYG","apiPermission":"READ_WRITE"}]' } }
        Mock Get-ExtensionMapping {
            @([pscustomobject]@{ RowKey = 'LAPSPassword'; IntegrationId = 'cippLapsPassword'; IntegrationName = 'Windows LAPS Password' },
              [pscustomobject]@{ RowKey = 'BitLockerKeyIds'; IntegrationId = 'cippBitLockerKeyIds'; IntegrationName = 'BitLocker Key IDs' },
              [pscustomobject]@{ RowKey = 'DeviceLinks'; IntegrationId = 'microsoft365DeviceLinks'; IntegrationName = 'Microsoft 365 Device Links' })
        }

        $Result = Get-NinjaOneFieldMapping -CIPPMapping @{}

        ($Result.IntegrationFields | Where-Object value -EQ 'cippLapsPassword').type | Should -Be 'TEXT_ENCRYPTED'
        ($Result.IntegrationFields | Where-Object value -EQ 'cippBitLockerKeyIds').type | Should -Be 'TEXT_MULTILINE'
        @($Result.IntegrationFields | Where-Object value -EQ 'microsoft365DeviceLinks').Count | Should -Be 1
    }

    # Mapped fields are re-added even when the NinjaOne listing fails, so only an unmapped field proves the listing ran.
    It 'lists unmapped NinjaOne fields from the instance in the Extensionsconfig row' {
        Mock Invoke-WebRequest -ParameterFilter { $Uri -like 'https://eu.ninjarmm.com/*scopes=node*' } { [pscustomobject]@{ content = '[{"label":"Intune Non-Compliant Settings","name":"intuneNoncompliantSettings","type":"TEXT_MULTILINE","apiPermission":"READ_WRITE"}]' } }
        Mock Get-ExtensionMapping { }

        $Result = Get-NinjaOneFieldMapping -CIPPMapping @{}

        $Field = $Result.IntegrationFields | Where-Object value -EQ 'intuneNoncompliantSettings'
        $Field.type | Should -Be 'TEXT_MULTILINE'
        $Field.FieldType | Should -Be 'Device'
        Should -Invoke Invoke-WebRequest -Times 2 -Exactly -ParameterFilter { $Uri -like 'https://eu.ninjarmm.com/*' }
    }
}
