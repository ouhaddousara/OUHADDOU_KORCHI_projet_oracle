# Copies the SQL folder into the container and runs one script as SYSDBA.
param(
    [string]$Script = "run_all.sql",
    [string]$Container = "oracle-free"
)

# Test account passwords: generated once per machine, never displayed, ignored by
# Git. Letters, digits and "#" only, so that SQL*Plus reads them in a connect string.
$passwordFile = Join-Path $PSScriptRoot "sql\_mots_de_passe.sql"
if (-not (Test-Path $passwordFile)) {
    $alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789"
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $text = Get-Content (Join-Path $PSScriptRoot "sql\_mots_de_passe.exemple.sql") -Raw
    foreach ($name in "mdp_operateur", "mdp_reporting") {
        $bytes = New-Object byte[] 18
        $rng.GetBytes($bytes)
        # The profile requires a letter, a digit and a special character.
        $password = "Pw" + -join ($bytes | ForEach-Object { $alphabet[$_ % $alphabet.Length] }) + "#7"
        $text = $text -replace "(?m)^(DEFINE $name\s*=\s*)`"[^`"]*`"", ('${1}"' + $password + '"')
    }
    [System.IO.File]::WriteAllText($passwordFile, $text)
    Write-Host "Created sql\_mots_de_passe.sql with random test passwords."
}

docker exec -u root $Container rm -rf /tmp/pfm
docker cp "$PSScriptRoot\sql" "${Container}:/tmp/pfm"
if ($LASTEXITCODE -ne 0) { throw "Copy failed. Is the container running?" }

docker exec -w /tmp/pfm $Container bash -c "echo exit | sqlplus -L -S / as sysdba @$Script"
if ($LASTEXITCODE -ne 0) { throw "$Script failed (exit code $LASTEXITCODE)." }
