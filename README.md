# hermes-podman-setup

## Pré-requisitos do host

A máquina host precisa ter o Podman e o `podman-compose` instalados. O container
é executado em modo rootless pelo usuário dedicado `hermes`; os comandos de
gerenciamento devem ser executados nesse contexto, por exemplo com
`sudo -u hermes podman ...`.

## Instalação a partir de `deploy/`

Os artefatos para subir só o Hermes (imagem, Compose, unit do systemd, criação
de bancos) estão em [`deploy/`](deploy/README.md):

```bash
cd deploy
sudo ./install.sh                    # instala e sobe
sudo ./install.sh --import dump.sql.zst   # idem, importando um dump
```

O script cria o usuário `hermes`, gera as senhas do banco, constrói a imagem e
habilita a unit. Credenciais do agente (`data/.env`, `config.yaml`) entram
depois, do backup ou de `hermes setup`. Os repositórios de projeto não fazem
parte desse pacote.

## Reinstalação do servidor

Roteiro completo para reconstruir o VPS do zero — base Debian, Apache mantido,
Cloudflare Tunnel/Prosody removidos, banco e projetos restaurados, e a camada
de agente opcional (Hermes ou T3 Code): [`docs/fresh-server.md`](docs/fresh-server.md).

## Inicialização pelo systemd

O serviço `hermes-compose` inicia o Compose no boot e o encerra ao parar o
serviço. Ele roda como o usuário e grupo `hermes`, com `/etc/hermes` como
diretório de trabalho:

```ini
[Unit]
Description=Hermes Agent - Podman Compose Rootless
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes

User=hermes
Group=hermes

Environment=HOME=/home/hermes
Environment=XDG_RUNTIME_DIR=/run/user/1001
Environment=PATH=/usr/local/bin:/usr/bin:/bin
EnvironmentFile=/etc/hermes/hermes-mariadb.conf

WorkingDirectory=/etc/hermes
ExecStart=/usr/bin/podman-compose --in-pod=false -f /etc/hermes/compose.yaml up -d
ExecStop=/usr/bin/podman-compose --in-pod=false -f /etc/hermes/compose.yaml down

TimeoutStartSec=180
TimeoutStopSec=90

[Install]
WantedBy=multi-user.target
```

O arquivo da unidade fica em `/etc/systemd/system/hermes-compose.service`.
`XDG_RUNTIME_DIR` aponta para `/run/user/1001` neste host; esse valor depende do
UID atribuído ao usuário `hermes` no sistema.

O `EnvironmentFile` carrega as variáveis do MariaDB no ambiente do processo
`podman-compose`. Os containers não recebem esse ambiente diretamente: o
serviço `mariadb` lê o mesmo arquivo pelo `env_file` do `compose.yaml`. O
`EnvironmentFile` só tem efeito se o `compose.yaml` usar interpolação, como
`${MARIADB_PASSWORD}`, e não é carregado quando o `podman-compose` é executado
manualmente com `sudo -u hermes`. O systemd lê o arquivo como `root` antes de
trocar para o usuário `hermes`, então a permissão `600` não impede a leitura.

## Reconstruir a imagem e recriar o container

Após alterar o `Containerfile` — por exemplo, para adicionar ferramentas como
`agy` e `codex` — reconstrua a imagem e recrie o container como usuário
`hermes`:

```bash
sudo -u hermes podman build -t localhost/hermes-opencode:2 -f /etc/hermes/Containerfile /etc/hermes
sudo -u hermes podman-compose --in-pod=false -f /etc/hermes/compose.yaml up -d --force-recreate
```

Para conferir se as ferramentas estão disponíveis dentro do container, execute
os comandos abaixo no host:

```bash
sudo -u hermes podman exec hermes-agent opencode --version
sudo -u hermes podman exec hermes-agent ccusage --version
sudo -u hermes podman exec hermes-agent codex --version
sudo -u hermes podman exec hermes-agent agy --version
sudo -u hermes podman exec hermes-agent tmux -V
```

## Acessar o terminal do container

Na máquina host, use o comando abaixo para abrir um Bash interativo no container
`hermes-agent`, executando o Podman como o usuário `hermes`:

```bash
sudo -u hermes podman exec -it hermes-agent /bin/bash
```

Com o terminal aberto, é possível realizar o login no Hermes ou executar comandos
diretamente no ambiente do container. Para sair e voltar ao host, use `exit`.

## Configuração da imagem

Os arquivos usados para configurar e executar o container ficam no host em
`/etc/hermes`:

```text
/etc/hermes/
├── Containerfile
├── compose.yaml
└── hermes-mariadb.conf
```

O `Containerfile` parte da imagem `docker.io/nousresearch/hermes-agent:stable`.
Como `root`, instala `curl`, `ca-certificates`, `tmux`, `git`, `procps`, `sudo`,
`tree`, `plocate` e `mariadb-client` (cliente usado para acessar o MariaDB),
além das ferramentas Antigravity CLI (`agy`), Codex CLI
(`codex`), OpenCode (`opencode`) e `ccusage`. O executável do Codex é copiado
com os links simbólicos resolvidos para `/usr/local/bin/codex` e recebe
permissão de execução, tornando-o acessível ao usuário `hermes` também. No
final, a imagem volta para o usuário `hermes` e define `/workspace` como
diretório de trabalho.

O conteúdo usado para construir a imagem é:

```dockerfile
FROM docker.io/nousresearch/hermes-agent:stable

USER root

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        curl ca-certificates tmux git procps sudo tree plocate mariadb-client \
    && rm -rf /var/lib/apt/lists/*

# Antigravity CLI (agy)
RUN curl -fsSL https://antigravity.google/cli/install.sh | bash \
    && mv /root/.local/bin/agy /usr/local/bin/agy \
    && agy --version

# Codex CLI (instalador standalone oficial)
RUN curl -fsSL https://chatgpt.com/codex/install.sh | sh \
    && cp -L /root/.local/bin/codex /usr/local/bin/codex \
    && chmod +x /usr/local/bin/codex \
    && codex --version

# OpenCode
RUN npm install -g --allow-scripts=@opencode/cli @opencode/cli \
    && ln -sf "$(npm root -g)/@opencode/cli/bin/opencode.exe" /usr/local/bin/opencode \
    && opencode --version \
    && tmux -V

# ccusage (estimativa de consumo de tokens)
RUN npm install -g ccusage \
    && chmod +x "$(npm root -g)/ccusage/src/cli.js" \
    && ln -sf "$(npm root -g)/ccusage/src/cli.js" /usr/local/bin/ccusage \
    && ccusage --version

USER hermes

WORKDIR /workspace
```

### Reprodutibilidade da imagem base

O `Containerfile` parte de `docker.io/nousresearch/hermes-agent:stable`, uma
tag **flutuante**: um build futuro pode trazer outra versão do Hermes
(prompts, skills, schema de estado) sem nenhuma mudança neste repositório. Para
uma reinstalação fiel, fixe a imagem por digest:

```dockerfile
FROM docker.io/nousresearch/hermes-agent@sha256:<digest>
```

Depois do pull, o digest em uso aparece em
`podman inspect --format '{{index .RepoDigests 0}}' docker.io/nousresearch/hermes-agent:stable`.
Sem o pin, confira a versão após reconstruir
(`podman exec hermes-agent hermes --version`) e trate diferenças de
comportamento como esperadas.

O `compose.yaml`, também em `/etc/hermes`, contém a configuração de execução do
container. A home `/home/hermes` no host foi criada para uso exclusivo do
container, sem permissões adicionais, e contém:

```text
/home/hermes/
├── config/
├── container/
├── data/
├── mariadb/
└── workspace/
```

Os diretórios `data` e `workspace` são montados no container em `/opt/data` e
`/workspace`, respectivamente. O compose também monta
`/home/hermes/data/.gemini/antigravity-cli` em
`/home/hermes/.gemini/antigravity-cli`. Como o compose define
`HOME=/opt/data`, o caminho padrão para os dados do Antigravity CLI é
`/opt/data/.gemini`; a
diferença entre esse caminho e o destino do mount está detalhada na seção de
autenticação abaixo. O diretório `/workspace` é usado como diretório de
trabalho.

O conteúdo do `compose.yaml` é:

```yaml
services:
  mariadb:
    image: docker.io/library/mariadb:11.8
    container_name: hermes-mariadb
    env_file:
      - /etc/hermes/hermes-mariadb.conf
    volumes:
      - /home/hermes/mariadb:/var/lib/mysql
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 10s
      timeout: 5s
      retries: 5
    restart: unless-stopped
    stop_grace_period: 60s

  hermes:
    image: localhost/hermes-opencode:2
    container_name: hermes-agent
    depends_on:
      - mariadb

    userns_mode: "keep-id:uid=10000,gid=10000"
    user: "0:0"
    extra_hosts:
      - "richmont.dev:host-gateway" # FQDN do próprio host
    volumes:
      - /home/hermes/data:/opt/data
      - /home/hermes/workspace:/workspace
      - /home/hermes/data/.gemini/antigravity-cli:/home/hermes/.gemini/antigravity-cli
    environment:
      HOME: /opt/data
      HERMES_DASHBOARD: "1"
      HERMES_DASHBOARD_HOST: "0.0.0.0"
      GH_TOKEN: "" # vazio de propósito; ver “Credenciais e segredos”
      HERMES_TIMEZONE: America/Belem
    ports:
      - "127.0.0.1:9119:9119"
    working_dir: /workspace

    command: ["gateway", "run"]
    restart: unless-stopped
```

O serviço usa a imagem local `localhost/hermes-opencode:2`, expõe o dashboard
na porta `9119` somente no endereço local do host e inicia o gateway. A
variável `HOME: /opt/data` vale para todo o container, inclusive para comandos
abertos com `podman exec`; sem ela, o `agy` e o `codex` não encontram as
credenciais persistidas em `/opt/data` (veja a seção de autenticação).

- `extra_hosts` faz o FQDN do próprio host (`richmont.dev`) resolver para o
  gateway do host dentro do container; ajuste se o domínio mudar.
- `HERMES_TIMEZONE` fixa o fuso do Hermes já no Compose, para o setup ser
  reproduzível sem depender do `config.yaml` (veja “Fuso horário”).
- `stop_grace_period: 60s` no MariaDB dá tempo do InnoDB encerrar de forma
  limpa antes do `SIGKILL` do Podman.
- `GH_TOKEN` fica **vazio** no Compose de propósito: o token usado pelo
  GitHub está no `config.yaml` e no `.env` do Hermes (veja “Credenciais e
  segredos”). Não preencha valores no arquivo versionado.

## Banco de dados MariaDB

O serviço `mariadb` (container `hermes-mariadb`) usa a imagem oficial
`docker.io/library/mariadb:11.8` (série LTS) e roda no mesmo Compose do Hermes.
O `podman-compose` coloca os dois serviços na rede padrão do projeto, onde o
nome do serviço é resolvido por DNS; assim, o Hermes acessa o banco em
`mariadb:3306`. A porta não é publicada no host nem em interfaces externas.

### Endereço do banco dentro do container

Dentro do `hermes-agent`, o banco **não está em `localhost`**: o MariaDB roda
em outro container, e `127.0.0.1:3306` recusa a conexão. Use sempre:

| Parâmetro | Valor |
|---|---|
| Host | `mariadb` |
| Porta | `3306` |

O `hermes-agent` também não tem acesso ao Podman nem ao Docker. Não é possível,
nem necessário, inspecionar ou gerenciar o container do banco a partir dele;
essas tarefas são feitas no host, com `sudo -u hermes podman ...`.

O agente pode ignorar isso e tentar `localhost`, ou concluir que o banco não
existe. Para evitar, registre a informação na memória do Hermes ou no
`AGENTS.md` de cada projeto que usa o banco:

```markdown
## Banco de dados

- MariaDB em `mariadb:3306` (outro container da rede do Compose), nunca
  `localhost`/`127.0.0.1`. Não há Docker nem Podman neste ambiente.
- Credenciais no `.env` com o prefixo `PROJETO_`: `PROJETO_DB`,
  `PROJETO_MARIADB_LOGIN`, `PROJETO_MARIADB_PW` e `PROJETO_URI`. Não exibir
  os valores.
- `mariadb` sem argumentos conecta como usuário `hermes` via `~/.my.cnf`
  (`HOME=/opt/data`); para o banco do projeto, use as credenciais do `.env`.
```

Para o agente testar o login do usuário de um projeto sem exibir a senha,
lendo o `.env` com `grep` em vez de `source` (que falharia com valores de
outras variáveis contendo espaços ou caracteres especiais):

```bash
cd /workspace/<projeto>
get() { grep -E "^PROJETO_$1=" .env | tail -n 1 | cut -d= -f2-; }
MYSQL_PWD=$(get MARIADB_PW) mariadb --no-defaults -h mariadb \
    -u "$(get MARIADB_LOGIN)" "$(get DB)" -e "SELECT CURRENT_USER(), DATABASE();"
```

O `--no-defaults` impede que o `.my.cnf` do usuário `hermes` sobreponha a
senha informada em `MYSQL_PWD`. Ter o banco disponível não muda o código: um
projeto que usa SQLite continua usando SQLite até ser alterado para ler a
`PROJETO_URI` com um driver MySQL/MariaDB.

### Arquivo de variáveis

As credenciais ficam em `/etc/hermes/hermes-mariadb.conf`, carregado pelo
`env_file` do serviço. O arquivo é lido pelo Podman como lista de variáveis,
não por um shell: cada linha deve estar no formato `NOME=valor`, **sem o
prefixo `export`** e sem aspas (aspas seriam incluídas no valor):

```text
MARIADB_ROOT_PASSWORD=<senha-root>
MARIADB_DATABASE=hermes
MARIADB_USER=hermes
MARIADB_PASSWORD=<senha-hermes>
```

Os valores reais foram omitidos neste registro. Para remover o `export` de um
arquivo já criado e restringir o acesso a ele:

```bash
sudo sed -i 's/^export //' /etc/hermes/hermes-mariadb.conf
sudo chown hermes:hermes /etc/hermes/hermes-mariadb.conf
sudo chmod 600 /etc/hermes/hermes-mariadb.conf
```

Essas variáveis só são aplicadas na **primeira inicialização**, quando
`/var/lib/mysql` está vazio: o entrypoint cria o banco `hermes`, o usuário
`hermes` com acesso a ele e define a senha do `root`. Alterar o arquivo depois
não muda as senhas já gravadas; para isso, use `ALTER USER` no banco.

### Dados persistidos

Os dados ficam em `/home/hermes/mariadb`, montado em `/var/lib/mysql`. Crie o
diretório como usuário `hermes` antes do primeiro `up`:

```bash
sudo -u hermes mkdir -p /home/hermes/mariadb
```

Dentro do container, o MariaDB roda com o UID `999`, que no Podman rootless é
mapeado para um UID subordinado do usuário `hermes`. Por isso, no host, os
arquivos desse diretório aparecem com um dono numérico diferente; para
inspecioná-los, use `sudo -u hermes podman unshare ls -l /home/hermes/mariadb`.

### Acesso pelo Hermes

O container `hermes-agent` **não recebe as credenciais do banco por variáveis
de ambiente**: o `env_file` do `compose.yaml` pertence apenas ao serviço
`mariadb`, e o `EnvironmentFile` do systemd afeta somente o processo
`podman-compose`. Assim, a senha do `root` não fica exposta no container do
Hermes.

O acesso usa o usuário `hermes` do banco por meio do arquivo de opções do
cliente `/home/hermes/data/.my.cnf`, visto no container como
`/opt/data/.my.cnf`. Como o container usa `HOME=/opt/data`, o cliente `mariadb`
lê `~/.my.cnf` automaticamente, e o Hermes se conecta sem informar senha na
linha de comando ou na conversa com o modelo.

#### Conteúdo

```ini
[client]
host=mariadb
port=3306
user=hermes
password="<senha-hermes>"

[mysql]
database=hermes
```

- `[client]` é lido por todos os clientes (`mariadb`, `mariadb-dump`,
  `mariadb-admin` etc.); `[mysql]` é lido apenas pelo cliente interativo
  `mariadb`. O `database` fica em `[mysql]` porque outros clientes, como o
  `mariadb-dump`, recusam essa opção com o erro `unknown variable`;
- `host=mariadb` é o nome do serviço no Compose, resolvido pela rede interna;
- `user`, `password` e `database` devem ser iguais a `MARIADB_USER`,
  `MARIADB_PASSWORD` e `MARIADB_DATABASE` do `hermes-mariadb.conf`;
- as aspas em `password` permitem senhas com `#`, `;` ou espaços, que seriam
  interpretados como comentário ou separador sem elas. O valor dentro das aspas
  é a senha literal.

#### Criação

A configuração é feita **uma única vez**. Como o arquivo fica em
`/home/hermes/data`, ele persiste ao recriar o container, ao reconstruir a
imagem e ao reiniciar o host. Crie-o como usuário `hermes`, com permissão
`600` desde o início, para que a senha nunca fique legível por outros usuários:

```bash
sudo -u hermes install -m 600 /dev/null /home/hermes/data/.my.cnf
sudo -u hermes nano /home/hermes/data/.my.cnf
```

O dono `hermes` no host corresponde ao UID `10000` no container
(`userns_mode: keep-id`). O cliente `mariadb` ignora arquivos de opções com
permissão de escrita para todos; mantenha o modo `600`.

#### Uso

Dentro do container, o cliente usa o arquivo sem argumentos extras:

```bash
mariadb -e "SHOW TABLES;"
mariadb-dump hermes > /workspace/hermes.sql
```

Se algum shell rodar com outro `HOME` (veja a seção de autenticação), defina
`HOME=/opt/data` ou passe `--defaults-extra-file=/opt/data/.my.cnf`. Bibliotecas
de aplicações (Python, Node etc.) não leem o `.my.cnf` por padrão; para elas,
use os mesmos dados na string de conexão, por exemplo
`mysql://hermes:<senha-hermes>@mariadb:3306/hermes`.

#### Cuidados

- O agente tem acesso ao próprio container e consegue ler o arquivo; o
  `.my.cnf` evita repetir a senha, mas não a esconde do Hermes. Por isso o
  acesso usa o usuário `hermes`, restrito ao banco `hermes`, e não o `root`.
- Ao trocar a senha do usuário com `ALTER USER`, atualize também o `.my.cnf`.
  O `MARIADB_PASSWORD` do `hermes-mariadb.conf` só é usado na primeira
  inicialização, mas mantê-lo igual evita confusão em uma restauração.

### Aplicar e validar

Após reconstruir a imagem com o `mariadb-client` (seção “Reconstruir a imagem
e recriar o container”), suba os serviços e confira o banco e o acesso pelo
Hermes:

```bash
sudo -u hermes podman-compose --in-pod=false -f /etc/hermes/compose.yaml up -d --force-recreate
sudo -u hermes podman exec hermes-mariadb healthcheck.sh --connect --innodb_initialized && echo MARIADB_OK
sudo -u hermes podman exec hermes-agent mariadb \
    -e "SELECT CURRENT_USER(), DATABASE(), VERSION();"
```

Para um console administrativo como `root`, abra o cliente dentro do próprio
container do banco (a senha é solicitada interativamente):

```bash
sudo -u hermes podman exec -it hermes-mariadb mariadb -u root -p
```

### Criar banco e usuário para um projeto

Cada projeto (em `/home/hermes/workspace` ou em `/home/hermes/data/<projeto>`,
veja “Onde ficam os projetos”) pode ter um banco e um usuário próprios,
restritos a esse banco. As credenciais ficam no `.env` do projeto, com
variáveis nomeadas por um prefixo. Nos exemplos abaixo, substitua `PROJETO`
pelo prefixo do projeto, `<banco>` e `<usuario>` pelos nomes do banco e do
usuário (letras minúsculas, números e `_`) e `<projeto>` pelo diretório do
projeto:

| Variável | Conteúdo |
|---|---|
| `PROJETO_DB` | nome do banco |
| `PROJETO_MARIADB_LOGIN` | usuário do banco |
| `PROJETO_MARIADB_PW` | senha do usuário |
| `PROJETO_URI` | string de conexão usada pela aplicação |

#### 1. Criar o `.env` do projeto

Gere uma senha hexadecimal: ela não precisa de escape em SQL, em URI nem em
arquivos `.env`. Execute como `hermes`, ajustando o diretório do projeto:

```bash
sudo -u hermes bash -c '
cd /home/hermes/workspace/<projeto>
umask 077
pw=$(openssl rand -hex 24)
cat >> .env <<EOF
PROJETO_DB=<banco>
PROJETO_MARIADB_LOGIN=<usuario>
PROJETO_MARIADB_PW=$pw
PROJETO_URI=mysql://<usuario>:$pw@mariadb:3306/<banco>
EOF
chmod 600 .env
grep -qxF .env .gitignore 2>/dev/null || echo .env >> .gitignore
'
```

As variáveis são acrescentadas ao final do `.env`, se ele já existir. O `.env`
fica com permissão `600` e é adicionado ao
`.gitignore` para a senha não ser commitada. O esquema `mysql://` atende a
maioria das bibliotecas; algumas exigem outro, como `mysql+pymysql://` no
SQLAlchemy.

#### 2. Script de criação

Salve o script em `/etc/hermes/create-project-db.sh`:

```bash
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
```

```bash
sudo install -m 755 /dev/null /etc/hermes/create-project-db.sh
sudo nano /etc/hermes/create-project-db.sh
```

O script valida os nomes e a senha antes de montá-los no SQL, o que evita
injeção por um `.env` malformado, e lê o arquivo com `grep` em vez de
executá-lo com `source`.

#### 3. Executar

Execute como `hermes`, nunca como `root`: o `.env` fica no diretório do
projeto, onde o agente também escreve, e o Podman rootless já roda como esse
usuário. Ajuste o caminho conforme o projeto esteja em `/home/hermes/workspace`
ou em `/home/hermes/data`:

```bash
sudo -u hermes /etc/hermes/create-project-db.sh /home/hermes/data/<projeto>/.env PROJETO
```

Saída esperada:

```text
usuario        banco
<usuario>@%    <banco>
OK: banco '<banco>' e usuário '<usuario>' prontos.
```

Para outro projeto, repita os passos 1 e 3 com o diretório e o prefixo dele.

#### Alternativa: criação manual

Se o `.env` já foi criado à mão, os mesmos comandos podem ser executados
diretamente no console do `root`. Abra o console (a senha é o
`MARIADB_ROOT_PASSWORD`):

```bash
sudo -u hermes podman exec -it hermes-mariadb mariadb -u root -p
```

Cole os comandos com os valores de `PROJETO_DB`, `PROJETO_MARIADB_LOGIN` e
`PROJETO_MARIADB_PW` do `.env`, repetindo o bloco para cada projeto:

```sql
CREATE DATABASE IF NOT EXISTS `<banco>` CHARACTER SET utf8mb4;
CREATE USER IF NOT EXISTS '<usuario>'@'%' IDENTIFIED BY '<senha>';
GRANT ALL PRIVILEGES ON `<banco>`.* TO '<usuario>'@'%';
SHOW GRANTS FOR '<usuario>'@'%';
```

O nome do banco fica entre crases; usuário e senha, entre aspas simples. Se a
senha contiver `'` ou `\`, preceda o caractere com `\`. O `SHOW GRANTS` deve
listar apenas `GRANT USAGE ON *.*` e `GRANT ALL PRIVILEGES ON <banco>.*`. Saia
com `exit`. Para trocar a senha de um usuário existente, use
`ALTER USER '<usuario>'@'%' IDENTIFIED BY '<nova-senha>';` e atualize o `.env`.
Para conferir os bancos e usuários existentes:

```bash
sudo -u hermes podman exec hermes-mariadb sh -c \
    'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb -uroot -e "SHOW DATABASES; SELECT User, Host FROM mysql.user;"'
```

Para remover um projeto — apaga **todos os dados** do banco:

```sql
DROP DATABASE `<banco>`;
DROP USER '<usuario>'@'%';
```

## Onde ficam os projetos

O Compose monta `/home/hermes/workspace` em `/workspace`, que é o diretório de
trabalho padrão do agente. No host de referência, porém, `/home/hermes/workspace`
estava **vazio** em 2026-12-06: os projetos em uso foram criados dentro de
`/home/hermes/data` e aparecem no container como `/opt/data/<projeto>`:

| Projeto | Caminho no host | Caminho no container | Observação |
|---|---|---|---|
| PeraiMotora | `/home/hermes/data/PeraiMotora` | `/opt/data/PeraiMotora` | coleta pelos jobs de cron; banco `peraimotora` no `hermes-mariadb` |
| TesteSDB_Projeto | `/home/hermes/data/TesteSDB_Projeto` | `/opt/data/TesteSDB_Projeto` | Java/Maven; tem `compose.yaml` próprio (MariaDB 11.8.3 em `127.0.0.1:3307`, volume `testesdb-mariadb`), independente do `hermes-mariadb` |

Consequências:

- os caminhos de backup e de documentação são os de `/home/hermes/data`, não
  os de `/workspace`;
- ao criar banco para um projeto, use o diretório real dele (seção anterior);
  o script não depende de o projeto estar em `/workspace`;
- o banco `testesdb` dentro do `hermes-mariadb` existe, mas está **vazio**: os
  dados do TesteSDB ficam no volume do Compose próprio do projeto;
- se quiser padronizar em `/workspace`, mova os diretórios e ajuste os jobs de
  cron, os scripts e os caminhos citados nos `AGENTS.md` dos projetos.

## Fuso horário

O host e os containers rodam em UTC (`date` no `hermes-agent` retorna
`UTC +0000`, verificado em 2026-11-02). O Hermes tem um fuso próprio, que vale
para o agendamento dos jobs de cron e para o horário que o agente recebe no
prompt; ele não muda o horário dos logs, que seguem o relógio do container.
O fuso adotado é `America/Belem` (GMT-3, sem horário de verão).

### Configuração

O Hermes lê o fuso de duas fontes, nesta ordem de prioridade:

1. variável de ambiente `HERMES_TIMEZONE`;
2. chave `timezone` do `config.yaml` (`/home/hermes/data/config.yaml`).

O valor está nos dois lugares desde 2026-12-06: na chave `timezone` do
`config.yaml` (aplicada em 2026-11-02 com
`hermes config set timezone America/Belem`) e na variável
`HERMES_TIMEZONE: America/Belem` do serviço `hermes` no `compose.yaml`. A
variável tem prioridade e garante o fuso numa instalação nova ou numa
restauração em que o `config.yaml` não seja recuperado (o backup seguro o
exclui, por conter segredos).

Para conferir que a variável está aplicada:

```bash
sudo -u hermes podman-compose -f /etc/hermes/compose.yaml config | grep -A1 HERMES_TIMEZONE
sudo -u hermes podman exec hermes-agent sh -c 'echo $HERMES_TIMEZONE'
```

Use sempre um nome IANA (`America/Belem`), não um deslocamento como `GMT-3`.
Um nome inválido não gera erro: o Hermes registra um aviso no log e volta
silenciosamente para o horário do container (UTC).

### Jobs de cron

As expressões de cron são interpretadas no fuso do Hermes, então `0 6 * * *`
dispara às 06:00 de Belém. Jobs de intervalo (`every 5m`, `every 720m`) não
dependem do fuso. Referência dos jobs em 2026-12-06 (horário já escrito em
hora local):

| Job | Expressão | Horário / observação |
|---|---|---|
| DeepSeek off-peak começa 01:00 | `0 1 * * 1-5` | seg–sex 01:00 |
| DeepSeek off-peak termina 03:00 | `0 3 * * 1-5` | seg–sex 03:00 |
| DeepSeek off-peak começa 07:00 | `0 7 * * 1-5` | seg–sex 07:00 |
| DeepSeek off-peak termina 22:00 | `0 22 * * 0-4` | dom–qui 22:00 |
| PeraiMotora catálogo de paradas | `30 4 * * *` | todo dia 04:30 |
| PeraiMotora relatório favoritas | `0 6 * * *` | todo dia 06:00 |
| PeraiMotora forecast collector | `every 5m` | intervalo, independe do fuso |
| Refresh official LLM token prices | `every 720m` | intervalo, **desabilitado** |

Numa instalação nova sem o fuso configurado, o Hermes usa UTC e essas
expressões disparam 3 horas mais cedo. Configure o fuso **antes** de recriar
os jobs.

### Trocar o fuso com jobs existentes

O gateway guarda o fuso em cache e só o relê ao reiniciar. Para trocar:

1. Liste os jobs com `hermes cron list --all` e converta cada expressão de
   horário fixo para manter o mesmo horário real. Cuidado com a virada do dia:
   `0 1 * * 1-5` em UTC é 22:00 da véspera em Belém, ou seja, `0 22 * * 0-4`.
2. Aplique o novo fuso e edite os jobs em sequência, com
   `hermes cron edit <id> --schedule "<expressão>"`.
3. Reinicie o gateway logo em seguida
   (`sudo -u hermes podman restart hermes-agent`), evitando o minuto de algum
   disparo.
4. Confira os próximos disparos com `hermes cron list`. Um job que disparou
   entre a troca e o restart grava o horário seguinte calculado com o fuso
   antigo; repita o `hermes cron edit` desse job depois do restart.

### Fuso do sistema (opcional)

Para que `date` e os logs do `hermes-agent` também mostrem o horário de Belém,
acrescente `TZ: America/Belem` ao `environment` do serviço `hermes`. Antes,
confirme que a imagem tem a base de fusos:

```bash
sudo -u hermes podman exec hermes-agent sh -c 'TZ=America/Belem date'
```

Se a saída continuar em UTC, inclua `tzdata` no `apt-get install` do
`Containerfile`. Scripts que usam a hora local sem fuso explícito passam a
receber GMT-3; os que gravam em UTC explicitamente, como o coletor do
PeraiMotora (`datetime.now(timezone.utc)` e `UTC_TIMESTAMP()`), não mudam.

**Não altere o fuso do `hermes-mariadb`.** O banco deve continuar em UTC: com
outro fuso, `NOW()` e `CURRENT_TIMESTAMP` passam a gravar horário local, e
projetos que assumem horários em UTC ficam inconsistentes.

## Checklist de manutenção

Use esta lista após a instalação inicial, depois de reiniciar o host,
reconstruir a imagem ou alterar `/etc/hermes`, e sempre que algo parecer
errado. Cada item traz o comando de verificação, o resultado esperado e, quando
houver, como corrigir. Os resultados de referência são da validação de
2026-11-01.

### 1. Serviço e containers

- [ ] **Unit do systemd ativa**

  ```bash
  systemctl status hermes-compose --no-pager
  ```

  Esperado: `active (exited)`, normal para `Type=oneshot` com
  `RemainAfterExit=yes`. Se falhou, verifique o motivo com
  `sudo journalctl -u hermes-compose -n 50 --no-pager` e reinicie com
  `sudo systemctl restart hermes-compose`.

- [ ] **Linger habilitado para o usuário `hermes`**

  ```bash
  loginctl show-user hermes -p Linger
  ```

  Esperado: `Linger=yes`. Sem isso, `/run/user/1001` pode não existir no boot e
  o Podman rootless falha. Corrija com `sudo loginctl enable-linger hermes`.

- [ ] **Containers em execução**

  ```bash
  sudo -u hermes podman ps
  ```

  Esperado: `hermes-mariadb` com status `(healthy)` e `3306/tcp` sem
  mapeamento para o host; `hermes-agent` com `127.0.0.1:9119->9119/tcp`. O
  `hermes-agent` leva cerca de dois minutos para iniciar (sincronização de
  skills e setup do s6), então o tempo de `Up` pode ser menor que o de criação.

- [ ] **Sem reinícios inesperados**

  ```bash
  sudo -u hermes podman inspect hermes-agent hermes-mariadb \
      --format '{{.Name}}: {{.RestartCount}} reinícios, último exit: {{.State.ExitCode}}'
  ```

  Esperado: `0 reinícios, último exit: 0`. Se houver reinícios, consulte os
  logs (item 2).

### 2. Logs

- [ ] **Gateway e Telegram iniciados**

  ```bash
  sudo -u hermes podman logs --since 15m hermes-agent 2>&1 | grep -E 'HERMES_DASHBOARD_READY|Telegram\] Connected'
  ```

  Esperado: `HERMES_DASHBOARD_READY port=9119` e
  `[Telegram] Connected to Telegram (polling mode)`.

- [ ] **MariaDB sem erros**

  ```bash
  sudo -u hermes podman logs --since 15m hermes-mariadb 2>&1 | grep -iE 'error|warning'
  ```

  Esperado: nenhuma linha relevante. Avisos de `Aborted connection` isolados
  não indicam falha.

### 3. Ambiente e ferramentas do Hermes

- [ ] **`HOME` correto**

  ```bash
  sudo -u hermes podman exec hermes-agent sh -c 'echo $HOME'
  ```

  Esperado: `/opt/data`. Se diferente, confira `HOME: /opt/data` no
  `environment` do `compose.yaml` e recrie o container.

- [ ] **Fuso do Hermes**

  ```bash
  sudo -u hermes podman exec hermes-agent sh -c 'echo "env=${HERMES_TIMEZONE:-vazio}"; hermes config get timezone'
  sudo -u hermes podman exec hermes-agent hermes cron list
  ```

  Esperado: `America/Belem` na variável ou no `config.yaml`, e os próximos
  disparos dos jobs de horário fixo nos horários da tabela da seção “Fuso
  horário”. Se o fuso estiver vazio, os jobs disparam 3 horas mais cedo; siga
  “Trocar o fuso com jobs existentes”.

- [ ] **Ferramentas instaladas** — execute os comandos de versão da seção
  “Reconstruir a imagem e recriar o container” e também:

  ```bash
  sudo -u hermes podman exec hermes-agent mariadb --version
  ```

  Se alguma ferramenta faltar, reconstrua a imagem (item 6).

- [ ] **Credenciais do Codex**

  ```bash
  sudo -u hermes podman exec hermes-agent codex login status
  ```

  Esperado: `Logged in using ChatGPT`. Se pedir login, confira se
  `/home/hermes/data/.codex/` existe e se o `HOME` está correto; só então refaça
  o login.

- [ ] **Credenciais do Antigravity CLI** — confirme que
  `/home/hermes/data/.gemini/` existe e envie um prompt curto ao `agy`, como no
  teste descrito na seção de autenticação.

### 4. Banco de dados

- [ ] **MariaDB inicializado**

  ```bash
  sudo -u hermes podman exec hermes-mariadb healthcheck.sh --connect --innodb_initialized && echo MARIADB_OK
  ```

  Esperado: `MARIADB_OK`.

- [ ] **Hermes acessa o banco pelo `.my.cnf`**

  ```bash
  sudo -u hermes podman exec hermes-agent mariadb -e "SELECT CURRENT_USER(), DATABASE(), VERSION();"
  ```

  Esperado: `hermes@%`, `hermes` e `11.8.x-MariaDB` (referência:
  `11.8.10-MariaDB-ubu2404`, em 2026-12-06). Em caso de `Access denied`,
  compare a senha do `.my.cnf` com a do banco; em `Unknown server host
  'mariadb'`, confira se os dois containers estão na mesma rede do Compose.

- [ ] **Permissões do usuário `hermes`**

  ```bash
  sudo -u hermes podman exec hermes-agent mariadb -e "SHOW GRANTS;"
  ```

  Esperado: somente `GRANT USAGE ON *.*` e `GRANT ALL PRIVILEGES ON hermes.*`.
  Qualquer privilégio global adicional deve ter sido concedido de propósito.

- [ ] **Teste pelo próprio Hermes** — peça pelo Telegram que ele execute
  `mariadb -e "SELECT 1"`. Se falhar no shell auxiliar, verifique o `HOME`
  desse shell (seção de autenticação).

### 5. Arquivos de credenciais

- [ ] **Permissões restritas**

  ```bash
  sudo stat -c '%a %U:%G %n' /etc/hermes/hermes-mariadb.conf /home/hermes/data/.my.cnf
  ```

  Esperado: `600 hermes:hermes` nos dois. O systemd lê o arquivo como `root`,
  mas o `podman-compose` roda como `hermes` e também lê o `env_file` ao
  recriar o container; se ficar `root:root`, corrija com
  `sudo chown hermes:hermes <arquivo>` e `sudo chmod 600 <arquivo>`.

- [ ] **Formato do arquivo de variáveis**

  ```bash
  sudo grep -cE '^export |"' /etc/hermes/hermes-mariadb.conf
  ```

  Esperado: `0`. Remova prefixos `export` com
  `sudo sed -i 's/^export //' /etc/hermes/hermes-mariadb.conf` e retire
  aspas manualmente.

### 6. Procedimentos de correção

- **Reiniciar a pilha inteira** (para e remove os containers, depois recria):

  ```bash
  sudo systemctl restart hermes-compose
  ```

- **Aplicar mudança no `compose.yaml`** — valide antes de reiniciar:

  ```bash
  sudo -u hermes podman-compose -f /etc/hermes/compose.yaml config
  sudo systemctl restart hermes-compose
  ```

- **Aplicar mudança no `Containerfile`** — reconstrua e reinicie:

  ```bash
  sudo -u hermes podman build -t localhost/hermes-opencode:2 -f /etc/hermes/Containerfile /etc/hermes
  sudo systemctl restart hermes-compose
  ```

- **Aplicar mudança na unit do systemd**:

  ```bash
  sudo systemd-analyze verify /etc/systemd/system/hermes-compose.service
  sudo systemctl daemon-reload
  sudo systemctl restart hermes-compose
  ```

- **Refazer a inicialização do MariaDB** — apaga **todos os dados do banco**.
  Use apenas em instalação nova ou se a primeira inicialização falhou (por
  exemplo, com senha vazia), pois as variáveis do `hermes-mariadb.conf` só são
  aplicadas com o diretório vazio:

  ```bash
  sudo systemctl stop hermes-compose
  sudo -u hermes podman unshare rm -rf /home/hermes/mariadb/*
  sudo systemctl start hermes-compose
  ```

- **Trocar a senha do usuário `hermes` do banco** — como `root` no
  `hermes-mariadb`, depois atualize o `.my.cnf` e o `MARIADB_PASSWORD`:

  ```sql
  ALTER USER 'hermes'@'%' IDENTIFIED BY '<nova-senha>';
  ```

## Acessar a dashboard por túnel SSH

A dashboard está publicada pelo Podman apenas em `127.0.0.1:9119` no host, sem
escutar diretamente em interfaces externas. Para acessá-la a partir da máquina
local, abra um túnel SSH:

```bash
ssh -i priv.key -N -L 9119:127.0.0.1:9119 <usuario-ssh>@<ip-do-host>
```

Mantenha esse comando em execução e abra `http://127.0.0.1:9119` no navegador
local. O encaminhamento conecta a porta local `9119` à porta `9119` em
`127.0.0.1` no host remoto. Substitua `priv.key`, `<usuario-ssh>` e
`<ip-do-host>` pelos valores do seu acesso SSH.

## Editar dados persistidos pelo host

Com o uso, `/home/hermes/data` passa a conter arquivos de configuração,
autenticação, estado, logs, bancos de dados, plugins e outros dados do Hermes.
Como esse diretório é montado no container em `/opt/data`, os arquivos
persistidos podem ser acessados e editados diretamente no host. Isso permite,
por exemplo, ajustar `/home/hermes/data/config.yaml` ou adicionar arquivos
necessários ao Hermes.

Faça alterações com o serviço parado sempre que possível, especialmente em
bancos de dados e arquivos de estado que o Hermes possa estar usando. Preserve
as permissões e a estrutura esperadas pelo container, e mantenha cópias de
segurança antes de mudanças importantes. Arquivos criados no host dentro dessa
árvore ficam disponíveis pelo caminho correspondente em `/opt/data` no
container.

### Backup e restauração

O procedimento completo — dois modos, comandos de criação, validação da
restauração e reposição de credenciais — está em
[`docs/backup-restore.md`](docs/backup-restore.md). Em resumo:

- **MariaDB sempre por dump lógico** (`mariadb-dump --single-transaction`),
  nunca copiando `/home/hermes/mariadb` com o servidor em execução;
- preservar `/home/hermes/data` (com as exclusões de
  [`docs/backup-excludes.txt`](docs/backup-excludes.txt)), mais
  `/etc/hermes/Containerfile`, `/etc/hermes/compose.yaml`,
  `/etc/hermes/hermes-mariadb.conf` e `/etc/hermes/create-project-db.sh`;
- `/home/hermes/workspace` pode estar vazio: os projetos em uso estão em
  `/home/hermes/data` (veja “Onde ficam os projetos”);
- **descartar o que é recriável**: storage do Podman
  (`/home/hermes/.local/share/containers`, com as imagens), `data/installs`
  (venv e código do próprio Hermes), `data/cache`, `data/.m2`, `data/.npm`,
  `data/lsp`, `data/tools`, `data/home`, GraalVM/Maven e binários de
  ferramentas;
- **segredos ficam fora do repositório e do backup comum**: `.env`,
  `config.yaml`, `auth.json`, `.my.cnf`, `hermes-mariadb.conf`, `.codex/` e
  `.gemini/` (veja a seção seguinte).

## Credenciais e segredos

Nenhum valor de credencial é versionado neste repositório. Os arquivos com
segredos vivem apenas no host e são recriados ou repostos manualmente numa
instalação nova:

| Arquivo | Conteúdo | Permissão |
|---|---|---|
| `/etc/hermes/hermes-mariadb.conf` | `MARIADB_ROOT_PASSWORD`, `MARIADB_DATABASE`, `MARIADB_USER`, `MARIADB_PASSWORD` | `600 hermes:hermes` |
| `/home/hermes/data/.my.cnf` | senha do usuário `hermes` do banco | `600 hermes:hermes` |
| `/home/hermes/data/.env` | chaves de provider (`NVIDIA_API_KEY`, `OPENROUTER_API_KEY`), `TELEGRAM_BOT_TOKEN`, `GITHUB_TOKEN`/`GH_TOKEN`, `XMPP_*`, `VEMBUSAO_*`, `API_SERVER_KEY` | `600` |
| `/home/hermes/data/config.yaml` | token do GitHub e demais ajustes do Hermes | `640` |
| `/home/hermes/data/auth.json`, `shared/nous_auth.json` | autenticação do provider Nous | `600` |
| `/home/hermes/data/.codex/auth.json` | login do Codex CLI | `600` |
| `/home/hermes/data/.gemini/antigravity-cli/antigravity-oauth-token` | login do `agy` | `600` |
| `/home/hermes/data/.config/gh/hosts.yml` | token OAuth do GitHub CLI (`gh`) | `600` |
| `/home/hermes/data/<projeto>/.env` | credenciais do banco de cada projeto | `600` |

**Ao reinstalar:**

1. copie `Containerfile`, `compose.yaml` e `create-project-db.sh` para
   `/etc/hermes` e recrie `hermes-mariadb.conf` com as senhas (é ele que
   inicializa o banco na primeira subida);
2. suba o Compose com `/home/hermes/mariadb` vazio para criar `hermes`/senhas;
3. restaure o dump e recrie os usuários de projeto com
   `create-project-db.sh` (ou `docs/backup-restore.md`);
4. recrie `.my.cnf` com a senha de `MARIADB_PASSWORD`;
5. reponha `.env`, `config.yaml` e `auth.json` a partir do cofre/backup
   seguro, ou refaça o setup (`hermes gateway setup`, `hermes model`);
6. refaça os logins das CLIs, se não recuperou os arquivos:
   `codex login` e o login do `agy` (veja “Autenticação do Codex e do
   Antigravity CLI”);
7. confira permissões com `sudo stat -c '%a %U:%G %n' ...` e rode o
   “Checklist de manutenção”.

Regra prática: se um arquivo tem senha, token ou chave, ele fica fora do Git —
o `.gitignore` da raiz bloqueia os padrões conhecidos (`*.env`, `.my.cnf`,
`hermes-mariadb.conf`, `auth.json`, `secrets/`, artefatos `*.tar.zst`).

## Autenticação do Codex e do Antigravity CLI

O `compose.yaml` define `HOME: /opt/data` no ambiente do container. Assim, os
caminhos padrão das credenciais são `/opt/data/.codex` para o Codex e
`/opt/data/.gemini` para o Antigravity CLI (`agy`), ambos persistidos em
`/home/hermes/data` no host. Sem essa variável, as ferramentas procuram as
credenciais em outro diretório e pedem login novamente. Não é necessário criar
links simbólicos.

O shell auxiliar aberto pela ferramenta de terminal usou incorretamente
`HOME=/opt/data/home`. Por isso, o `agy` solicitou login nesse shell, embora
tenha respondido quando o `HOME` era `/opt/data`; o Codex também reconheceu a
conta nesse caminho. As credenciais criadas no local incorreto foram movidas
para `/opt/data`, e os testes seguintes confirmaram a autenticação:

```text
Codex: CODEX_AUTH_OK
AGY:   AGY_AUTH_OK
```

Em um teste anterior, o Codex respondeu “Olá! Como posso ajudar com o projeto?”
e o AGY retornou `HELLO_AGY`. Se o shell auxiliar continuar usando
`HOME=/opt/data/home` mesmo com a variável definida no compose, defina
`HOME=/opt/data` ao executar testes nele. Para conferir o valor no container:

```bash
sudo -u hermes podman exec hermes-agent sh -c 'echo $HOME'
```

## Mensageria

Foi testada uma integração com XMPP para comunicação remota. Apesar do tempo
investido na configuração do Cloudflare One para permitir o acesso remoto, o
Hermes rejeitava as mensagens recebidas pelo XMPP. A hipótese é uma limitação
ou incompatibilidade do plugin com XMPP; a causa não foi confirmada.

A integração adotada é um bot do Telegram. Sua configuração fica persistida em
`/home/hermes/data` e está funcionando corretamente. O acesso ao bot foi
restringido a um único usuário.

## Uso do OpenCode e dos modelos

Para trabalhar com o OpenCode, a preferência é acessá-lo dentro de uma sessão
`tmux`. A interface interativa permite acompanhar o tamanho do contexto e
outros detalhes, alternar o modelo em tempo real e compactar o contexto quando
necessário.

O modo não interativo também pode ser usado em algumas tarefas, desde que haja
confiança total nas atividades executadas pelo modelo.

Como fonte prioritária de modelos no Hermes, foi configurado o NVIDIA NIM pela
interface web, usando uma chave de API. Os harnesses próprios também permitem
usar diretamente, no código, modelos disponibilizados por planos como Claude
Pro, ChatGPT Plus e OpenCode Go. Nesse fluxo, o Nemotron usado no Hermes atua
como orientador das atividades; os modelos acessados pelos harnesses são os
responsáveis pela execução do código.

O Code Mode permite ao modelo orquestrar várias chamadas a ferramentas por
meio de código JavaScript, por exemplo percorrendo resultados e filtrando ou
agregando respostas. Não é necessário para tarefas comuns como editar arquivos
ou executar testes; consulte a
[documentação de chamadas programáticas a ferramentas](https://developers.openai.com/api/docs/guides/tools-programmatic-tool-calling/).
O provider `openai-codex` do Hermes estava habilitado e autenticado. Um teste
com `gpt-6-luna` respondeu `HERMES_CODEX_PROVIDER_OK` sem alterar o modelo
global do Hermes. Para validar a criação de arquivo com o Codex e Code Mode,
foi usada uma instalação oficial isolada em scratch, pois o host auxiliar
compatível não está instalado na instalação global do container. O executável
global não foi substituído.

Como solução provisória, o Hermes baixou e usou o executável standalone em um
diretório scratch. **Pendência futura:** persistir a correção diretamente no
container, instalando/configurando o host auxiliar compatível com Code Mode
para o Codex global. Até lá, usar a solução local via Hermes e executável
standalone baixado.
