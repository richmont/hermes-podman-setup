# Deploy do recurso Hermes

Artefatos para instalar **somente o Hermes** (gateway + dashboard + MariaDB)
num host novo com Podman. Não inclui os repositórios de projeto — eles podem
ser adicionados depois em `/home/hermes/data` ou `/home/hermes/workspace`.

```text
deploy/
├── Containerfile                  imagem local (base + CLIs)
├── compose.yaml                   mariadb + hermes
├── compose.env.example            variáveis opcionais
├── hermes-compose.service.in      unit systemd (placeholders)
├── hermes-mariadb.conf.example    modelo das senhas do banco
├── create-project-db.sh           banco/usuário por projeto
└── install.sh                     instalação idempotente
```

## Requisitos

- Debian/Ubuntu com `podman`, `podman-compose`, `systemd` e `openssl`;
- rede para `podman build` (base `nousresearch/hermes-agent:stable`, npm e
  instaladores das CLIs);
- ~2 GB livres para a imagem e ~1 GB para o banco.

## Instalação

```bash
sudo ./install.sh
# ou, importando um dump já existente:
sudo ./install.sh --import /caminho/peraimotora.sql.zst
```

O script:

1. cria o usuário `hermes` (se faltar) e habilita linger;
2. cria `/home/hermes/{data,workspace,mariadb}`;
3. instala `Containerfile`, `compose.yaml` e `create-project-db.sh` em
   `/etc/hermes`;
4. gera `hermes-mariadb.conf` com senhas aleatórias (se não existir) e o
   `.my.cnf` do agente;
5. cria a unit `hermes-compose.service` com o UID real;
6. constrói a imagem e sobe os containers;
7. espera o MariaDB ficar saudável e, opcionalmente, importa o dump.

Variáveis aceitas: `HERMES_USER`, `HERMES_HOME`, `HERMES_ETC`, `HERMES_IMAGE`.

## Depois de instalar

- **Credenciais do agente**: coloque `data/.env` (chaves de provider/Telegram)
  e, se tiver, `data/config.yaml`; ou rode
  `sudo -u hermes podman exec -it hermes-agent hermes setup`.
- **Projetos**: copie os repositórios para `/home/hermes/workspace` (ou
  `data/`) e crie o banco com
  `sudo -u hermes /etc/hermes/create-project-db.sh <projeto>/.env PREFIXO`.
- **Dashboard**: publicado só em `127.0.0.1:9119`; use túnel SSH
  (`ssh -L 9119:127.0.0.1:9119 ...`).
- **Serviço**: `systemctl status hermes-compose`,
  `journalctl -u hermes-compose`, `sudo -u hermes podman ps`.

## Ajustes

- **Imagem base**: `Containerfile` usa a tag `stable` (flutuante). Para
  reproduzir uma instalação específica, fixe por digest — sem isso, um build
  futuro pode trazer outra versão do Hermes e mudar prompts, skills e schema
  de estado.
- **Fuso**: `HERMES_TIMEZONE` em `/etc/hermes/compose.env` (padrão
  `America/Belem`).
- **Dashboard**: `HERMES_DASHBOARD_PORT` em `compose.env`; para desabilitar,
  remova a variável `HERMES_DASHBOARD` e o bloco `ports` do `compose.yaml`.
- **Atualizar imagem**: edite o `Containerfile`, rode
  `sudo -u hermes podman build -t localhost/hermes-opencode:2 -f /etc/hermes/Containerfile /etc/hermes`
  e `sudo systemctl restart hermes-compose`.
- **Senhas do banco**: só valem na primeira inicialização (diretório
  `/home/hermes/mariadb` vazio). Alterar depois exige `ALTER USER`.

## O que fica de fora

Histórico do Hermes (`state.db`, sessões, logs), `agy` e os repositórios de
projeto. Backup/restauração do estado e do banco: ver
[`../docs/backup-restore.md`](../docs/backup-restore.md).
