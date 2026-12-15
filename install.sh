cat << 'EOF' > install.sh
#!/usr/bin/env bash
set -euo pipefail

# Garante que o script seja executado como root
if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Execute este script como root: sudo ./install.sh"
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="/var/log/server-provisioning.log"

# Carrega variáveis do .env (ou usa o .env.example como fallback seguro)
if [[ -f "${SCRIPT_DIR}/.env" ]]; then
  set -a
  source "${SCRIPT_DIR}/.env"
  set +a
elif [[ -f "${SCRIPT_DIR}/.env.example" ]]; then
  echo "[AVISO] Arquivo .env não encontrado. Usando padrões de .env.example..."
  set -a
  source "${SCRIPT_DIR}/.env.example"
  set +a
else
  echo "[ERRO] Nenhum arquivo de configuração (.env ou .env.example) encontrado."
  exit 1
fi

export ADMIN_USER SSH_PORT SERVER_NAME BACKUP_DIR RETENTION_DAYS

main() {
  echo "========================================================"
  echo " Iniciando Provisionamento Automatizado - $(date '+%Y-%m-%d %H:%M:%S')"
  echo " Servidor alvo: ${SERVER_NAME} | Admin: ${ADMIN_USER}"
  echo "========================================================"

  for script in "${SCRIPT_DIR}"/scripts/[0-9][0-9]-*.sh; do
    if [[ -f "$script" ]]; then
      echo ""
      echo ">>> Executando módulo: $(basename "$script")"
      chmod +x "$script"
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
main "$@" 2>&1 | tee -a "$LOG_FILE"
EOF

chmod +x install.sh