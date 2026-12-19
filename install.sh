#!/usr/bin/env bash
set -euo pipefail

#o install.sh é o orquestrador do provisionamento.

# Garante que o script seja executado como root
if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Execute este script como root: sudo ./install.sh"
  exit 1
fi
#O Bash executa os comandos dentro de $(...), captura a saída e atribui o resultado à variável.
#Isso permite que o instalador encontre seus arquivos independentemente de onde foi chamado.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
#Essa variável define onde serão registrados os logs do provisionamento.
LOG_FILE="/var/log/server-provisioning.log"

# Carrega primeiro os padrões de .env.example (se existir)
if [[ -f "${SCRIPT_DIR}/.env.example" ]]; then
  set -a
  source "${SCRIPT_DIR}/.env.example"
  set +a
fi

#Isso significa:
#1. Ativa a exportação automática.
#2. Carrega todas as configurações do arquivo.
#3. As variáveis atribuídas durante esse carregamento são exportadas.
#4. Desativa a exportação automática.

# Sobrescreve com variáveis locais do .env (se existir)
if [[ -f "${SCRIPT_DIR}/.env" ]]; then
  set -a
  source "${SCRIPT_DIR}/.env"
  set +a
fi


# Validação explícita das variáveis obrigatórias
: "${ADMIN_USER:?[ERRO] ADMIN_USER não definido no .env ou .env.example}"
: "${SSH_PORT:?[ERRO] SSH_PORT não definido no .env ou .env.example}"
: "${SERVER_NAME:?[ERRO] SERVER_NAME não definido no .env ou .env.example}"
: "${BACKUP_DIR:?[ERRO] BACKUP_DIR não definido no .env ou .env.example}"
: "${RETENTION_DAYS:?[ERRO] RETENTION_DAYS não definido no .env ou .env.example}"

export ADMIN_USER SSH_PORT SERVER_NAME BACKUP_DIR RETENTION_DAYS SSH_PUBLIC_KEY

main() {
  echo "========================================================"
  echo " Iniciando Provisionamento Automatizado - $(date '+%Y-%m-%d %H:%M:%S')"
  echo " Servidor alvo: ${SERVER_NAME} | Admin: ${ADMIN_USER}"
  echo "========================================================"

  for script in "${SCRIPT_DIR}"/scripts/[0-9][0-9]-*.sh; do   
    #Por que usar essa abordagem? Porque o instalador não precisa ter cada módulo escrito manualmente no código.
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
#-------------------------SEC--------------------------------#
load_env_safe() {
  local env_file="$1"

  # 1. Impede leitura se o arquivo for gravável por grupo ou outros (exige 600 ou 400)
  local perms
  perms=$(stat -c "%a" "$env_file")
  if [[ "$perms" != "600" && "$perms" != "400" ]]; then
    echo "[ERRO] Permissões inseguras em ${env_file} (${perms}). Execute: chmod 600 ${env_file}"
    exit 1
  fi

  # 2. Allowlist estrita das variáveis aceitas pelo projeto
  local allowed_keys="SERVER_NAME ADMIN_USER SSH_PORT SSH_PUB_KEY BACKUP_DIR RETENTION_DAYS"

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

# Executa exibindo no terminal e gravando no arquivo de log
main "$@" 2>&1 | tee -a "$LOG_FILE"
#2>&1  significa:  Redirecione o fluxo de erro para o mesmo destino atual da saída padrão.
