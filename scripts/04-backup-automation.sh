#!/usr/bin/env bash
set -euo pipefail

if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Este script deve ser executado como root."
  exit 1
fi

: "${SERVER_NAME:?Variável SERVER_NAME não definida}"
: "${BACKUP_DIR:?Variável BACKUP_DIR não definida}"
: "${RETENTION_DAYS:?Variável RETENTION_DAYS não definida}"

BACKUP_SCRIPT="/usr/local/bin/server-backup.sh"
CRON_FILE="/etc/cron.d/server-backup"
BACKUP_LOG="/var/log/server-backup.log"

echo "[1/4] Preparando diretório de backups em ${BACKUP_DIR}..."
mkdir -p "${BACKUP_DIR}"
chmod 700 "${BACKUP_DIR}"

echo "[2/4] Criando script operacional de backup em ${BACKUP_SCRIPT}..."
cat << BACKUP_EOF > "${BACKUP_SCRIPT}"
#!/usr/bin/env bash
set -euo pipefail

SERVER_NAME="${SERVER_NAME}"
BACKUP_DIR="${BACKUP_DIR}"
RETENTION_DAYS="${RETENTION_DAYS}"
TIMESTAMP=\$(date '+%Y%m%d-%H%M%S')
ARCHIVE_NAME="backup-\${SERVER_NAME}-\${TIMESTAMP}.tar.gz"
ARCHIVE_PATH="\${BACKUP_DIR}/\${ARCHIVE_NAME}"

echo "[\$(date '+%Y-%m-%d %H:%M:%S')] Iniciando backup: \${ARCHIVE_NAME}"

# Compacta configurações do Nginx e arquivos da aplicação web
tar -czf "\${ARCHIVE_PATH}" /etc/nginx /var/www/hardened-app 2>/dev/null
chmod 600 "\${ARCHIVE_PATH}"

# Aplica política de retenção (remove backups mais antigos que RETENTION_DAYS)
find "\${BACKUP_DIR}" -type f -name "backup-*.tar.gz" -mtime +"\${RETENTION_DAYS}" -delete

echo "[\$(date '+%Y-%m-%d %H:%M:%S')] Backup concluído com sucesso: \${ARCHIVE_PATH} (\$(du -h "\${ARCHIVE_PATH}" | cut -f1))"
BACKUP_EOF

chmod 750 "${BACKUP_SCRIPT}"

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
