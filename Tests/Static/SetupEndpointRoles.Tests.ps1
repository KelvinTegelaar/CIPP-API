# The setup endpoints create and change CIPP's own app registrations and credentials, so each one asks for an
# application settings or super admin permission.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:SetupRoot = Join-Path $BackendRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Setup'
}

Describe 'Setup endpoint .ROLE' {
    It 'is a CIPP.AppSettings or CIPP.SuperAdmin permission on every endpoint' {
        $Files = @(Get-ChildItem -Path $script:SetupRoot -Filter 'Invoke-*.ps1' -File)
        $Files.Count | Should -BeGreaterThan 10

        $Offenders = foreach ($File in $Files) {
            $Role = if ((Get-Content -Path $File.FullName -Raw) -match '(?m)^\s*\.ROLE\s*\r?\n\s*(\S+)') { $Matches[1] }
            if ($Role -notmatch '^CIPP\.(AppSettings|SuperAdmin)\.(Read|ReadWrite)$') { "$($File.BaseName): '$Role'" }
        }
        $Offenders | Should -BeNullOrEmpty
    }
}
