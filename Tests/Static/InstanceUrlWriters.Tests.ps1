# Background work builds its links from Config/InstanceProperties/CIPPURL, so only Get-CIPPHostname (which
# resolves the address) and Update-CIPPInstanceHostname (which reconciles it at start-up) store it.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:Writers = @(foreach ($File in (Get-ChildItem -Path (Join-Path $BackendRoot 'Modules') -Filter '*.ps1' -File -Recurse)) {
            if ([System.IO.File]::ReadAllText($File.FullName) -match '(?i)RowKey[''"]?\s*=\s*[''"]CIPPURL[''"]') { $File.BaseName }
        })
}

Describe 'Stored instance address' {
    It 'is written only by Get-CIPPHostname and Update-CIPPInstanceHostname' {
        $script:Writers | Sort-Object | Should -Be @('Get-CIPPHostname', 'Update-CIPPInstanceHostname')
    }
}
