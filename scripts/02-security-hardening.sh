#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# 02-security-hardening.sh - Blindagem de Acesso e Rede
# ==============================================================================
# Responsabilidades:
#   1. Validar existência de chave SSH antes de qualquer bloqueio.
#   2. Configurar firewall UFW de forma idempotente (antes de alterar o SSH).
#   3. Aplicar hardening do OpenSSH com validação prévia (sshd -t) e rollback real.
#   4. Configurar Fail2ban para proteção contra força bruta.
# ==============================================================================

if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Este script deve ser executado como root."
  exit 1
fi

: "${ADMIN_USER:?Variável ADMIN_USER não definida}"
: "${SSH_PORT:?Variável SSH_PORT não definida}"

# Obtém o diretório home de forma segura (sem eval)
USER_HOME="$(getent passwd "${ADMIN_USER}" | cut -d: -f6)"
if [[ -z "${USER_HOME}" || ! -d "${USER_HOME}" ]]; then
  echo "[ERRO] Diretório home inválido ou inexistente para '${ADMIN_USER}'."
  exit 1
fi

AUTH_KEYS="${USER_HOME}/.ssh/authorized_keys"
if [[ ! -s "${AUTH_KEYS}" ]]; then
  echo "[ERRO] ${AUTH_KEYS} está vazio ou ausente. Abortando hardening SSH para evitar lockout."
  exit 1
fi

echo "[1/3] Configurando Firewall UFW (antes do SSH para evitar bloqueio de porta)..."
# Reset garante idempotência total (remove portas antigas se SSH_PORT mudar)
ufw --force reset >/dev/null
ufw default deny incoming
ufw default allow outgoing
ufw allow "${SSH_PORT}/tcp" comment 'SSH Access'
ufw allow 80/tcp comment 'HTTP Web Traffic'
ufw allow 443/tcp comment 'HTTPS Web Traffic'
ufw --force enable
ufw status verbose

echo "[2/3] Aplicando Hardening no OpenSSH com backup e rollback..."
SSH_HARDENING_FILE="/etc/ssh/sshd_config.d/99-hardening.conf"
SSH_BACKUP_FILE=""
TMP_SSH_CONF="$(mktemp)"

# Faz backup da configuração anterior, se existir
if [[ -f "${SSH_HARDENING_FILE}" ]]; then
  SSH_BACKUP_FILE="$(mktemp)"
  cp -a "${SSH_HARDENING_FILE}" "${SSH_BACKUP_FILE}"
fi

# Função de rollback real: restaura o backup anterior ou remove o arquivo novo
rollback_ssh() {
  echo "[ROLLBACK] Restaurando configuração anterior do OpenSSH..."
  if [[ -n "${SSH_BACKUP_FILE}" && -f "${SSH_BACKUP_FILE}" ]]; then
    mv -f "${SSH_BACKUP_FILE}" "${SSH_HARDENING_FILE}"
  else
    rm -f "${SSH_HARDENING_FILE}"
  fi
  rm -f "${TMP_SSH_CONF}"
}

cat << SSH_CONF > "${TMP_SSH_CONF}"
# Managed by linux-server-hardening-automation
Port ${SSH_PORT}
PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
KbdInteractiveAuthentication no
UsePAM yes
X11Forwarding no
MaxAuthTries 3
ClientAliveInterval 300
ClientAliveCountMax 2
AllowUsers ${ADMIN_USER}
SSH_CONF

# Instala o arquivo temporário com permissão correta (644) para validação do sshd -t
install -m 0644 -o root -g root "${TMP_SSH_CONF}" "${SSH_HARDENING_FILE}"
rm -f "${TMP_SSH_CONF}"
# Garante diretório de privilege separation do OpenSSH (necessário em containers/VMs mínimas ou após reboot)
install -d -m 0755 -o root -g root /run/sshd
# Valida sintaxe e tenta recarregar o serviço; em caso de falha, executa rollback
if sshd -t; then
  if systemctl reload ssh || systemctl restart ssh; then
    [[ -n "${SSH_BACKUP_FILE}" ]] && rm -f "${SSH_BACKUP_FILE}"
    echo "[OK] Hardening SSH aplicado e validado com sucesso."
  else
    echo "[ERRO] Falha ao recarregar/reiniciar o serviço SSH."
    rollback_ssh
    exit 1
  fi
else
  echo "[ERRO] Falha na validação da configuração SSH (sshd -t)."
  rollback_ssh
  exit 1
fi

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
for _ in {1..5}; do
  if [[ -S /var/run/fail2ban/fail2ban.sock ]]; then
    break
  fi
  sleep 1
done

fail2ban-client status sshd

echo "[SUCESSO] Módulo 02 (Security Hardening) finalizado."