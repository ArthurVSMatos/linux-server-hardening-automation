# Linux Server Hardening Automation

![CI Status](https://github.com/ArthurVSMatos/linux-server-hardening-automation/actions/workflows/ci.yml/badge.svg)

Automação modular e idempotente em Bash para provisionamento padronizado, configuração de servidor web Nginx, segurança base e rotina de backup/restore em **Ubuntu Server 24.04 LTS**.

O projeto aplica práticas de **Engenharia DevOps** de ponta a ponta — garantindo ambientes reproduzíveis, validação *Fail-Fast* antes de alterar o servidor, rollback automatizado em serviços críticos, observabilidade via logs, auditoria de saúde e pipeline de CI para qualidade de código e testes automatizados.

---

## Fluxo de Execução

```mermaid
flowchart TD
    A["sudo ./install.sh"] --> B{"Root e Log 600"}
    B --> C["load_env_safe<br/>Leitura segura do .env sem source/eval,<br/>valida UID, symlinks e chmod 600"]
    C --> D["validate_env_semantics<br/>Fail-Fast antes de alterar o SO"]
    D -->|Erro| X["Aborta sem modificar o servidor"]
    D -->|OK| M1["01-system-setup.sh<br/>Hostname, apt, pacotes, admin, sudoers e chave SSH"]
    M1 --> M2["02-security-hardening.sh<br/>UFW, OpenSSH com rollback e Fail2ban"]
    M2 --> M3["03-nginx-setup.sh<br/>Nginx, headers, VHost e rollback"]
    M3 --> M4["04-backup-automation.sh<br/>Backup atômico, SHA256, Restore e Cron 02:00"]
    M4 --> M5["05-healthcheck-audit.sh<br/>Auditoria de serviços, UFW, SSH, Fail2ban, Nginx, backup e disco"]
    M5 --> Z["Servidor Provisionado, Auditado e Pronto para Operação"]
```

---

## Arquitetura e Módulos

O orquestrador `install.sh` carrega e valida as configurações antes de executar sequencialmente os módulos numerados em `scripts/` sob `set -euo pipefail`, além de contar com o script `05-healthcheck-audit.sh` para auditoria contínua e validação de saúde do host:

| Módulo | Responsabilidade | Principais Controles Aplicados |
| :--- | :--- | :--- |
| `install.sh` | Orquestração e validação de entrada | Parser próprio de `.env` (sem `source`/`eval`), bloqueio de symlinks, validação de proprietário (UID), exigência de `chmod 600/400`, allowlist de variáveis, validação semântica *Fail-Fast* e log centralizado em `/var/log/server-provisioning.log` (`chmod 600`). |
| `01-system-setup.sh` | Provisionamento base do sistema | Definição de hostname, atualização não-interativa (`apt`), pacotes essenciais (`nginx`, `ufw`, `fail2ban`, `htop`, etc.), criação idempotente do usuário admin, resolução de home via `getent passwd` (sem `eval`), sudo configurável (`ENABLE_SUDO_NOPASSWD=false` com validação `visudo -cf`) e injeção de chave pública Ed25519. |
| `02-security-hardening.sh` | Acesso remoto e rede | Firewall UFW aplicado antes do SSH (com `ufw --force reset` para idempotência total), configuração do OpenSSH (`/etc/ssh/sshd_config.d/99-hardening.conf` com `sshd -t` e rollback real em caso de falha) e Fail2ban ajustado para Python 3.12 no Ubuntu 24.04. |
| `03-nginx-setup.sh` | Servidor Web | `server_tokens off`, cabeçalhos HTTP modernos (`X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`, `Permissions-Policy`, `Content-Security-Policy`), diretório isolado (`/var/www/hardened-app`), bloqueio de arquivos ocultos (`.env`, `.git`), página de status customizada e rollback completo se `nginx -t` ou o reload falhar. |
| `04-backup-automation.sh` | Continuidade, retenção e restore | Backup atômico (`.tmp` -> validação `tar -tzf` -> `.tar.gz` + `.sha256`) de `/etc/nginx`, `/var/www/hardened-app` e `/var/log/nginx`; retenção aplicada apenas após backup validado; script operacional `/usr/local/bin/server-restore.sh`; permissões restritas (`700` no diretório, `600` nos arquivos/logs) e agendamento diário às 02:00 via `/etc/cron.d/server-backup`. |
| `05-healthcheck-audit.sh` | Auditoria e healthcheck operacional | Verificação de usuário admin, estado dos serviços (`ufw`, `fail2ban`, `nginx`), status e regras do UFW (`22/tcp`, `80/tcp`, `443/tcp`), validação `sshd -t`, jail `sshd` do Fail2ban, sintaxe e HTTP local do Nginx, integridade SHA-256 do último backup e uso de disco (`/`) com thresholds `WARN`/`CRIT` e exit code `0`/`1`. |

---

## Práticas de Engenharia DevOps Aplicadas

- **Idempotência Real:** Todos os módulos podem ser reexecutados múltiplas vezes no mesmo servidor produzindo o mesmo estado final — incluindo reconciliação de `sudoers`, reset limpo de regras UFW e recriação previsível de configs e cronjobs.
- **Confiabilidade e Rollback:** Alterações críticas em OpenSSH e Nginx são validadas antes da aplicação (`sshd -t`, `nginx -t`, `visudo -cf`) e contam com restauração automática da configuração anterior em caso de falha, evitando indisponibilidade ou perda de acesso ao servidor.
- **Execução Fail-Fast (`validate_env_semantics`):** Antes de modificar qualquer recurso no servidor, o orquestrador valida o contrato de todas as variáveis de ambiente:
  - `SERVER_NAME`: hostname válido conforme RFC 1123 (máx. 253 caracteres).
  - `ADMIN_USER`: padrão POSIX de usuário Linux (bloqueando `root`).
  - `SSH_PORT`: inteiro válido entre `1` e `65535`.
  - `SSH_PUBLIC_KEY`: formato válido de chave pública OpenSSH (`ssh-ed25519`, `ssh-rsa` ou `ecdsa-sha2-nistp*`).
  - `BACKUP_DIR`: caminho absoluto restrito a diretórios seguros (`/var/backups`, `/opt`, `/srv`, `/mnt`, `/backup`) e sem *path traversal* (`..`).
  - `RETENTION_DAYS`: inteiro positivo entre `1` e `365`.
- **Carregamento Seguro de Configuração (`load_env_safe`):** Em vez de executar `source .env` como root, o instalador lê o arquivo como texto puro, rejeita symlinks, valida o UID proprietário, exige permissão `600/400` e exporta apenas variáveis da allowlist.
- **Integração Contínua (GitHub Actions):** Todo push ou Pull Request em `main` executa validação de sintaxe (`bash -n`), análise estática com **ShellCheck** (`--severity=warning`) e testes automatizados com **Bats** (`tests/install.bats` e `tests/healthcheck.bats`), com fixtures `.tar.gz` reais e validação de integridade SHA-256.

---

## Estrutura do Repositório

```text
linux-server-hardening-automation/
├── .github/
│   └── workflows/
│       └── ci.yml                  # Pipeline CI: bash -n, ShellCheck e testes Bats
├── docs/
│   ├── OPERACAO-E-RESTAURACAO.md   # Guia operacional, restore e troubleshooting
│   ├── ufw-status.png              # Evidência do status do firewall UFW
│   ├── nginx-response.png          # Evidência da resposta HTTP do Nginx
│   └── idempotency.png             # Evidência de execução idempotente
├── scripts/
│   ├── 01-system-setup.sh          # Provisionamento base, usuário admin e chave SSH
│   ├── 02-security-hardening.sh    # UFW, OpenSSH com rollback e Fail2ban
│   ├── 03-nginx-setup.sh           # Nginx, VHost, cabeçalhos e rollback
│   ├── 04-backup-automation.sh     # Backup atômico, SHA256, restore e Cron
│   └── 05-healthcheck-audit.sh     # Auditoria e healthcheck de serviços e backup
├── tests/
│   ├── install.bats                # Testes automatizados de validação e Fail-Fast
│   └── healthcheck.bats            # Testes automatizados de healthcheck, backup e alertas
├── .env.example                    # Modelo de variáveis de ambiente
├── .gitignore                      # Impede versionamento do .env e artefatos locais
├── install.sh                      # Orquestrador principal do provisionamento
└── README.md                       # Documentação principal do projeto
```

---

## Pré-requisitos

- Servidor ou VM com **Ubuntu Server 24.04 LTS**.
- Acesso SSH inicial com privilégios `sudo`.
- Par de chaves SSH Ed25519 gerado na máquina local (`ssh-keygen -t ed25519`).
- Ambiente de laboratório: VM Ubuntu Server 24.04 LTS no VirtualBox/Vagrant com redirecionamento de portas (`2222 -> 22` para SSH e `8080 -> 80` para HTTP).

---

## Como Usar

### 1. Clonar o repositório e configurar o `.env`

```bash
git clone https://github.com/ArthurVSMatos/linux-server-hardening-automation.git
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

# Validação de sintaxe
bash -n install.sh && for s in scripts/*.sh; do bash -n "$s"; done

# Análise estática
shellcheck -x --severity=warning install.sh scripts/*.sh tests/*.bats

# Testes automatizados de validação, Fail-Fast e healthcheck (14 testes)
bats --tap tests/install.bats tests/healthcheck.bats
```

---

## Validação Pós-Provisionamento

Após a execução na VM, valide os serviços e controles operacionais:

```bash
# 1. Acesso SSH com usuário administrador e chave Ed25519
ssh -p 2222 devopsadmin@127.0.0.1

# 2. Firewall UFW e Fail2ban
sudo ufw status verbose
sudo fail2ban-client status sshd

# 3. Servidor Web e cabeçalhos HTTP
curl -I http://127.0.0.1:8080

# 4. Integridade do backup (SHA256 + tar) e agendamento no Cron
sudo ls -la /var/backups/nginx
sudo sha256sum -c /var/backups/nginx/backup-*.tar.gz.sha256
cat /etc/cron.d/server-backup

# 5. Teste de restauração (Restore)
sudo /usr/local/bin/server-restore.sh /var/backups/nginx/backup-<NOME>.tar.gz
```

Para o passo a passo completo de operação, restauração e troubleshooting, consulte `docs/OPERACAO-E-RESTAURACAO.md`.

---

## Validação de Idempotência e Convergência (`srv-web-prod-01`)

A idempotência do pipeline foi comprovada na prática executando `sudo ./install.sh` duas vezes consecutivas no servidor `srv-web-prod-01`, validando restauração via `/usr/local/bin/server-restore.sh` e conferindo o estado final após a re-execução:

- **Re-execução sem falhas:** ambas as rodadas concluíram com sucesso, reaproveitando pacotes já instalados, preservando a política de `sudo` e mantendo o acesso e os serviços ativos.
- **Sem duplicação de estado:** o arquivo `/home/devopsadmin/.ssh/authorized_keys` permaneceu com `1` linha e as regras do `ufw` (`22/tcp`, `80/tcp` e `443/tcp` em IPv4 e IPv6) permaneceram consistentes sem duplicatas.
- **Auditoria pós-convergência:** `sudo /usr/local/bin/server-audit.sh` retornou `15 OK | 0 WARN | 0 CRIT`, confirmando serviços ativos, configuração válida do OpenSSH (`sshd -t`), jail `sshd` ativa no Fail2ban, resposta local HTTP `200` no Nginx, integridade SHA-256 do backup mais recente e uso de disco em `16%` em `/`.

---

## Evidências de Execução

**Status do Firewall (`ufw status verbose`):**

![UFW Status](docs/ufw-status.png)

**Nginx respondendo (`curl -I` / navegador):**

![Nginx Response](docs/nginx-response.png)

**Segunda execução consecutiva (Idempotência):**

![Idempotency](docs/idempotency.png)

---

## Auditoria, Healthcheck e Testes Automatizados

O repositório conta com o script `scripts/05-healthcheck-audit.sh` (instalado em `/usr/local/bin/server-audit.sh`) para auditar serviços críticos (`ufw`, `fail2ban`, `nginx`), regras de firewall (`22/tcp`, `80/tcp`, `443/tcp`), sintaxe do OpenSSH (`sshd -t`), jail `sshd` do Fail2ban, resposta HTTP local do Nginx, integridade SHA-256 e estrutura do último backup em `/var/backups/nginx` e uso de disco (`/`).

### Executar auditoria no servidor (`srv-web-prod-01`)

```bash
scp -P 2222 scripts/05-healthcheck-audit.sh devopsadmin@127.0.0.1:~/05-healthcheck-audit.sh
ssh -p 2222 devopsadmin@127.0.0.1 "sudo install -o root -g root -m 0750 ~/05-healthcheck-audit.sh /usr/local/bin/server-audit.sh && rm -f ~/05-healthcheck-audit.sh && sudo /usr/local/bin/server-audit.sh"
```

- Retorna **exit `0`** quando não há falhas críticas (`CRIT == 0`), mesmo que existam avisos (`WARN`), e **exit `1`** quando algum item crítico falha (`CRIT > 0`).

### Rodar lint e suíte de testes local (Bats + ShellCheck)

```bash
bash -n install.sh && for s in scripts/*.sh; do bash -n "$s"; done
shellcheck -x --severity=warning install.sh scripts/*.sh tests/*.bats
bats --tap tests/install.bats tests/healthcheck.bats
```

Na suíte `tests/healthcheck.bats`, os cenários de backup geram arquivos `.tar.gz` reais no `setup()` e produzem um `.tar.gz` estruturalmente válido com conteúdo alterado no teste de falha de checksum SHA-256 para que a validação de integridade (`sha256sum -c`) seja testada de ponta a ponta. Essas mesmas verificações rodam automaticamente no workflow em `.github/workflows/ci.yml`.

---

## Limitações Conhecidas

- Projetado e testado especificamente para **Ubuntu Server 24.04 LTS** (não suporta distribuições baseadas em RPM/Rocky Linux sem adaptação de gerenciador de pacotes e firewall).
- O Nginx é provisionado em HTTP (porta 80); ambientes públicos de produção exigem terminação TLS/HTTPS (ex.: Certbot/Let's Encrypt com domínio válido).
- Os backups são armazenados localmente no servidor; em produção devem ser replicados para armazenamento externo (ex.: S3, rsync remoto ou object storage).

---

## Roadmap

- [x] Proteção contra symlinks e validação de ownership nos arquivos `.env` e `.env.example`.
- [x] Criação explícita dos arquivos de log com permissão restrita (`chmod 600`).
- [x] Pipeline de CI com GitHub Actions + ShellCheck + testes automatizados com Bats (`install.bats` e `healthcheck.bats`).
- [x] Rollback real para OpenSSH e Nginx + rotina operacional de restore com checksum SHA256.
- [x] Script de healthcheck e auditoria automatizada de serviços e segurança (`05-healthcheck-audit.sh`).
- [ ] Configuração automatizada de HTTPS/TLS no Nginx (Let's Encrypt / Certbot).
- [ ] Replicação remota de backups fora do host de origem.
