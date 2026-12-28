#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# 01-system-setup.sh - Provisionamento Base do Sistema
# ==============================================================================
# Responsabilidades:
#   1. Configurar hostname do servidor.
#   2. Atualizar pacotes do sistema em modo não-interativo.
#   3. Instalar pacotes essenciais de infraestrutura e segurança.
#   4. Criar/reconciliar usuário administrador, política de sudo e chave SSH.
# ==============================================================================

# Garante execução como root (UID 0)
if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Este script deve ser executado como root."
  exit 1
fi

# Valida variáveis obrigatórias vindas do orquestrador
: "${ADMIN_USER:?Variável ADMIN_USER não definida}"
: "${SERVER_NAME:?Variável SERVER_NAME não definida}"

# Por padrão, exige senha no sudo (mais seguro). Defina "true" no .env apenas se necessário.
ENABLE_SUDO_NOPASSWD="${ENABLE_SUDO_NOPASSWD:-false}"

echo "[1/4] Configurando hostname do servidor para: ${SERVER_NAME}..."
hostnamectl set-hostname "${SERVER_NAME}"

echo "[2/4] Atualizando índices e pacotes do sistema (modo não-interativo)..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold"

echo "[3/4] Instalando pacotes essenciais de infraestrutura e segurança..."
PACKAGES=(
  curl
  wget
  git
  vim
  htop
  unzip
  ca-certificates
  gnupg
  lsb-release
  ufw
  fail2ban
  nginx
)
apt-get install -y "${PACKAGES[@]}"

echo "[4/4] Configurando usuário administrador idempotente: ${ADMIN_USER}..."
if id "${ADMIN_USER}" &>/dev/null; then
  echo "[INFO] Usuário '${ADMIN_USER}' já existe. Garantindo grupo sudo..."
  usermod -aG sudo "${ADMIN_USER}"
else
  useradd -m -s /bin/bash -G sudo "${ADMIN_USER}"
  echo "[OK] Usuário '${ADMIN_USER}' criado e adicionado ao grupo sudo."
fi

# Reconciliação idempotente do sudoers (com validação prévia via visudo)
SUDOERS_FILE="/etc/sudoers.d/90-${ADMIN_USER}-nopasswd"
if [[ "${ENABLE_SUDO_NOPASSWD}" == "true" ]]; then
  TMP_SUDOERS="$(mktemp)"
  chmod 0440 "${TMP_SUDOERS}"
  printf '%s ALL=(ALL) NOPASSWD:ALL\n' "${ADMIN_USER}" > "${TMP_SUDOERS}"

  # Valida a sintaxe antes de mover para /etc/sudoers.d/ (evita quebrar o sudo)
  if visudo -cf "${TMP_SUDOERS}" >/dev/null; then
    install -m 0440 -o root -g root "${TMP_SUDOERS}" "${SUDOERS_FILE}"
    rm -f "${TMP_SUDOERS}"
    echo "[AVISO] Privilégio sudo NOPASSWD aplicado em ${SUDOERS_FILE} (conforme ENABLE_SUDO_NOPASSWD=true)."
  else
    rm -f "${TMP_SUDOERS}"
    echo "[ERRO] Falha na validação de sintaxe do arquivo sudoers."
    exit 1
  fi
else
  # Garante remoção caso tenha sido ativado anteriormente e depois revertido
  if [[ -e "${SUDOERS_FILE}" ]]; then
    rm -f "${SUDOERS_FILE}"
    echo "[OK] Regra NOPASSWD removida (${SUDOERS_FILE}). Sudo exige senha."
  else
    echo "[OK] Política segura mantida: sudo exige senha para '${ADMIN_USER}'."
  fi
fi

# Obtém o diretório home de forma segura (sem eval) via banco de usuários do sistema
USER_HOME="$(getent passwd "${ADMIN_USER}" | cut -d: -f6)"
if [[ -z "${USER_HOME}" || ! -d "${USER_HOME}" ]]; then
  echo "[ERRO] Diretório home inválido ou inexistente para '${ADMIN_USER}': '${USER_HOME}'."
  exit 1
fi

SSH_DIR="${USER_HOME}/.ssh"
AUTH_KEYS="${SSH_DIR}/authorized_keys"

install -d -m 0700 -o "${ADMIN_USER}" -g "${ADMIN_USER}" "${SSH_DIR}"
touch "${AUTH_KEYS}"
chown "${ADMIN_USER}:${ADMIN_USER}" "${AUTH_KEYS}"
chmod 0600 "${AUTH_KEYS}"

if [[ -n "${SSH_PUBLIC_KEY:-}" ]]; then
  if ! grep -qxF "${SSH_PUBLIC_KEY}" "${AUTH_KEYS}"; then
    echo "${SSH_PUBLIC_KEY}" >> "${AUTH_KEYS}"
    echo "[OK] Chave pública SSH adicionada para '${ADMIN_USER}'."
  else
    echo "[INFO] Chave pública SSH já estava configurada."
  fi
else
  echo "[AVISO] Variável SSH_PUBLIC_KEY vazia. Lembre-se de adicionar uma chave antes de desativar login por senha."
fi

echo "[SUCESSO] Módulo 01 (System Setup) finalizado."