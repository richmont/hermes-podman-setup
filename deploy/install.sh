#!/usr/bin/env bash
# Instala o recurso Hermes (container + MariaDB) num host com Podman.
#
# Uso: sudo ./install.sh [--import dump.sql[.zst]]
#
# Idempotente: não sobrescreve /etc/hermes/hermes-mariadb.conf nem os dados em
# /home/hermes/mariadb. Requer: podman, podman-compose, systemd, openssl.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HERMES_USER=${HERMES_USER:-hermes}
HERMES_HOME=${HERMES_HOME:-/home/hermes}
ETC=${HERMES_ETC:-/etc/hermes}
IMAGE=${HERMES_IMAGE:-localhost/hermes-opencode:2}

die() { echo "erro: $*" >&2; exit 1; }
log() { echo "==> $*"; }

[[ $EUID -eq 0 ]] || die "rode como root"
command -v podman >/dev/null || die "podman não encontrado"
COMPOSE_BIN=$(command -v podman-compose) || die "podman-compose não encontrado"
command -v openssl >/dev/null || die "openssl não encontrado"

IMPORT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --import) IMPORT=${2:?informe o arquivo}; shift 2 ;;
        -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
        *) die "argumento desconhecido: $1" ;;
    esac
done

[[ -n "$IMPORT" ]] && [[ -f "$IMPORT" ]] || [[ -z "$IMPORT" ]] \
    || die "arquivo não encontrado: $IMPORT"

log "usuário $HERMES_USER"
if ! getent group "$HERMES_USER" >/dev/null 2>&1; then
    groupadd "$HERMES_USER"
fi
if ! id "$HERMES_USER" >/dev/null 2>&1; then
    useradd -m -g "$HERMES_USER" -d "$HERMES_HOME" -s /bin/bash "$HERMES_USER"
fi
HERMES_UID=$(id -u "$HERMES_USER")
loginctl enable-linger "$HERMES_USER" 2>/dev/null || true

log "diretórios"
install -d -m 750 "$ETC"
install -d -o "$HERMES_USER" -g "$HERMES_USER" -m 750 \
    "$HERMES_HOME" "$HERMES_HOME/data" "$HERMES_HOME/workspace" "$HERMES_HOME/mariadb"

log "arquivos de configuração em $ETC"
install -m 644 "$HERE/Containerfile" "$ETC/Containerfile"
install -m 644 "$HERE/compose.yaml" "$ETC/compose.yaml"
install -m 755 "$HERE/create-project-db.sh" "$ETC/create-project-db.sh"

if [[ ! -f "$ETC/hermes-mariadb.conf" ]]; then
    (umask 077
     printf 'MARIADB_ROOT_PASSWORD=%s\nMARIADB_DATABASE=hermes\nMARIADB_USER=hermes\nMARIADB_PASSWORD=%s\n' \
         "$(openssl rand -hex 24)" "$(openssl rand -hex 24)" \
         > "$ETC/hermes-mariadb.conf")
    log "senhas do banco geradas"
fi
chown "$HERMES_USER:$HERMES_USER" "$ETC/hermes-mariadb.conf"
chmod 600 "$ETC/hermes-mariadb.conf"

[[ -f "$ETC/compose.env" ]] || install -m 644 "$HERE/compose.env.example" "$ETC/compose.env"

sed -e "s|@USER@|$HERMES_USER|g" \
    -e "s|@HOME@|$HERMES_HOME|g" \
    -e "s|@UID@|$HERMES_UID|g" \
    -e "s|@COMPOSE@|$COMPOSE_BIN|g" \
    "$HERE/hermes-compose.service.in" > /etc/systemd/system/hermes-compose.service

if [[ ! -f "$HERMES_HOME/data/.my.cnf" ]]; then
    app_pw=$(grep -E '^MARIADB_PASSWORD=' "$ETC/hermes-mariadb.conf" | cut -d= -f2-)
    (umask 077
     cat > "$HERMES_HOME/data/.my.cnf" <<EOF
[client]
host=mariadb
port=3306
user=hermes
password="$app_pw"

[mysql]
database=hermes
EOF
    )
    chown "$HERMES_USER:$HERMES_USER" "$HERMES_HOME/data/.my.cnf"
    log ".my.cnf criado"
fi

log "build da imagem $IMAGE"
sudo -u "$HERMES_USER" podman build -t "$IMAGE" -f "$ETC/Containerfile" "$ETC"

log "serviço systemd"
systemctl daemon-reload
systemctl enable hermes-compose
systemctl restart hermes-compose

log "aguardando o MariaDB"
ok=0
for _ in $(seq 1 60); do
    if sudo -u "$HERMES_USER" podman exec hermes-mariadb \
            healthcheck.sh --connect --innodb_initialized >/dev/null 2>&1; then
        echo "    ok"
        ok=1
        break
    fi
    sleep 2
done
[[ $ok -eq 1 ]] || die "MariaDB não ficou saudável; veja: journalctl -u hermes-compose"

if [[ -n "$IMPORT" ]]; then
    log "importando $IMPORT"
    case "$IMPORT" in
        *.zst) command -v zstd >/dev/null || die "zstd não encontrado para ler $IMPORT"
               zstd -dc "$IMPORT" ;;
        *) cat "$IMPORT" ;;
    esac | sudo -u "$HERMES_USER" podman exec -i hermes-mariadb \
        sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot'
fi

cat <<EOF

Hermes instalado.
- Configuração: $ETC (compose.yaml, Containerfile, hermes-mariadb.conf, compose.env)
- Dados:        $HERMES_HOME/data
- Banco:        $HERMES_HOME/mariadb

Próximos passos:
1. Coloque $HERMES_HOME/data/.env (chaves de provider) e, se tiver,
   $HERMES_HOME/data/config.yaml. Sem eles: podman exec -it hermes-agent hermes setup
2. Projetos: copie para $HERMES_HOME/workspace (ou data) e crie o banco com
   $ETC/create-project-db.sh.
3. Dashboard (se habilitado): http://127.0.0.1:\${HERMES_DASHBOARD_PORT:-9119}
EOF
