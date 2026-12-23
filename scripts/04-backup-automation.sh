#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# 04-backup-automation.sh - Continuidade, Integridade, Retenção e Restore
# ==============================================================================
# Responsabilidades:
#   1. Preparar diretório de backups (700) e arquivo de log (600).
#   2. Criar script de backup atômico com validação (tar -tzf) e SHA256.
#   3. Criar script operacional de restore (/usr/local/bin/server-restore.sh).
#   4. Agendar execução diária no Cron e rodar um teste imediato.
# ==============================================================================

if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Este script deve ser executado como root."
  exit 1
fi

: "${SERVER_NAME:?Variável SERVER_NAME não definida}"
: "${BACKUP_DIR:?Variável BACKUP_DIR não definida}"
: "${RETENTION_DAYS:?Variável RETENTION_DAYS não definida}"

BACKUP_SCRIPT="/usr/local/bin/server-backup.sh"
RESTORE_SCRIPT="/usr/local/bin/server-restore.sh"
CRON_FILE="/etc/cron.d/server-backup"
BACKUP_LOG="/var/log/server-backup.log"

echo "[1/4] Preparando diretório de backups (${BACKUP_DIR}) e arquivo de log..."
mkdir -p "${BACKUP_DIR}"
chmod 700 "${BACKUP_DIR}"
install -m 600 /dev/null "${BACKUP_LOG}" 2>/dev/null || chmod 600 "${BACKUP_LOG}"

echo "[2/4] Criando scripts operacionais de backup e restore..."
cat << BACKUP_EOF > "${BACKUP_SCRIPT}"
#!/usr/bin/env bash
set -euo pipefail

SERVER_NAME="${SERVER_NAME}"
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

# Compacta configurações, aplicação web e logs do Nginx em arquivo temporário
tar -czf "\${TMP_ARCHIVE}" --warning=no-file-changed \
  /etc/nginx \
  /var/www/hardened-app \
  /var/log/nginx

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
find "\${BACKUP_DIR}" -type f \( -name "backup-*.tar.gz" -o -name "backup-*.tar.gz.sha256" \) -mtime +"\${RETENTION_DAYS}" -delete

echo "[\$(date '+%Y-%m-%d %H:%M:%S')] Backup validado e concluído: \${ARCHIVE_PATH} (\$(du -h "\${ARCHIVE_PATH}" | cut -f1))"
BACKUP_EOF

chmod 750 "${BACKUP_SCRIPT}"

# Script de restauração (heredoc com aspas simples para não expandir variáveis agora)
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

CHECKSUM_PATH="${ARCHIVE_PATH}.sha256"
if [[ -f "${CHECKSUM_PATH}" ]]; then
  echo "[1/3] Validando checksum SHA256..."
  sha256sum -c "${CHECKSUM_PATH}"
else
  echo "[AVISO] Arquivo .sha256 não encontrado. Validando apenas estrutura do tar..."
fi

echo "[2/3] Validando integridade do arquivo compactado..."
tar -tzf "${ARCHIVE_PATH}" >/dev/null

echo "[3/3] Restaurando arquivos em / e validando Nginx..."
tar -xzf "${ARCHIVE_PATH}" -C /

if nginx -t; then
  systemctl reload nginx || systemctl restart nginx
  echo "[SUCESSO] Restauração concluída e Nginx validado."
else
  echo "[ERRO] Arquivos restaurados, mas nginx -t falhou. Verifique /etc/nginx."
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