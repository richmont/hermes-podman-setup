# Backup e restauração do Hermes

Procedimento reproduzível para salvar o estado do Hermes (container + MariaDB)
e reconstruir tudo num host novo. Substitui a antiga “pendência futura” citada
no `README.md`.

## Princípio

Só se faz backup do que **não é recriável**. Imagens do Podman, venvs, caches e
binários de ferramentas são reconstruídos por `podman build`, `podman pull` e
pelo próprio bootstrap do Hermes. No dump de referência (2026-12-06), de 40 GB
descompactados, **30,8 GB eram storage do Podman** e ~7 GB eram caches e
instalações descartáveis; o conteúdo útil ficou em ~400 MB.

O banco **nunca** é copiado como arquivos com o servidor em execução
(`/home/hermes/mariadb`): usa-se dump lógico com `--single-transaction`.

## Modos

- **Seguro (padrão):** estado do Hermes sem credenciais. As senhas, tokens e
  logins são repostos à mão na restauração (seção “Reposição de credenciais”).
- **Completo:** inclui `.env`, `config.yaml`, `auth.json`, `.my.cnf`,
  `hermes-mariadb.conf`, `.codex/`, `.gemini/` e `.env` dos projetos. O
  artefato contém segredos em texto puro: cifre antes de sair do host e
  armazene com acesso restrito.

## O que entra no backup

| Caminho | Observação |
|---|---|
| `/etc/hermes/Containerfile` | imagem local |
| `/etc/hermes/compose.yaml` | serviços |
| `/etc/hermes/hermes-mariadb.conf` | senhas do banco (só no modo completo) |
| `/etc/hermes/create-project-db.sh` | criação de bancos por projeto |
| `/home/hermes/data/` | estado do Hermes, com as exclusões abaixo |
| `/home/hermes/workspace/` | projetos, se usados |
| dump lógico do MariaDB | `peraimotora` (único banco com dados em 2026-12-06) |

Projetos que vivem fora de `/workspace` (em 2026-12-06: `data/PeraiMotora` e
`data/TesteSDB_Projeto`) já estão cobertos por `data/`. Preserve alterações não
commitadas; melhor ainda, commite-as antes do backup.

## O que fica de fora

```text
# storage do Podman (imagens, overlays) — recriado por build/pull
.local/share/containers/

# dentro de /home/hermes/data
installs/                 # venv e código do próprio Hermes
cache/  .cache/           # caches (uv, web, openrouter…)
.m2/  .npm/  .java/  apache-maven-*/  graalvm-*/  graalvm.tar.gz
home/                     # HOME errado (duplicata de .codex/.gemini)
lsp/                      # node_modules do LSP
tools/  bin/              # agent-browser, gh
image_cache/  audio_cache/  telemetry/  plugin-update-checks/
.curator_backups/  backups/
.codex/packages/  .codex/sessions/  .codex/logs_*.sqlite*
.codex/thread_history_*.sqlite  .codex/cache/  .codex/tmp/
.codex/shell_snapshots/  .codex/app-server-*/
.gemini/antigravity-cli/{bin,conversations,brain,cache,log}/
.local/lib/  .local/state/
*.lock  *.pid
```

Tudo isso é regenerado no primeiro start, por `npm install`, pelo `Containerfile`
ou sob demanda.

## Criar o backup

```bash
# 1. parar só o agente (para de escrever no estado e no banco)
sudo -u hermes podman stop hermes-agent

# 2. dump lógico do MariaDB
mkdir -p /backup/hermes/mariadb
sudo -u hermes podman exec hermes-mariadb sh -c \
  'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb-dump \
     --single-transaction --quick --routines --triggers \
     --databases peraimotora' | zstd -T0 -19 -o /backup/hermes/mariadb/peraimotora.sql.zst

# 3. parar o MariaDB e copiar o estado
sudo -u hermes podman stop hermes-mariadb
rsync -a --exclude-from=docs/backup-excludes.txt \
  /home/hermes/data/ /backup/hermes/data/
sudo rsync -a /etc/hermes/ /backup/hermes/etc-hermes/
sudo rsync -a /home/hermes/workspace/ /backup/hermes/workspace/

# 4. religar
sudo systemctl start hermes-compose
```

`docs/backup-excludes.txt` contém a lista da seção anterior (uma expressão por
linha, relativa a `data/`). Para o modo completo, remova as exclusões de
`.env`, `config.yaml`, `auth.json`, `.my.cnf`, `.codex/` e `.gemini/` e copie
`hermes-mariadb.conf` mantendo `600`.

Cifre o artefato antes de transportar:

```bash
tar -C /backup/hermes -cf - . | zstd -19 -o hermes-backup.tar.zst
age -r <chave-publica> -o hermes-backup.tar.zst.age hermes-backup.tar.zst
shred -u hermes-backup.tar.zst
```

## Validar o dump antes de confiar nele

Importe numa instância descartável, ou renomeie o banco na hora de importar
para não sobrescrever o original:

```bash
zstd -dc /backup/hermes/mariadb/peraimotora.sql.zst | \
  sed 's/`peraimotora`/`peraimotora_verify`/g' | \
  sudo -u hermes podman exec -i hermes-mariadb \
    sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot'
sudo -u hermes podman exec hermes-mariadb sh -c \
  'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot \
     -e "CHECKSUM TABLE peraimotora_verify.stop_polls, peraimotora.stop_polls;
         SELECT COUNT(*) FROM peraimotora_verify.forecast_observations;
         DROP DATABASE peraimotora_verify;"'
```

Compare com a origem, se ela ainda existir. Em 2026-12-06 o dump reimportado
reproduziu `stop_polls` com `CHECKSUM` `2348516322` e
`forecast_observations` com 529.143 linhas.

## Restaurar num host novo

### 1. Host e usuário

```bash
sudo useradd -m -d /home/hermes -s /bin/bash hermes
sudo loginctl enable-linger hermes
sudo -u hermes mkdir -p /home/hermes/{data,workspace,mariadb}
```

Podman e `podman-compose` instalados; `XDG_RUNTIME_DIR` da unit do systemd
apontando para o UID real (`/run/user/<uid>`).

### 2. Arquivos

No diretório em que o backup foi descompactado:

```bash
sudo rsync -a etc-hermes/ /etc/hermes/
sudo chown root:root /etc/hermes/*
sudo chown hermes:hermes /etc/hermes/hermes-mariadb.conf
sudo chmod 644 /etc/hermes/Containerfile /etc/hermes/compose.yaml
sudo chmod 600 /etc/hermes/hermes-mariadb.conf   # se recuperado

sudo rsync -a data/ /home/hermes/data/
sudo rsync -a workspace/ /home/hermes/workspace/
sudo chown -R hermes:hermes /home/hermes
```

### 3. Imagem e primeira subida

```bash
sudo -u hermes podman build -t localhost/hermes-opencode:2 \
    -f /etc/hermes/Containerfile /etc/hermes
sudo -u hermes podman-compose --in-pod=false -f /etc/hermes/compose.yaml up -d
sudo -u hermes podman exec hermes-mariadb \
    healthcheck.sh --connect --innodb_initialized && echo MARIADB_OK
```

`/home/hermes/mariadb` deve estar vazio nesta primeira subida: é quando o
`hermes-mariadb.conf` cria o banco `hermes`, o usuário `hermes` e as senhas.

> A base `hermes-agent:stable` é flutuante: o build no host novo pode gerar
> uma versão diferente da original. Para fidelidade, fixe o `FROM` por digest
> no `Containerfile` antes de construir (veja “Reprodutibilidade da imagem
> base” no `README.md`).

### 4. Importar o banco

```bash
zstd -dc /backup/hermes/mariadb/peraimotora.sql.zst | \
  sudo -u hermes podman exec -i hermes-mariadb \
    sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot'
```

Recrie os usuários de projeto (a senha está no `.env` do projeto):

```bash
sudo -u hermes /etc/hermes/create-project-db.sh \
    /home/hermes/data/PeraiMotora/.env PERAI_MOTORA
```

Se o `.env` não for recuperado, crie-o antes (seção “Criar banco e usuário
para um projeto” do `README.md`) e ajuste o prefixo.

### 5. Subir e validar

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now hermes-compose
sudo -u hermes podman exec hermes-agent mariadb \
    -e "SELECT CURRENT_USER(), DATABASE(), VERSION();"
sudo -u hermes podman exec hermes-agent hermes cron list
sudo -u hermes podman exec hermes-agent sh -c 'echo $HOME; echo $HERMES_TIMEZONE'
```

Esperado: `hermes@%` / `hermes` / `11.8.x`, `HOME=/opt/data`,
`HERMES_TIMEZONE=America/Belem` e os jobs da tabela de “Fuso horário”.

## Reposição de credenciais

Nada de segredo entra no Git. Depois de restaurar o estado, reponha:

1. **Banco** — recrie `/etc/hermes/hermes-mariadb.conf` com
   `MARIADB_ROOT_PASSWORD`, `MARIADB_DATABASE=hermes`, `MARIADB_USER=hermes`,
   `MARIADB_PASSWORD` (formato `NOME=valor`, sem `export`/aspas, `600`).
   Gere senhas com `openssl rand -hex 24`. Vale só na primeira inicialização.
2. **`.my.cnf`** — mesma senha de `MARIADB_PASSWORD`, `600 hermes:hermes`.
3. **`.env` do Hermes** — `NVIDIA_API_KEY`, `OPENROUTER_API_KEY`,
   `TELEGRAM_BOT_TOKEN`, `GITHUB_TOKEN`/`GH_TOKEN`, `XMPP_*`, `VEMBUSAO_*`,
   `API_SERVER_KEY`. Alternativa: `hermes gateway setup` e `hermes model`.
4. **`.env` dos projetos** — `PERAI_MOTORA_*`, `TESTESDB_*`; use
   `create-project-db.sh` para sincronizar a senha com o banco.
5. **`config.yaml` / `auth.json`** — se não recuperados, refaça o setup; o
   mínimo é `timezone` (já vem do Compose) e o provider de modelo.
6. **CLIs** — `codex login`, login do `agy`; o token do Nous é gravado em
   `data/auth.json` e `data/shared/nous_auth.json`.
7. **GitHub CLI** — `gh auth login`; o token fica em
   `data/.config/gh/hosts.yml`.

Nunca embuta token na URL do remote (`https://TOKEN@github.com/...`): ele fica
em `.git/config`, que o backup carrega e que pode vazar junto com o projeto.
Use `gh auth`/credential helper e mantenha a URL limpa.

Confira permissões e o checklist completo:

```bash
sudo stat -c '%a %U:%G %n' /etc/hermes/hermes-mariadb.conf \
    /home/hermes/data/.my.cnf /home/hermes/data/.env \
    /home/hermes/data/config.yaml
```

## Rotina

- dump + cópia do estado: semanal (ou antes de qualquer mudança grande);
- `hermes cron list` e `podman ps` no checklist após cada restauração;
- apague do host antigo o artefato com segredos depois de validar a cópia;
- mantenha o backup cifrado fora do host (S3, B2, cofre).
