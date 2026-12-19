#!/usr/bin/env bash
set -euo pipefail

if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Este script deve ser executado como root."
  exit 1
fi

: "${SERVER_NAME:?Variável SERVER_NAME não definida}"

WEB_ROOT="/var/www/hardened-app"
NGINX_CONF_AVAIL="/etc/nginx/sites-available/hardened-app"
NGINX_CONF_ENAB="/etc/nginx/sites-enabled/hardened-app"
SECURITY_SNIPPET="/etc/nginx/conf.d/99-security-headers.conf"

echo "[1/4] Configurando cabeçalhos de segurança globais no Nginx..."
# Garante server_tokens off no nginx.conf principal sem duplicar a diretiva
if grep -Eq '^\s*#?\s*server_tokens\s+' /etc/nginx/nginx.conf; then
  sed -i -E 's/^\s*#?\s*server_tokens\s+.*/\tserver_tokens off;/' /etc/nginx/nginx.conf
fi

cat << 'SEC_EOF' > "${SECURITY_SNIPPET}"
# Managed by linux-server-hardening-automation
add_header X-Frame-Options "SAMEORIGIN" always;
add_header X-Content-Type-Options "nosniff" always;
add_header X-XSS-Protection "1; mode=block" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;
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

rm -f /etc/nginx/sites-enabled/default
ln -sf "${NGINX_CONF_AVAIL}" "${NGINX_CONF_ENAB}"

echo "[4/4] Validando sintaxe e recarregando Nginx..."
if nginx -t; then
  systemctl enable nginx
  systemctl reload nginx || systemctl restart nginx
  echo "[OK] Nginx validado e em execução."
else
  echo "[ERRO] Falha na validação do Nginx (nginx -t)."
  exit 1
fi

echo "[SUCESSO] Módulo 03 (Nginx Setup) finalizado."
