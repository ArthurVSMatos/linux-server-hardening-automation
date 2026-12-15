#!/usr/bin/env bash
set -euo pipefail

if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Este script deve ser executado como root."
  exit 1
fi

: "${ADMIN_USER:?Variável ADMIN_USER não definida}"
: "${SSH_PORT:?Variável SSH_PORT não definida}"

echo "[1/3] Aplicando Hardening no OpenSSH..."

USER_HOME=$(eval echo "~${ADMIN_USER}")
AUTH_KEYS="${USER_HOME}/.ssh/authorized_keys"
if [[ ! -s "${AUTH_KEYS}" ]]; then
  echo "[ERRO] ${AUTH_KEYS} está vazio ou ausente. Abortando hardening SSH para evitar lockout."
  exit 1
fi

SSH_HARDENING_FILE="/etc/ssh/sshd_config.d/99-hardening.conf"
cat << SSH_CONF > "${SSH_HARDENING_FILE}"
# Managed by linux-server-hardening-automation
Port ${SSH_PORT}
PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
ChallengeResponseAuthentication no
UsePAM yes
X11Forwarding no
MaxAuthTries 3
ClientAliveInterval 300
ClientAliveCountMax 2
AllowUsers ${ADMIN_USER}
SSH_CONF

if sshd -t; then
  systemctl reload ssh || systemctl restart ssh
  echo "[OK] Hardening SSH aplicado e validado com sucesso."
else
  echo "[ERRO] Falha na validação da configuração SSH (sshd -t). Revertendo..."
  rm -f "${SSH_HARDENING_FILE}"
  exit 1
fi

echo "[2/3] Configurando Firewall UFW (Uncomplicated Firewall)..."
ufw default deny incoming
ufw default allow outgoing
ufw allow "${SSH_PORT}/tcp" comment 'SSH Access'
ufw allow 80/tcp comment 'HTTP Web Traffic'
ufw allow 443/tcp comment 'HTTPS Web Traffic'
ufw --force enable
ufw status verbose

echo "[3/3] Configurando Fail2ban para proteção contra brute-force..."
# Garante compatibilidade com Python 3.12 no Ubuntu 24.04 se o pacote existir
if apt-cache show python3-pyasyncore &>/dev/null; then
  DEBIAN_FRONTEND=noninteractive apt-get install -y python3-pyasyncore >/dev/null
fi

cat << JAIL_CONF > /etc/fail2ban/jail.local
[DEFAULT]
bantime  = 1h
findtime = 10m
maxretry = 3
backend  = systemd

[sshd]
enabled = true
port    = ${SSH_PORT}
JAIL_CONF

systemctl enable fail2ban
systemctl restart fail2ban

# Aguarda até 5 segundos pelo socket do Fail2ban ficar disponível
for i in {1..5}; do
  if [[ -S /var/run/fail2ban/fail2ban.sock ]]; then
    break
  fi
  sleep 1
done

fail2ban-client status sshd

echo "[SUCESSO] Módulo 02 (Security Hardening) finalizado."
