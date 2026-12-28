#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# 04-backup-automation.sh - Continuidade, Integridade, Retenção e Restore
# ==============================================================================
# Responsabilidades:
#   1. Validar variáveis de ambiente e preparar diretório de backups (700) e log (600).
#   2. Criar script de backup atômico com validação (tar -tzf) e SHA256.
#   3. Criar script operacional seguro de restore (/usr/local/bin/server-restore.sh).
#   4. Agendar execução diária no Cron e rodar um teste imediato.
# ==============================================================================

if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Este script deve ser executado como root."
  exit 1
fi

: "${SERVER_NAME:?Variável SERVER_NAME não definida}"
: "${BACKUP_DIR:?Variável BACKUP_DIR não definida}"
: "${RETENTION_DAYS:?Variável RETENTION_DAYS não definida}"

# Valida RETENTION_DAYS como inteiro não-negativo
if [[ ! "${RETENTION_DAYS}" =~ ^[0-9]+$ ]]; then
  echo "[ERRO] RETENTION_DAYS inválida ('${RETENTION_DAYS}'). Informe um número inteiro >= 0."
  exit 1
fi

# Sanitiza SERVER_NAME para evitar caracteres problemáticos em nomes de arquivo
SAFE_SERVER_NAME="$(printf '%s' "${SERVER_NAME}" | tr -cs 'A-Za-z0-9._-' '_')"
if [[ -z "${SAFE_SERVER_NAME}" ]]; then
  echo "[ERRO] SERVER_NAME inválida ('${SERVER_NAME}')."
  exit 1
fi

BACKUP_SCRIPT="/usr/local/bin/server-backup.sh"
RESTORE_SCRIPT="/usr/local/bin/server-restore.sh"
CRON_FILE="/etc/cron.d/server-backup"
BACKUP_LOG="/var/log/server-backup.log"

ensure_log_file() {
  local log_file="$1"
  local log_dir
  log_dir="$(dirname "${log_file}")"

  install -d -m 0750 -o root -g root "${log_dir}"
  if [[ ! -e "${log_file}" ]]; then
    touch "${log_file}"
  fi
  chown root:root "${log_file}"
  chmod 0600 "${log_file}"
}

echo "[1/4] Preparando diretório de backups (${BACKUP_DIR}) e preservando arquivo de log..."
install -d -m 0700 -o root -g root "${BACKUP_DIR}"
ensure_log_file "${BACKUP_LOG}"

echo "[2/4] Criando scripts operacionais de backup e restore..."
cat << BACKUP_EOF > "${BACKUP_SCRIPT}"
#!/usr/bin/env bash
set -euo pipefail

SERVER_NAME="${SAFE_SERVER_NAME}"
BACKUP_DIR="${BACKUP_DIR}"
RETENTION_DAYS="${RETENTION_DAYS}"
TIMESTAMP=\$(date '+%Y%m%d-%H%M%S')
ARCHIVE_NAME="backup-\${SERVER_NAME}-\${TIMESTAMP}.tar.gz"
ARCHIVE_PATH="\${BACKUP_DIR}/\${ARCHIVE_NAME}"
TMP_ARCHIVE="\${ARCHIVE_PATH}.tmp"
CHECKSUM_PATH="\${ARCHIVE_PATH}.sha256"

# Limpa arquivo temporário caso o script falhe no meio da compactação
cleanup() {
  rm -f "\${TMP_ARCHIVE}"
}
trap cleanup EXIT

echo "[\$(date '+%Y-%m-%d %H:%M:%S')] Iniciando backup: \${ARCHIVE_NAME}"

# Monta lista de caminhos existentes a incluir no backup (evita falha se algum diretório não existir)
BACKUP_TARGETS=()
for target in /etc/nginx /var/www/hardened-app /var/log/nginx; do
  if [[ -e "\${target}" ]]; then
    BACKUP_TARGETS+=("\${target}")
  else
    echo "[AVISO] Caminho não encontrado, ignorando: \${target}"
  fi
done

if [[ "\${#BACKUP_TARGETS[@]}" -eq 0 ]]; then
  echo "[ERRO] Nenhum caminho válido encontrado para backup."
  exit 1
fi

# Compacta configurações, aplicação web e logs do Nginx em arquivo temporário
tar -czf "\${TMP_ARCHIVE}" --warning=no-file-changed "\${BACKUP_TARGETS[@]}"

# Valida integridade do arquivo gerado antes de promovê-lo a backup válido
if ! tar -tzf "\${TMP_ARCHIVE}" >/dev/null; then
  echo "[ERRO] Falha na validação de integridade do arquivo \${TMP_ARCHIVE}. Abortando."
  exit 1
fi

# Promove o backup de forma atômica e gera checksum SHA256
mv -f "\${TMP_ARCHIVE}" "\${ARCHIVE_PATH}"
chmod 600 "\${ARCHIVE_PATH}"

sha256sum "\${ARCHIVE_PATH}" > "\${CHECKSUM_PATH}"
chmod 600 "\${CHECKSUM_PATH}"

# Aplica política de retenção somente após o novo backup ser validado
find "\${BACKUP_DIR}" -type f \( -name "backup-*.tar.gz" -o -name "backup-*.tar.gz.sha256" \) -mtime "+\${RETENTION_DAYS}" -delete

echo "[\$(date '+%Y-%m-%d %H:%M:%S')] Backup validado e concluído: \${ARCHIVE_PATH} (\$(du -h "\${ARCHIVE_PATH}" | cut -f1))"
BACKUP_EOF

chmod 750 "${BACKUP_SCRIPT}"

# Script de restauração segura em área temporária (heredoc com aspas simples)
cat << 'RESTORE_EOF' > "${RESTORE_SCRIPT}"
#!/usr/bin/env bash
set -euo pipefail

if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Execute como root: sudo server-restore.sh <caminho-do-backup.tar.gz>"
  exit 1
fi

ARCHIVE_PATH="${1:-}"
if [[ -z "${ARCHIVE_PATH}" || ! -f "${ARCHIVE_PATH}" ]]; then
  echo "[ERRO] Informe um arquivo de backup válido."
  echo "Uso: sudo server-restore.sh /var/backups/nginx/backup-xxx.tar.gz"
  exit 1
fi

STAGING_DIR="$(mktemp -d /tmp/server-restore.XXXXXX)"
cleanup_staging() {
  rm -rf -- "${STAGING_DIR}"
}
trap cleanup_staging EXIT

validate_archive_entries() {
  local archive="$1"
  local line mode path_raw path_norm

  # tar -tzvvf mostra tipo de arquivo no 1o caractere do modo (d, -, l, h, c, b, p, s)
  # e o nome/link no último campo; rejeitamos qualquer link ou arquivo especial.
  while IFS= read -r line; do
    mode="${line%% *}"
    path_raw="${line##* }"

    # Rejeita links simbólicos/rígidos explicitamente indicados na saída verbose
    if [[ "$line" == *" -> "* || "$line" == *" link to "* ]]; then
      echo "[ERRO] Entrada de link detectada no backup (bloqueada): ${line}" >&2
      return 1
    fi

    case "${mode:0:1}" in
      d|-) ;;
      *)
        echo "[ERRO] Tipo de entrada não permitido (${mode}) no backup: ${path_raw}" >&2
        return 1
        ;;
    esac

    path_norm="${path_raw#./}"
    path_norm="${path_norm#/}"

    if [[ -z "${path_norm}" || "${path_norm}" == "." ]]; then
      continue
    fi

    # Rejeita qualquer tentativa de path traversal
    if [[ "/${path_norm}/" == *"/../"* || "${path_norm}" == ".." ]]; then
      echo "[ERRO] Caminho inseguro (path traversal) no backup: ${path_raw}" >&2
      return 1
    fi

    # Permite apenas diretórios/arquivos dentro do escopo esperado do backup
    case "${path_norm}" in
      etc/nginx|etc/nginx/*|var/www/hardened-app|var/www/hardened-app/*|var/log/nginx|var/log/nginx/*) ;;
      *)
        echo "[ERRO] Caminho fora do escopo permitido no backup: ${path_raw}" >&2
        return 1
        ;;
    esac
  done < <(tar -tzvvf "${archive}")
}

CHECKSUM_PATH="${ARCHIVE_PATH}.sha256"
if [[ -f "${CHECKSUM_PATH}" ]]; then
  echo "[1/4] Validando checksum SHA256..."
  (
    cd "$(dirname "${ARCHIVE_PATH}")"
    sha256sum -c "$(basename "${CHECKSUM_PATH}")"
  )
else
  echo "[AVISO] Arquivo .sha256 não encontrado. Validando apenas estrutura e entradas do tar..."
fi

echo "[2/4] Validando integridade e segurança das entradas do arquivo compactado..."
tar -tzf "${ARCHIVE_PATH}" >/dev/null
validate_archive_entries "${ARCHIVE_PATH}"

echo "[3/4] Extraindo para área temporária isolada e aplicando arquivos validados..."
tar --no-same-owner -xzf "${ARCHIVE_PATH}" -C "${STAGING_DIR}"

if [[ -d "${STAGING_DIR}/etc/nginx" ]]; then
  install -d -m 0755 -o root -g root /etc/nginx
  cp -a --no-dereference "${STAGING_DIR}/etc/nginx/." /etc/nginx/
fi

if [[ -d "${STAGING_DIR}/var/www/hardened-app" ]]; then
  install -d -m 0755 -o root -g root /var/www/hardened-app
  cp -a --no-dereference "${STAGING_DIR}/var/www/hardened-app/." /var/www/hardened-app/
fi

if [[ -d "${STAGING_DIR}/var/log/nginx" ]]; then
  install -d -m 0755 -o root -g root /var/log/nginx
  cp -a --no-dereference "${STAGING_DIR}/var/log/nginx/." /var/log/nginx/
fi

echo "[4/4] Validando configuração do Nginx e recarregando serviço..."
if nginx -t; then
  systemctl reload nginx || systemctl restart nginx
  echo "[SUCESSO] Restauração concluída com segurança e Nginx validado."
else
  echo "[ERRO] Arquivos aplicados em staging/destino, mas nginx -t falhou. Verifique /etc/nginx."
  exit 1
fi
RESTORE_EOF

chmod 750 "${RESTORE_SCRIPT}"

echo "[3/4] Configurando agendamento diário no Cron (${CRON_FILE})..."
cat << CRON_EOF > "${CRON_FILE}"
# Managed by linux-server-hardening-automation
# Executa backup diário às 02:00 da manhã
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 2 * * * root ${BACKUP_SCRIPT} >> ${BACKUP_LOG} 2>&1
CRON_EOF

chmod 644 "${CRON_FILE}"

echo "[4/4] Executando teste imediato de backup..."
bash "${BACKUP_SCRIPT}" | tee -a "${BACKUP_LOG}"
ls -lh "${BACKUP_DIR}"

echo "[SUCESSO] Módulo 04 (Backup Automation) finalizado."