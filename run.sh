#!/usr/bin/env bash
# Runs one script as SYSDBA from inside the database server (VirtualBox VM).
set -euo pipefail

export ORACLE_SID="${ORACLE_SID:-FREE}"
cd "$(dirname "$0")/sql"

# Test account passwords: generated once per machine, never displayed, ignored by
# Git. Letters, digits and "#" only, so that SQL*Plus reads them in a connect string.
# The profile requires a letter, a digit and a special character.
if [ ! -f _mots_de_passe.sql ]; then
    new_password() {
        printf 'Pw%s#7' "$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-18)"
    }
    (
        umask 077
        sed -e "s|^\(DEFINE mdp_operateur *= *\)\"[^\"]*\"|\1\"$(new_password)\"|" \
            -e "s|^\(DEFINE mdp_reporting *= *\)\"[^\"]*\"|\1\"$(new_password)\"|" \
            _mots_de_passe.exemple.sql > _mots_de_passe.sql
    )
    echo "Created sql/_mots_de_passe.sql with random test passwords."
fi

echo exit | sqlplus -L -S / as sysdba @"${1:-run_all.sql}"
