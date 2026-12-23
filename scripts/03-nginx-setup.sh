#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# 03-nginx-setup.sh - Provisionamento e Hardening do Nginx
# ==============================================================================
# Responsabilidades:
#   1. Fazer backup do estado atual do Nginx para rollback real em caso de falha.
#   2. Aplicar cabeçalhos de segurança modernos e server_tokens off.
#   3. Provisionar diretório web isolado e página estática customizada.
#   4. Configurar Virtual Host, validar com nginx -t e recarregar o serviço.
# ==============================================================================

if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Este script deve ser executado como root."
  exit 1
fi

: "${SERVER_NAME:?Variável SERVER_NAME não definida}"

WEB_ROOT="/var/www/hardened-app"
NGINX_CONF_AVAIL="/etc/nginx/sites-available/hardened-app"
NGINX_CONF_ENAB="/etc/nginx/sites-enabled/hardened-app"
NGINX_DEFAULT_ENAB="/etc/nginx/sites-enabled/default"
SECURITY_SNIPPET="/etc/nginx/conf.d/99-security-headers.conf"

# Diretório temporário para backup do estado anterior do Nginx
BACKUP_STATE_DIR="$(mktemp -d)"
HAD_DEFAULT_LINK="false"
HAD_AVAIL_CONF="false"
HAD_ENAB_LINK="false"
HAD_SEC_SNIPPET="false"

# Salva o estado atual antes de qualquer modificação
if [[ -L "${NGINX_DEFAULT_ENAB}" || -f "${NGINX_DEFAULT_ENAB}" ]]; then
  HAD_DEFAULT_LINK="true"
  cp -a "${NGINX_DEFAULT_ENAB}" "${BACKUP_STATE_DIR}/default"
fi

if [[ -f "${NGINX_CONF_AVAIL}" ]]; then
  HAD_AVAIL_CONF="true"
  cp -a "${NGINX_CONF_AVAIL}" "${BACKUP_STATE_DIR}/hardened-app.avail"
fi

if [[ -L "${NGINX_CONF_ENAB}" || -f "${NGINX_CONF_ENAB}" ]]; then
  HAD_ENAB_LINK="true"
  cp -a "${NGINX_CONF_ENAB}" "${BACKUP_STATE_DIR}/hardened-app.enab"
fi

if [[ -f "${SECURITY_SNIPPET}" ]]; then
  HAD_SEC_SNIPPET="true"
  cp -a "${SECURITY_SNIPPET}" "${BACKUP_STATE_DIR}/99-security-headers.conf"
fi

# Função de rollback real: restaura exatamente os arquivos e links anteriores
rollback_nginx() {
  echo "[ROLLBACK] Restaurando configuração anterior do Nginx..."

  if [[ "${HAD_SEC_SNIPPET}" == "true" ]]; then
    cp -a "${BACKUP_STATE_DIR}/99-security-headers.conf" "${SECURITY_SNIPPET}"
  else
    rm -f "${SECURITY_SNIPPET}"
  fi

  if [[ "${HAD_AVAIL_CONF}" == "true" ]]; then
    cp -a "${BACKUP_STATE_DIR}/hardened-app.avail" "${NGINX_CONF_AVAIL}"
  else
    rm -f "${NGINX_CONF_AVAIL}"
  fi

  if [[ "${HAD_ENAB_LINK}" == "true" ]]; then
    cp -a "${BACKUP_STATE_DIR}/hardened-app.enab" "${NGINX_CONF_ENAB}"
  else
    rm -f "${NGINX_CONF_ENAB}"
  fi

  if [[ "${HAD_DEFAULT_LINK}" == "true" ]]; then
    cp -a "${BACKUP_STATE_DIR}/default" "${NGINX_DEFAULT_ENAB}"
  fi

  rm -rf "${BACKUP_STATE_DIR}"
}

echo "[1/4] Configurando cabeçalhos de segurança globais no Nginx..."
cat << 'SEC_EOF' > "${SECURITY_SNIPPET}"
# Managed by linux-server-hardening-automation
server_tokens off;

add_header X-Frame-Options "SAMEORIGIN" always;
add_header X-Content-Type-Options "nosniff" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;
add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;
add_header Content-Security-Policy "default-src 'self'; style-src 'self' 'unsafe-inline';" always;
SEC_EOF

echo "[2/4] Provisionando diretório web e página de status em ${WEB_ROOT}..."
mkdir -p "${WEB_ROOT}"
cat << HTML_EOF > "${WEB_ROOT}/index.html"
<!DOCTYPE html>
<html lang="pt-BR">
<head>
  <meta charset="UTF-8">
  <title>${SERVER_NAME} | Provisioned Server</title>
  <style>
    body { font-family: system-ui, sans-serif; background: #0f172a; color: #f8fafc; display: flex; justify-content: center; align-items: center; height: 100vh; margin: 0; }
    .card { background: #1e293b; padding: 2rem 3rem; border-radius: 12px; border: 1px solid #334155; box-shadow: 0 10px 25px rgba(0,0,0,0.4); max-width: 520px; }
    h1 { color: #38bdf8; margin-top: 0; font-size: 1.5rem; }
    .badge { display: inline-block; background: #065f46; color: #6ee7b7; padding: 0.25rem 0.75rem; border-radius: 9999px; font-size: 0.85rem; font-weight: 600; }
    ul { line-height: 1.8; color: #cbd5e1; padding-left: 1.2rem; }
  </style>
</head>
<body>
  <div class="card">
    <span class="badge">SYSTEM ONLINE & HARDENED</span>
    <h1>Host: ${SERVER_NAME}</h1>
    <p>Servidor provisionado automaticamente via IaC Bash Modular:</p>
    <ul>
      <li>OpenSSH Hardened (Key-only Auth)</li>
      <li>UFW Firewall & Fail2ban Active</li>
      <li>Nginx Security Headers Enabled</li>
    </ul>
  </div>
</body>
</html>
HTML_EOF

chown -R www-data:www-data "${WEB_ROOT}"
chmod -R 755 "${WEB_ROOT}"

echo "[3/4] Configurando Virtual Host..."
cat << VHOST_EOF > "${NGINX_CONF_AVAIL}"
server {
    listen 80 default_server;
    listen [::]:80 default_server;

    server_name _;
    root ${WEB_ROOT};
    index index.html;

    access_log /var/log/nginx/hardened-app.access.log;
    error_log  /var/log/nginx/hardened-app.error.log;

    location / {
        try_files \$uri \$uri/ =404;
    }

    # Bloqueia acesso a arquivos ocultos (.git, .env, .htaccess)
    location ~ /\. {
        deny all;
        access_log off;
        log_not_found off;
    }
}
VHOST_EOF

rm -f "${NGINX_DEFAULT_ENAB}"
ln -sf "${NGINX_CONF_AVAIL}" "${NGINX_CONF_ENAB}"

echo "[4/4] Validando sintaxe e recarregando Nginx..."
if nginx -t; then
  if systemctl enable nginx && (systemctl reload nginx || systemctl restart nginx); then
    rm -rf "${BACKUP_STATE_DIR}"
    echo "[OK] Nginx validado e em execução."
  else
    echo "[ERRO] Falha ao recarregar/reiniciar o Nginx."
    rollback_nginx
    exit 1
  fi
else
  echo "[ERRO] Falha na validação do Nginx (nginx -t)."
  rollback_nginx
  exit 1
fi

echo "[SUCESSO] Módulo 03 (Nginx Setup) finalizado."