#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# install.sh - Orquestrador de Provisionamento e Hardening Linux
# ==============================================================================
# Responsabilidades:
#   1. Garantir execução privilegiada (root).
#   2. Carregar variáveis de .env.example e .env de forma segura (sem source/eval).
#   3. Validar semanticamente todas as configurações (Fail-Fast).
#   4. Executar sequencialmente os módulos numerados em scripts/.
#   5. Registrar toda a saída em log preservando o histórico com permissão 600.
# ==============================================================================

# Garante que o script seja executado como root
if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Execute este script como root: sudo ./install.sh"
  exit 1
fi

# Resolve o diretório absoluto do script independentemente de onde foi chamado
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Arquivo centralizado de logs do provisionamento
LOG_FILE="/var/log/server-provisioning.log"

ensure_log_file() {
  local log_file="$1"
  local log_dir
  log_dir="$(dirname "$log_file")"

  install -d -m 0750 -o root -g root "$log_dir"
  if [[ ! -e "$log_file" ]]; then
    touch "$log_file"
  fi
  chown root:root "$log_file"
  chmod 0600 "$log_file"
}

#-------------------------SEC: PARSER SEGURO DO .ENV-------------------------#
load_env_safe() {
  local env_file="$1"
  local enforce_perms="${2:-true}"

  # 1. Bloqueia symlinks e garante que seja um arquivo regular (evita symlink attacks)
  if [[ -L "$env_file" || ! -f "$env_file" ]]; then
    echo "[ERRO] ${env_file} não pode ser symlink e deve ser um arquivo regular."
    exit 1
  fi

  # 2. Valida o proprietário do arquivo (aceita apenas root ou o usuário que invocou o sudo)
  local owner_uid
  owner_uid=$(stat -c "%u" "$env_file")
  if [[ "$owner_uid" -ne 0 && "$owner_uid" -ne "${SUDO_UID:-0}" ]]; then
    echo "[ERRO] Proprietário inválido em ${env_file} (UID: ${owner_uid}). O arquivo deve pertencer ao root ou ao usuário do sudo."
    exit 1
  fi

  # 3. Exige permissão restrita (600 ou 400) para o .env real
  if [[ "$enforce_perms" == "true" ]]; then
    local perms
    perms=$(stat -c "%a" "$env_file")
    if [[ "$perms" != "600" && "$perms" != "400" ]]; then
      echo "[ERRO] Permissões inseguras em ${env_file} (${perms}). Execute: chmod 600 ${env_file}"
      exit 1
    fi
  fi

  # 4. Allowlist estrita das variáveis aceitas pelo projeto
  local allowed_keys="SERVER_NAME ADMIN_USER SSH_PORT SSH_PUBLIC_KEY BACKUP_DIR RETENTION_DAYS"

  # 5. Parser puro: lê chave=valor como string literal, sem executar código (sem source/eval)
  while IFS='=' read -r key value || [[ -n "$key" ]]; do
    # Remove possível retorno de carro (\r) caso o arquivo tenha sido editado no Windows
    key="${key%$'\r'}"
    value="${value%$'\r'}"

    # Ignora linhas vazias e comentários
    [[ -z "$key" || "$key" =~ ^[[:space:]]*# ]] && continue

    # Remove espaços em branco nas extremidades da chave
    key="${key#"${key%%[![:space:]]*}"}"
    key="${key%"${key##*[![:space:]]}"}"

    # Verifica se a chave pertence à allowlist (compatível com ShellCheck)
    if [[ " ${allowed_keys} " != *" ${key} "* ]]; then
      echo "[ERRO] Variável não permitida em ${env_file}: '${key}'"
      exit 1
    fi

    # Remove espaços em volta do valor e retira aspas simples ou duplas externas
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

  # 1. SERVER_NAME (hostname válido pela RFC 1123, máximo 253 caracteres)
  if [[ -z "${SERVER_NAME:-}" || ${#SERVER_NAME} -gt 253 || ! "$SERVER_NAME" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$ ]]; then
    echo "[ERRO] SERVER_NAME inválido: '${SERVER_NAME:-}' (deve seguir RFC 1123, ex: srv-web-prod-01)."
    errors=$((errors + 1))
  fi

  # 2. ADMIN_USER (padrão POSIX de usuário Linux, bloqueando root)
  if [[ -z "${ADMIN_USER:-}" || "$ADMIN_USER" == "root" || ! "$ADMIN_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
    echo "[ERRO] ADMIN_USER inválido: '${ADMIN_USER:-}' (use letras minúsculas, números, _ ou -, exceto root)."
    errors=$((errors + 1))
  fi

  # 3. SSH_PORT (inteiro entre 1 e 65535; 10# evita interpretação octal em zeros à esquerda)
  if [[ ! "${SSH_PORT:-}" =~ ^[0-9]+$ ]] || (( 10#${SSH_PORT} < 1 || 10#${SSH_PORT} > 65535 )); then
    echo "[ERRO] SSH_PORT inválido: '${SSH_PORT:-}' (deve ser um número inteiro entre 1 e 65535)."
    errors=$((errors + 1))
  fi

  # 4. SSH_PUBLIC_KEY (formato válido de chave pública OpenSSH)
  if [[ ! "${SSH_PUBLIC_KEY:-}" =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521))[[:space:]]+[A-Za-z0-9+/=]+([[:space:]]+.*)?$ ]]; then
    echo "[ERRO] SSH_PUBLIC_KEY inválida (deve iniciar com ssh-ed25519, ssh-rsa ou ecdsa-sha2-nistp*)."
    errors=$((errors + 1))
  fi

  # 5. BACKUP_DIR (caminho absoluto em diretórios seguros e sem path traversal '..')
  if [[ -z "${BACKUP_DIR:-}" || "$BACKUP_DIR" == *".."* || ! "$BACKUP_DIR" =~ ^/(var/backups|opt|srv|mnt|backup)/[a-zA-Z0-9._/-]+$ ]]; then
    echo "[ERRO] BACKUP_DIR inválido ou inseguro: '${BACKUP_DIR:-}' (use subdiretório de /var/backups, /opt, /srv, /mnt ou /backup)."
    errors=$((errors + 1))
  fi

  # 6. RETENTION_DAYS (inteiro positivo entre 1 e 365)
  if [[ ! "${RETENTION_DAYS:-}" =~ ^[0-9]+$ ]] || (( 10#${RETENTION_DAYS} < 1 || 10#${RETENTION_DAYS} > 365 )); then
    echo "[ERRO] RETENTION_DAYS inválido: '${RETENTION_DAYS:-}' (deve ser um inteiro entre 1 e 365)."
    errors=$((errors + 1))
  fi

  # Aborta antes de modificar qualquer arquivo no sistema caso haja erros
  if (( errors > 0 )); then
    echo "[ABORTADO] ${errors} erro(s) de validação semântica encontrado(s). Nenhum módulo foi executado."
    exit 1
  fi

  echo "[OK] Todas as variáveis passaram na validação semântica."
}

#-------------------------ORQUESTRAÇÃO PRINCIPAL-------------------------#
main() {
  # 1. Carrega valores padrão de .env.example (sem exigir chmod 600)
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

  # Descobre e executa automaticamente todos os módulos numerados em ordem
  for script in "${SCRIPT_DIR}"/scripts/[0-9][0-9]-*.sh; do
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

# Prepara/preserva o arquivo de log com permissão restrita (600) sem apagar histórico
ensure_log_file "$LOG_FILE"

# Executa exibindo no terminal e gravando no arquivo de log (2>&1 captura erros também)
main "$@" 2>&1 | tee -a "$LOG_FILE"