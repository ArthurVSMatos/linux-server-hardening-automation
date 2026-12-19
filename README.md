# Linux Server Hardening Automation

Automação modular e idempotente em Bash para provisionamento padronizado, configuração de servidor web, *hardening* e rotina de backup em **Ubuntu Server 24.04 LTS**.

O projeto aplica boas práticas de **Engenharia DevOps** desde a camada de orquestração — garantindo reprodutibilidade, carregamento seguro de configurações, validação *Fail-Fast* antes de alterar o servidor e execução idempotente de ponta a ponta.

---
## Objetivos e Aprendizados

### Objetivos do Projeto
- **Substituir configurações manuais por automação reproduzível:** transformar o setup completo de um servidor Linux (usuários, SSH, firewall, servidor web e backups) em um fluxo único, versionado e padronizado.
- **Construir scripts seguros para produção:** garantir que o provisionamento possa ser reexecutado sem quebrar o ambiente (*idempotência*) e que falhe antes de alterar o sistema caso haja parâmetros inválidos (*Fail-Fast*).
- **Simular um fluxo real de Engenharia DevOps:** desenvolver localmente, sincronizar via SSH/Rsync, validar em uma VM isolada (Ubuntu Server 24.04 LTS) e versionar evoluções com Git.

### Principais Aprendizados
- **Orquestração modular em Bash:** estruturar um instalador (`install.sh`) que descobre e executa módulos numerados sequencialmente com `set -euo pipefail`, facilitando manutenção e extensão.
- **Idempotência na prática:** escrever rotinas de criação de usuário, regras de firewall, arquivos de configuração e agendamento no Cron que produzem o mesmo estado final em múltiplas execuções.
- **Validação de entrada e carregamento seguro de configuração:** entender a diferença entre validação de presença e validação semântica, além dos riscos de usar `source .env` como `root`, implementando um parser próprio com *allowlist* e checagem de permissões (`chmod 600`).
- **Troubleshooting em ambientes reais:** diagnosticar e corrigir incompatibilidades de ambiente (como o ajuste do Fail2ban no Ubuntu 24.04 com Python 3.12) e validar serviços antes de aplicá-los (ex.: `sshd -t` e `nginx -t`).
- **Automação operacional e observabilidade:** centralizar logs de provisionamento (`/var/log/server-provisioning.log`), automatizar backups compactados com política de retenção no Cron e validar a integridade dos arquivos gerados.
## Arquitetura e Módulos

O orquestrador `install.sh` carrega e valida as configurações antes de executar os módulos numerados em `scripts/` de forma sequencial (`set -euo pipefail`):

| Módulo | Responsabilidade | Principais Controles Aplicados |
| :--- | :--- | :--- |
| **`install.sh`** | Orquestração e segurança de entrada | Parser seguro de `.env` (sem `source`/`eval`), exigência de `chmod 600`, *allowlist* de variáveis, validação semântica *Fail-Fast* e log em `/var/log/server-provisioning.log`. |
| **`01-system-setup.sh`** | Provisionamento base do sistema | Definição de hostname, atualização não-interativa (`apt`), pacotes essenciais, criação idempotente do usuário administrador, `sudoers` isolado (`/etc/sudoers.d/90-devopsadmin-nopasswd`) e injeção de chave pública Ed25519. |
| **`02-security-hardening.sh`** | Blindagem de acesso e rede | Hardening do OpenSSH (`/etc/ssh/sshd_config.d/99-hardening.conf`), autenticação exclusiva por chave, restrição por usuário (`AllowUsers`), validação prévia com `sshd -t`, firewall **UFW** e proteção contra força bruta com **Fail2ban** (ajustado para Python 3.12). |
| **`03-nginx-setup.sh`** | Servidor Web seguro | Nginx com `server_tokens off`, cabeçalhos HTTP de segurança, diretório web isolado (`/var/www/hardened-app`), bloqueio de arquivos ocultos (`.env`, `.git`, etc.) e página de status customizada. |
| **`04-backup-automation.sh`** | Continuidade e retenção | Script operacional `/usr/local/bin/server-backup.sh` compactando `/etc/nginx` e `/var/www/hardened-app` em `.tar.gz`, permissões restritas (`700` no diretório, `600` nos arquivos), política de retenção por dias e agendamento via `/etc/cron.d/server-backup` às `02:00`. |

---

## Boas Práticas de Engenharia DevOps

- **Idempotência:** Todos os módulos podem ser reexecutados múltiplas vezes no mesmo servidor sem duplicar regras, usuários ou configurações.
- **Execução *Fail-Fast* (`validate_env_semantics`):** Antes de modificar qualquer arquivo no servidor, o orquestrador valida o contrato de todas as variáveis de ambiente:
  - `SERVER_NAME`: 
  - `ADMIN_USER`: padrão POSIX de usuário Linux (bloqueando `root`).
  - `SSH_PORT`: inteiro válido entre `1` e `65535`.
  - `SSH_PUBLIC_KEY`: formato válido de chave pública OpenSSH (`ssh-ed25519`, `ssh-rsa` ou `ecdsa-sha2-nistp*`).
  - `BACKUP_DIR`: caminho absoluto restrito a diretórios seguros (`/var/backups`, `/opt`, `/srv`, `/mnt`, `/backup`) e sem *path traversal* (`..`).
  - `RETENTION_DAYS`: inteiro positivo entre `1` e `365`.
- **Carregamento Seguro de Configuração (`load_env_safe`):** Em vez de executar `source .env` como `root`, o instalador lê o arquivo como texto puro, exige permissão `600`/`400` e exporta apenas variáveis da *allowlist*, evitando efeitos colaterais e sobrescrita de variáveis de ambiente do sistema.
- **Observabilidade de Provisionamento:** Toda a execução é exibida no terminal e persistida em `/var/log/server-provisioning.log` para auditoria e troubleshooting.

---

## 📁 Estrutura do Repositório

``` 
linux-server-hardening-automation/
├── .env.example                    # Modelo de variáveis de ambiente
├── .gitignore                      # Impede o versionamento do .env e artefatos locais
├── install.sh                      # Orquestrador principal com camadas DevSecOps
├── README.md                       # Documentação e guia de uso do projeto
└── scripts/
    ├── 01-system-setup.sh          # Provisionamento base, usuário admin e chave SSH
    ├── 02-security-hardening.sh    # Hardening do OpenSSH, firewall UFW e Fail2ban
    ├── 03-nginx-setup.sh           # Nginx com cabeçalhos de segurança e diretório isolado
    └── 04-backup-automation.sh     # Backup compactado, política de retenção e Cron 
  ```   

## Pré-requisitos
Servidor ou VM com Ubuntu Server 24.04 LTS.

Acesso SSH inicial com privilégios sudo.

Par de chaves SSH Ed25519 gerado na máquina local (ssh-keygen -t ed25519).

Ambiente de laboratório utilizado: VM Ubuntu Server 24.04 LTS no VirtualBox com rede NAT e redirecionamento de portas (2222 -> 22 para SSH e 8080 -> 80 para HTTP).

## Como Usar
 ### 1. Clonar o repositório e configurar o .env
``` Bash
git clone [https://github.com/SEU_USUARIO/linux-server-hardening-automation.git](https://github.com/SEU_USUARIO/linux-server-hardening-automation.git)
cd linux-server-hardening-automation

cp .env.example .env
chmod 600 .env
#Edite o arquivo .env com os dados do seu ambiente:

Snippet de código
SERVER_NAME="srv-web-prod-01"
ADMIN_USER="devopsadmin"
SSH_PORT="22"
SSH_PUBLIC_KEY="ssh-ed25519 AAAA... seu-email@exemplo.com"
BACKUP_DIR="/var/backups/nginx"
RETENTION_DAYS="7"
``` 
### 2. Enviar para o servidor e executar o provisionamento
``` 
Bash
rsync -avz --exclude='.git' -e "ssh -p 2222" ./ usuario@127.0.0.1:~/linux-server-hardening-automation/
ssh -p 2222 -t usuario@127.0.0.1 "cd ~/linux-server-hardening-automation && sudo ./install.sh"
Validação Pós-Provisionamento
Após a execução, confirme os serviços e controles no servidor:
``` 
``` 

Bash
# Acesso SSH com o usuário administrador e chave Ed25519
ssh -p 2222 devopsadmin@127.0.0.1

# Firewall e proteção contra força bruta
sudo ufw status verbose
sudo fail2ban-client status sshd

# Servidor Web e cabeçalhos de segurança
curl -I [http://127.0.0.1:8080](http://127.0.0.1:8080)

# Integridade do backup e agendamento no Cron
sudo ls -la /var/backups/nginx
sudo bash -c 'tar -tzf $(ls -t /var/backups/nginx/backup-*.tar.gz | head -n 1) | head -n 20'
cat /etc/cron.d/server-backup
``` 
# Roadmap
[ ] Proteção contra symlinks e validação de ownership nos arquivos .env e .env.example.

[ ] Criação explícita do arquivo de log com permissão restrita (chmod 600).

[ ] Pipeline de CI com GitHub Actions + ShellCheck para análise estática dos scripts.

[ ] Configuração de HTTPS/TLS no Nginx.

[ ] Script de healthcheck e auditoria automatizada dos serviços.
