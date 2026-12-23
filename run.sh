#!/usr/bin/env bash
# Runs one script as SYSDBA from inside the database server (VirtualBox VM).
set -euo pipefail

export ORACLE_SID="${ORACLE_SID:-FREE}"
cd "$(dirname "$0")/sql"
echo exit | sqlplus -L -S / as sysdba @"${1:-run_all.sql}"
