#!/usr/bin/env bash
set -euo pipefail 
#set -e = exit on error (quando algum comando falhar)
#set -u = exit on unset variable (quando alguma variável não estiver definida)
#set -o pipefail = exit on pipeline error (quando algum comando em um pipeline falhar)

# Garante execução como root
#O usuário root possui UID (User ID) igual a 0.
#(EUID): determina a identidade utilizada para verificar permissões durante a execução.
if [[ "$EUID" -ne 0 ]]; then
  echo "[ERRO] Este script deve ser executado como root."
  exit 1
fi


#O operador :? significa: Se a variável não estiver definida ou estiver vazia, gere um erro utilizando a mensagem informada.
: "${ADMIN_USER:?Variável ADMIN_USER não definida}"
: "${SERVER_NAME:?Variável SERVER_NAME não definida}"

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

# Permite sudo sem senha para automações (opcional, padrão em instâncias cloud como AWS EC2)
SUDOERS_FILE="/etc/sudoers.d/90-${ADMIN_USER}-nopasswd"
if [[ ! -f "${SUDOERS_FILE}" ]]; then
  echo "${ADMIN_USER} ALL=(ALL) NOPASSWD:ALL" > "${SUDOERS_FILE}"
  chmod 0440 "${SUDOERS_FILE}"
  echo "[OK] Privilégio sudo configurado em ${SUDOERS_FILE}."
fi

# Configura diretório .ssh e injeta chave pública se fornecida no .env
USER_HOME=$(eval echo "~${ADMIN_USER}")
SSH_DIR="${USER_HOME}/.ssh"
AUTH_KEYS="${SSH_DIR}/authorized_keys"

mkdir -p "${SSH_DIR}"
touch "${AUTH_KEYS}"
chmod 700 "${SSH_DIR}"
chmod 600 "${AUTH_KEYS}"
chown -R "${ADMIN_USER}:${ADMIN_USER}" "${SSH_DIR}"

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
