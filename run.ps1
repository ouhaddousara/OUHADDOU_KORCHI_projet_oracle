# Copies the SQL folder into the container and runs one script as SYSDBA.
param(
    [string]$Script = "run_all.sql",
    [string]$Container = "oracle-free"
)

docker exec -u root $Container rm -rf /tmp/pfm
docker cp "$PSScriptRoot\sql" "${Container}:/tmp/pfm"
if ($LASTEXITCODE -ne 0) { throw "Copy failed. Is the container running?" }

docker exec -w /tmp/pfm $Container bash -c "echo exit | sqlplus -L -S / as sysdba @$Script"
if ($LASTEXITCODE -ne 0) { throw "$Script failed (exit code $LASTEXITCODE)." }
