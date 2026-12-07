#!/usr/bin/env bash
# Uso: create-project-db.sh <arquivo-env> <PREFIXO>
# Lê <PREFIXO>_DB, <PREFIXO>_MARIADB_LOGIN e <PREFIXO>_MARIADB_PW do arquivo,
# cria o banco e o usuário no hermes-mariadb e testa o login pelo hermes-agent.
# Pode ser executado de novo: sincroniza a senha e mantém os dados.
set -euo pipefail

env_file=${1:?informe o arquivo .env}
prefix=${2:?informe o prefixo, ex.: PROJETO}

# Lê o valor sem executar o arquivo como shell
get() {
    { grep -E "^(export )?${prefix}_$1=" "$env_file" || true; } | tail -n 1 | cut -d= -f2-
}

db=$(get DB)
user=$(get MARIADB_LOGIN)
pw=$(get MARIADB_PW)

[[ $db =~ ^[a-z0-9_]{1,64}$ ]]   || { echo "nome de banco inválido: '$db'" >&2; exit 1; }
[[ $user =~ ^[a-z0-9_]{1,80}$ ]] || { echo "login inválido: '$user'" >&2; exit 1; }
[[ $pw =~ ^[A-Za-z0-9]{16,}$ ]]  || { echo "senha deve ter 16+ caracteres alfanuméricos" >&2; exit 1; }

# A senha do root vem do ambiente do próprio container (env_file do compose)
podman exec -i hermes-mariadb \
    sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot' <<SQL
CREATE DATABASE IF NOT EXISTS \`$db\` CHARACTER SET utf8mb4;
CREATE USER IF NOT EXISTS '$user'@'%' IDENTIFIED BY '$pw';
ALTER USER '$user'@'%' IDENTIFIED BY '$pw';
GRANT ALL PRIVILEGES ON \`$db\`.* TO '$user'@'%';
SQL

# Testa o login como o novo usuário, a partir do container do Hermes.
# A senha é repassada pelo ambiente (-e MYSQL_PWD sem valor), fora da
# linha de comando; --no-defaults ignora o .my.cnf do usuário hermes.
MYSQL_PWD=$pw podman exec -e MYSQL_PWD hermes-agent \
    mariadb --no-defaults -h mariadb -u "$user" "$db" \
    -e "SELECT CURRENT_USER() AS usuario, DATABASE() AS banco;"

echo "OK: banco '$db' e usuário '$user' prontos."
