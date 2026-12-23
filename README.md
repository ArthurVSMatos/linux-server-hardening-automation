# Linux Server Hardening Automation

![CI Status](https://github.com/ArthurVSMatos/linux-server-hardening-automation/actions/workflows/ci.yml/badge.svg)

Automação modular e idempotente em Bash para provisionamento padronizado, hardening de segurança, servidor web Nginx e rotina de backup/restore com validação de integridade em **Ubuntu Server 24.04 LTS**.

O projeto aplica práticas de Engenharia DevOps desde a camada de orquestração — garantindo reprodutibilidade, carregamento seguro de configurações, validação *Fail-Fast* antes de alterar o servidor, rollback real em alterações críticas e testes automatizados em CI.

---

## Fluxo de Execução

```mermaid
flowchart TD
    A["sudo ./install.sh"] --> B{"Root e Log 600"}
    B --> C["load_env_safe<br/>Sem source/eval, bloqueia symlinks,<br/>valida UID e chmod 600"]
    C --> D["validate_env_semantics<br/>Fail-Fast antes de alterar o SO"]
    D -->|Erro| X["Aborta sem modificar o servidor"]
    D -->|OK| M1["01-system-setup.sh<br/>Hostname, apt, pacotes, admin, sudoers e chave SSH"]
    M1 --> M2["02-security-hardening.sh<br/>UFW, OpenSSH com rollback e Fail2ban"]
    M2 --> M3["03-nginx-setup.sh<br/>Headers modernos, server_tokens off e VHost com rollback"]
    M3 --> M4["04-backup-automation.sh<br/>Backup atômico, SHA256, Restore e Cron 02:00"]
    M4 --> Z["Servidor Provisionado e Auditável"]
```
---

## Arquitetura e Módulos

O orquestrador `install.sh` carrega e valida as configurações antes de executar sequencialmente os módulos numerados em `scripts/` sob `set -euo pipefail`:

| Módulo | Responsabilidade | Principais Controles Aplicados |
| :--- | :--- | :--- |
| `install.sh` | Orquestração e segurança de entrada | Parser seguro de `.env` (sem `source`/`eval`), bloqueio de symlinks, validação de proprietário (UID), exigência de `chmod 600/400`, allowlist de variáveis, validação semântica *Fail-Fast* e log com permissão `600` em `/var/log/server-provisioning.log`. |
| `01-system-setup.sh` | Provisionamento base do sistema | Definição de hostname, atualização não-interativa (`apt`), pacotes essenciais (`nginx`, `ufw`, `fail2ban`, `htop`, etc.), criação idempotente do usuário admin, resolução de home via `getent passwd` (sem `eval`), sudo seguro por padrão (`ENABLE_SUDO_NOPASSWD=false` com reconciliação via `visudo -cf`) e injeção de chave pública Ed25519. |
| `02-security-hardening.sh` | Blindagem de acesso e rede | Firewall UFW aplicado **antes** do SSH (com `ufw --force reset` para idempotência total), hardening do OpenSSH (`/etc/ssh/sshd_config.d/99-hardening.conf` com `KbdInteractiveAuthentication no`, `sshd -t` e **rollback real** em caso de falha) e Fail2ban ajustado para Python 3.12 no Ubuntu 24.04. |
| `03-nginx-setup.sh` | Servidor Web seguro | `server_tokens off`, cabeçalhos modernos (`X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`, `Permissions-Policy`, `Content-Security-Policy`), diretório isolado (`/var/www/hardened-app`), bloqueio de arquivos ocultos (`.env`, `.git`), página de status customizada e **rollback completo** se `nginx -t` ou o reload falhar. |
| `04-backup-automation.sh` | Continuidade, retenção e restore | Backup atômico (`.tmp` → validação `tar -tzf` → `.tar.gz` + `.sha256`) de `/etc/nginx`, `/var/www/hardened-app` e `/var/log/nginx`; retenção aplicada apenas após backup validado; script operacional `/usr/local/bin/server-restore.sh`; permissões restritas (`700` no diretório, `600` nos arquivos/logs) e agendamento diário às 02:00 via `/etc/cron.d/server-backup`. |

---

## Boas Práticas de Engenharia DevSecOps

* **Idempotência Real:** Todos os módulos podem ser reexecutados múltiplas vezes no mesmo servidor produzindo o mesmo estado final — incluindo reconciliação de `sudoers`, reset limpo de regras UFW e recriação previsível de configs e cronjobs.
* **Execução Fail-Fast (`validate_env_semantics`):** Antes de modificar qualquer arquivo no servidor, o orquestrador valida o contrato de todas as variáveis:
  * `SERVER_NAME`: hostname válido conforme RFC 1123 (máx. 253 caracteres).
  * `ADMIN_USER`: padrão POSIX de usuário Linux (bloqueando `root`).
  * `SSH_PORT`: inteiro válido entre `1` e `65535`.
  * `SSH_PUBLIC_KEY`: formato válido de chave pública OpenSSH (`ssh-ed25519`, `ssh-rsa` ou `ecdsa-sha2-nistp*`).
  * `BACKUP_DIR`: caminho absoluto restrito a diretórios seguros (`/var/backups`, `/opt`, `/srv`, `/mnt`, `/backup`) e sem *path traversal* (`..`).
  * `RETENTION_DAYS`: inteiro positivo entre `1` e `365`.
* **Carregamento Seguro (`load_env_safe`):** Em vez de executar `source .env` como root, o instalador lê o arquivo como texto puro, rejeita symlinks, valida o UID proprietário, exige permissão `600/400` e exporta apenas variáveis da allowlist.
* **CI Automatizado (GitHub Actions):** Todo push ou Pull Request em `main` executa validação de sintaxe (`bash -n`), análise estática com **ShellCheck** (`--severity=warning`) e suíte de testes automatizados com **Bats** (`tests/install.bats`).

---

## Estrutura do Repositório

```text
linux-server-hardening-automation/
├── .github/
│   └── workflows/
│       └── ci.yml                  # Pipeline CI: bash -n, ShellCheck e testes Bats
├── scripts/
│   ├── 01-system-setup.sh          # Provisionamento base, usuário admin e chave SSH
│   ├── 02-security-hardening.sh    # UFW, OpenSSH com rollback e Fail2ban
│   ├── 03-nginx-setup.sh           # Nginx com headers modernos, VHost e rollback
│   └── 04-backup-automation.sh     # Backup atômico, SHA256, restore e Cron
├── tests/
│   └── install.bats                # Testes automatizados de segurança e Fail-Fast
├── .env.example                    # Modelo de variáveis de ambiente
├── .gitignore                      # Impede versionamento do .env e artefatos locais
├── install.sh                      # Orquestrador principal com camadas DevSecOps
└── README.md                       # Documentação do projeto
```

---

## Pré-requisitos

* Servidor ou VM com **Ubuntu Server 24.04 LTS**.
* Acesso SSH inicial com privilégios `sudo`.
* Par de chaves SSH Ed25519 gerado na máquina local (`ssh-keygen -t ed25519`).
* *Ambiente de laboratório:* VM Ubuntu Server 24.04 LTS no VirtualBox/Vagrant com redirecionamento de portas (`2222 -> 22` para SSH e `8080 -> 80` para HTTP).

---

## Como Usar

### 1. Clonar o repositório e configurar o `.env`

```bash
git clone [https://github.com/ArthurVSMatos/linux-server-hardening-automation.git](https://github.com/ArthurVSMatos/linux-server-hardening-automation.git)
cd linux-server-hardening-automation

cp .env.example .env
chmod 600 .env
```

Edite o `.env` com os dados do seu ambiente:

```dotenv
SERVER_NAME="srv-web-prod-01"
ADMIN_USER="devopsadmin"
SSH_PORT="22"
SSH_PUBLIC_KEY="ssh-ed25519 AAAA... seu-email@exemplo.com"
BACKUP_DIR="/var/backups/nginx"
RETENTION_DAYS="7"
```

### 2. Enviar para o servidor e executar o provisionamento

```bash
rsync -avz --exclude='.git' -e "ssh -p 2222" ./ usuario@127.0.0.1:~/linux-server-hardening-automation/
ssh -p 2222 -t usuario@127.0.0.1 "cd ~/linux-server-hardening-automation && sudo ./install.sh"
```

---

## Testes Locais (Lint & Bats)

Para rodar a mesma suíte do GitHub Actions localmente antes de enviar commits:

```bash
sudo apt-get update && sudo apt-get install -y shellcheck bats

# Análise estática
shellcheck -x --severity=warning install.sh scripts/*.sh

# Testes automatizados de segurança e Fail-Fast
bats --tap tests/install.bats
```

---

## Validação Pós-Provisionamento

Após a execução na VM, valide os controles aplicados:

```bash
# 1. Acesso SSH com usuário administrador e chave Ed25519
ssh -p 2222 devopsadmin@127.0.0.1

# 2. Firewall UFW e proteção contra força bruta
sudo ufw status verbose
sudo fail2ban-client status sshd

# 3. Servidor Web e cabeçalhos de segurança
curl -I [http://127.0.0.1:8080](http://127.0.0.1:8080)

# 4. Integridade do backup (SHA256 + tar) e agendamento no Cron
sudo ls -la /var/backups/nginx
sudo sha256sum -c /var/backups/nginx/backup-*.tar.gz.sha256
cat /etc/cron.d/server-backup

# 5. Teste de restauração (Restore)
sudo /usr/local/bin/server-restore.sh /var/backups/nginx/backup-<NOME>.tar.gz
```

---

## Evidências de Execução

> *(Adicione aqui os prints salvos na pasta `docs/` após rodar o provisionamento na VM)*
>
> * **Status do Firewall (`ufw status verbose`):** `![UFW Status](docs/ufw-status.png)`
> * **Nginx respondendo (`curl -I` / navegador):** `![Nginx Response](docs/nginx-response.png)`
> * **Segunda execução consecutiva (Idempotência):** `![Idempotency](docs/idempotency.png)`

---

## Limitações Conhecidas

* Projetado e testado especificamente para **Ubuntu Server 24.04 LTS** (não suporta distribuições baseadas em RPM/Rocky Linux sem adaptação de gerenciador de pacotes e firewall).
* O Nginx é provisionado em HTTP (porta 80); ambientes públicos de produção exigem terminação TLS/HTTPS (ex.: Certbot/Let's Encrypt com domínio válido).
* Os backups são armazenados localmente no servidor; em produção devem ser replicados para armazenamento externo (ex.: S3, rsync remoto ou object storage).

---

## Roadmap

* [x] Proteção contra symlinks e validação de ownership nos arquivos `.env` e `.env.example`.
* [x] Criação explícita dos arquivos de log com permissão restrita (`chmod 600`).
* [x] Pipeline de CI com GitHub Actions + ShellCheck + testes automatizados com Bats.
* [x] Rollback real para OpenSSH e Nginx + rotina operacional de restore com checksum SHA256.
* [ ] Configuração de HTTPS/TLS no Nginx (Let's Encrypt).
* [ ] Script de healthcheck e auditoria automatizada dos serviços.
