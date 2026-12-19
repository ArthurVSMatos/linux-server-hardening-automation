#!/usr/bin/env bash
set -euo pipefail

# O install.sh é o orquestrador do provisionamento.

# Garante que o script seja executado como root
if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Execute este script como root: sudo ./install.sh"
  exit 1
fi

# O Bash executa os comandos dentro de $(...), captura a saída e atribui o resultado à variável.
# Isso permite que o instalador encontre seus arquivos independentemente de onde foi chamado.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Essa variável define onde serão registrados os logs do provisionamento.
LOG_FILE="/var/log/server-provisioning.log"

#-------------------------SEC: PARSER SEGURO DO .ENV-------------------------#
load_env_safe() {
  local env_file="$1"
  local enforce_perms="${2:-true}"

  # 1. Impede leitura do .env real se for gravável/legível por grupo ou outros (exige 600 ou 400)
  if [[ "$enforce_perms" == "true" ]]; then
    local perms
    perms=$(stat -c "%a" "$env_file")
    if [[ "$perms" != "600" && "$perms" != "400" ]]; then
      echo "[ERRO] Permissões inseguras em ${env_file} (${perms}). Execute: chmod 600 ${env_file}"
      exit 1
    fi
  fi

  # 2. Allowlist estrita das variáveis aceitas pelo projeto (usando SSH_PUBLIC_KEY)
  local allowed_keys="SERVER_NAME ADMIN_USER SSH_PORT SSH_PUBLIC_KEY BACKUP_DIR RETENTION_DAYS"

  # 3. Parser puro (trata tudo como string literal, nunca executa código)
  while IFS='=' read -r key value || [[ -n "$key" ]]; do
    # Ignora linhas vazias e comentários
    [[ -z "$key" || "$key" =~ ^[[:space:]]*# ]] && continue

    # Remove espaços em volta da chave
    key="${key#"${key%%[![:space:]]*}"}"
    key="${key%"${key##*[![:space:]]}"}"

    # Valida se a chave está na allowlist
    if [[ ! " ${allowed_keys} " =~ " ${key} " ]]; then
      echo "[ERRO] Variável não permitida em ${env_file}: '${key}'"
      exit 1
    fi

    # Remove espaços e aspas externas do valor sem usar eval
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    value="${value#\"}" ; value="${value%\"}"
    value="${value#\'}" ; value="${value%\'}"

    export "${key}=${value}"
  done < "$env_file"
}

#-------------------------SEMANTIC VALIDATION-------------------------#
validate_env_semantics() {
  local errors=0

  # 1. SERVER_NAME (RFC 1123 hostname, máx 253 caracteres)
  if [[ -z "${SERVER_NAME:-}" || ${#SERVER_NAME} -gt 253 || ! "$SERVER_NAME" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$ ]]; then
    echo "[ERRO] SERVER_NAME inválido: '${SERVER_NAME:-}' (deve seguir RFC 1123, ex: srv-web-prod-01)."
    errors=$((errors + 1))
  fi

  # 2. ADMIN_USER (padrão Linux, não pode ser root)
  if [[ -z "${ADMIN_USER:-}" || "$ADMIN_USER" == "root" || ! "$ADMIN_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
    echo "[ERRO] ADMIN_USER inválido: '${ADMIN_USER:-}' (use letras minúsculas, números, _ ou -, exceto root)."
    errors=$((errors + 1))
  fi

  # 3. SSH_PORT (inteiro entre 1 e 65535)
  if [[ ! "${SSH_PORT:-}" =~ ^[0-9]+$ ]] || (( 10#${SSH_PORT} < 1 || 10#${SSH_PORT} > 65535 )); then
    echo "[ERRO] SSH_PORT inválido: '${SSH_PORT:-}' (deve ser um número inteiro entre 1 e 65535)."
    errors=$((errors + 1))
  fi

  # 4. SSH_PUBLIC_KEY (chave pública OpenSSH válida)
  if [[ ! "${SSH_PUBLIC_KEY:-}" =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521))[[:space:]]+[A-Za-z0-9+/=]+([[:space:]]+.*)?$ ]]; then
    echo "[ERRO] SSH_PUBLIC_KEY inválida (deve iniciar com ssh-ed25519, ssh-rsa ou ecdsa-sha2-nistp*)."
    errors=$((errors + 1))
  fi

  # 5. BACKUP_DIR (caminho absoluto seguro, sem '..' e fora de diretórios críticos do SO)
  if [[ -z "${BACKUP_DIR:-}" || "$BACKUP_DIR" == *".."* || ! "$BACKUP_DIR" =~ ^/(var/backups|opt|srv|mnt|backup)/[a-zA-Z0-9._/-]+$ ]]; then
    echo "[ERRO] BACKUP_DIR inválido ou inseguro: '${BACKUP_DIR:-}' (use subdiretório de /var/backups, /opt, /srv, /mnt ou /backup)."
    errors=$((errors + 1))
  fi

  # 6. RETENTION_DAYS (inteiro positivo entre 1 e 365)
  if [[ ! "${RETENTION_DAYS:-}" =~ ^[0-9]+$ ]] || (( 10#${RETENTION_DAYS} < 1 || 10#${RETENTION_DAYS} > 365 )); then
    echo "[ERRO] RETENTION_DAYS inválido: '${RETENTION_DAYS:-}' (deve ser um inteiro entre 1 e 365)."
    errors=$((errors + 1))
  fi

  if (( errors > 0 )); then
    echo "[ABORTADO] ${errors} erro(s) de validação semântica encontrado(s). Nenhum módulo foi executado."
    exit 1
  fi

  echo "[OK] Todas as variáveis passaram na validação semântica."
}

#-------------------------ORQUESTRAÇÃO PRINCIPAL-------------------------#
main() {
  # 1. Carrega padrões de .env.example (sem exigir chmod 600)
  if [[ -f "${SCRIPT_DIR}/.env.example" ]]; then
    load_env_safe "${SCRIPT_DIR}/.env.example" "false"
  fi

  # 2. Sobrescreve com variáveis locais do .env (exigindo chmod 600)
  if [[ -f "${SCRIPT_DIR}/.env" ]]; then
    load_env_safe "${SCRIPT_DIR}/.env" "true"
  fi

  # 3. Validação semântica (Fail-Fast antes de rodar qualquer módulo)
  validate_env_semantics

  echo "========================================================"
  echo " Iniciando Provisionamento Automatizado - $(date '+%Y-%m-%d %H:%M:%S')"
  echo " Servidor alvo: ${SERVER_NAME} | Admin: ${ADMIN_USER}"
  echo "========================================================"

  for script in "${SCRIPT_DIR}"/scripts/[0-9][0-9]-*.sh; do
    # Por que usar essa abordagem? Porque o instalador não precisa ter cada módulo escrito manualmente no código.
    if [[ -f "$script" ]]; then
      echo ""
      echo ">>> Executando módulo: $(basename "$script")"
      bash "$script"
    fi
  done

  echo ""
  echo "========================================================"
  echo " Provisionamento concluído com sucesso!"
  echo " Logs salvos em: ${LOG_FILE}"
  echo "========================================================"
}

# Executa exibindo no terminal e gravando no arquivo de log
# 2>&1 significa: redirecione o fluxo de erro para o mesmo destino atual da saída padrão.
main "$@" 2>&1 | tee -a "$LOG_FILE"
