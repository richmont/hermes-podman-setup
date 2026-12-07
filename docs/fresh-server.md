# Servidor novo (Debian 13)

Roteiro para reconstruir o VPS do zero **mantendo o Apache** e **removendo
Cloudflare Tunnel e Prosody**. A camada de agente fica em aberto: Hermes
(`deploy/`) ou T3 Code — os projetos e o banco não dependem dela.

Ordem: preservar o que sai → base → Apache → banco/projetos → agente → backup.

## 1. Antes de formatar

O dump original continha apenas `/home/hermes`; tudo em `/etc` precisa ser
exportado agora ou reconstruído depois.

- [ ] kit atualizado e fora do VPS
      (`hermes-kit.tar.zst` + sha256 conferido).
- [ ] Apache: `sudo tar -C /etc -czf /root/apache-etc.tgz apache2`,
      `sudo tar -C /var -czf /root/www.tgz www` e, se houver TLS local,
      `sudo tar -C /etc -czf /root/letsencrypt.tgz letsencrypt`.
- [ ] Configs de SSH/crontab que você personalizou (`/etc/ssh/sshd_config`,
      `crontab -l`, `/etc/cron.*`).
- [ ] Chaves SSH e DNS do domínio (se o IP mudar, atualize os registros A).
- [ ] Confirmar o dump: `zstd -dc peraimotora.sql.zst | tail -3` (termina com
      `-- Dump completed`).

Descarte consciente (não precisa salvar): `cloudflared`, `prosody`, o IP
fantasma `10.90.0.1/32` em `lo`, regras de `ufw` para 5222/5269 e o serviço
`private-route-ip`.

## 2. Base

```bash
# hostname, fuso do sistema (UTC; o Hermes tem fuso próprio)
hostnamectl set-hostname <host>
timedatectl set-timezone UTC

# usuário administrativo com chave
adduser <admin>
usermod -aG sudo <admin>
# copie a chave e teste o login antes de endurecer o SSH

# SSH: só chave
# /etc/ssh/sshd_config.d/10-hardening.conf
#   PasswordAuthentication no
#   PermitRootLogin no
systemctl reload ssh

# firewall: SSH + Apache
ufw default deny incoming
ufw default allow outgoing
ufw allow OpenSSH
ufw allow 80/tcp
ufw allow 443/tcp
ufw enable

apt install -y fail2ban unattended-upgrades
dpkg-reconfigure -plow unattended-upgrades
```

## 3. Apache (mantido)

```bash
apt install -y apache2
a2enmod ssl headers rewrite proxy proxy_http
apache2ctl configtest && systemctl restart apache2
```

- Restaure `/etc/apache2` e `/var/www` do backup, ou recrie os vhosts.
- TLS: `certbot --apache` (Let's Encrypt) direto no servidor; **não** use
  Cloudflare Tunnel. Se o DNS estiver na Cloudflare, deixe o registro em
  “DNS only” (nuvem cinza) para o desafio HTTP funcionar.
- O Apache fica com 80/443. O Hermes/T3 **não** publica nessas portas: use
  loopback + `ProxyPass` ou túnel SSH.

## 4. Podman e banco

```bash
apt install -y podman podman-compose
# usuário dedicado para containers (o deploy do Hermes usa "hermes")
adduser --disabled-password --gecos '' hermes
loginctl enable-linger hermes
sudo -u hermes mkdir -p /home/hermes/{data,workspace,mariadb}
```

Para os projetos, o banco pode subir sozinho (o nome `hermes-mariadb` é mantido
por compatibilidade com `create-project-db.sh`):

```yaml
# /etc/projects/compose.yaml
services:
  mariadb:
    image: docker.io/library/mariadb:11.8
    container_name: hermes-mariadb
    env_file: [/etc/projects/mariadb.conf]
    volumes: [/home/hermes/mariadb:/var/lib/mysql]
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 10s
      timeout: 5s
      retries: 5
    restart: unless-stopped
    stop_grace_period: 60s
```

```bash
# senhas (uma vez, com o diretório mariadb vazio)
sudo install -m 600 /dev/null /etc/projects/mariadb.conf
sudo tee /etc/projects/mariadb.conf >/dev/null <<'EOF'
MARIADB_ROOT_PASSWORD=<senha-root>
MARIADB_DATABASE=hermes
MARIADB_USER=hermes
MARIADB_PASSWORD=<senha-hermes>
EOF
sudo -u hermes podman-compose --in-pod=false -f /etc/projects/compose.yaml up -d
```

### Restaurar projetos e dados

```bash
sudo rsync -a hermes-kit/home/hermes/data/PeraiMotora /home/hermes/data/
sudo rsync -a hermes-kit/home/hermes/data/TesteSDB_Projeto /home/hermes/data/
sudo chown -R hermes:hermes /home/hermes

zstd -dc hermes-kit/mariadb/peraimotora.sql.zst | \
  sudo -u hermes podman exec -i hermes-mariadb \
    sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot'

sudo cp hermes-kit/mariadb/recreate-peraimotora-user.sh /etc/projects/
sudo -u hermes /etc/projects/recreate-peraimotora-user.sh
```

### PeraiMotora sem Hermes

Os três jobs que o Hermes agendava (coleta a cada 5 min, catálogo 04:30,
relatório 06:00) viram timers. Os scripts usam `ROOT = /opt/data/PeraiMotora`;
o caminho mais simples é manter o contrato com um symlink:

```bash
sudo mkdir -p /opt/data
sudo ln -sfn /home/hermes/data/PeraiMotora /opt/data/PeraiMotora
```

```ini
# /etc/systemd/system/peraimotora-collector.service
[Unit]
Description=PeraiMotora — coleta
[Service]
Type=oneshot
User=hermes
Environment=HOME=/opt/data
WorkingDirectory=/opt/data/PeraiMotora
ExecStart=/usr/bin/python3 /home/hermes/data/scripts/peraimotora-collector.py
```

```ini
# /etc/systemd/system/peraimotora-collector.timer
[Unit]
Description=Coleta PeraiMotora a cada 5 min
[Timer]
OnCalendar=*:0/5
Persistent=true
[Install]
WantedBy=timers.target
```

Repita o padrão para catálogo (`OnCalendar=*-*-* 04:30`) e relatório
(`OnCalendar=*-*-* 06:00`), usando os scripts `peraimotora-catalogo.py` e
`peraimotora-report.py`. Habilite com
`systemctl enable --now peraimotora-*.timer`.

> Confira as credenciais que cada script espera (`.env` do projeto) e rode uma
> vez à mão antes de habilitar os timers.

## 5. Camada de agente (escolher uma)

**Hermes** — `sudo ./deploy/install.sh` do repo `hermes-podman-setup` (ou
`--import` do dump). Publica o dashboard só em `127.0.0.1:9119`; acesso por
`ssh -L 9119:127.0.0.1:9119`. Depois copie `data/.env` e `config.yaml` do kit.

**T3 Code** — instale conforme a documentação oficial; mantenha em loopback e
exponha, se precisar, via `ProxyPass` no Apache com autenticação, nunca direto
na 80/443 sem TLS/auth.

## 6. Remoções explícitas

```bash
systemctl disable --now cloudflared 2>/dev/null; apt purge -y cloudflared
apt purge -y prosody
ip addr del 10.90.0.1/32 dev lo 2>/dev/null || true
systemctl disable --now private-route-ip 2>/dev/null || true
ufw status   # não deve listar 5222/5269
```

## 7. Backup desde o primeiro dia

- restic/borg para destino fora do VPS (S3/B2/outro host);
- incluir: `/home/hermes/data` (repos + config), dump lógico do MariaDB
  (`mariadb-dump --single-transaction`), `/etc/apache2`, `/etc/projects`;
- excluir: storage do Podman e caches (ver `docs/backup-excludes.txt`);
- teste a restauração antes de confiar.

## 8. Verificação final

```bash
systemctl status apache2 ufw fail2ban
ss -lntp | grep -E ':80|:443|:9119|:3306'   # 3306 e 9119 só em 127.0.0.1
sudo -u hermes podman ps
curl -I https://<dominio>/
systemctl list-timers 'peraimotora-*'
```
