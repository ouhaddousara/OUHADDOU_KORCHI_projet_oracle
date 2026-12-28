-- Template for sql/_mots_de_passe.sql, which is NEVER versioned.
--
-- Copy this file to sql/_mots_de_passe.sql, replace the values, and keep that
-- copy out of the repository. Scripts 03 to 06 include it, so the test account
-- passwords exist only on the machine that runs them.
--
-- Password rules: at least 8 characters, with a letter, a digit and a special
-- character such as #, and different from the account name. PROFIL_APPLI
-- enforces them (ORA12C_VERIFY_FUNCTION) from 05_securite.sql on.
-- Avoid the characters @ / " ' and spaces: they break either the connect string
-- or the statement that sets the password.
SET DEFINE ON
-- Never echo a substituted line: a password must not reach the output.
SET VERIFY OFF

DEFINE mdp_operateur = "RemplaceMoi1#Op"
DEFINE mdp_reporting = "RemplaceMoi2#Rep"

-- Connect identifier used by the access tests to log in as the test accounts.
-- Docker container or VM, the listener answers locally on the database server.
DEFINE connexion_pdb = "localhost:1521/FREEPDB1"
