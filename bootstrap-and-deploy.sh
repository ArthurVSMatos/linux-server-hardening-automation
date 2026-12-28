#!/usr/bin/env bash
set -euo pipefail

VM_USER="ubuntu-server-devops"
VM_HOST="127.0.0.1"
VM_PORT="2222"
SSH_ALIAS="vbox-hardening"
KEY_PATH="$HOME/.ssh/id_ed25519"
PUB_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBVTaOqsUNxrBV63oXEjEVxDQs/P3zEML9gGRZs4JMbj arthur-devops-lab"
REMOTE_DIR="~/linux-server-hardening-automation"

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"

# 1. Garante o atalho SSH no ~/.ssh/config do host
if ! grep -q "Host ${SSH_ALIAS}" "$HOME/.ssh/config" 2>/dev/null; then
  cat <<EOF >> "$HOME/.ssh/config"

Host ${SSH_ALIAS}
    HostName ${VM_HOST}
    User ${VM_USER}
    Port ${VM_PORT}
    IdentityFile ${KEY_PATH}
    IdentitiesOnly yes
EOF
  chmod 600 "$HOME/.ssh/config"
fi

# 2. Tenta instalar a chave publica na VM (pede senha apenas se a chave ainda nao estiver la e o servidor aceitar senha)
ssh -p "${VM_PORT}" -o StrictHostKeyChecking=accept-new "${VM_USER}@${VM_HOST}" \
  "mkdir -p ~/.ssh && chmod 700 ~/.ssh && grep -qxF '${PUB_KEY}' ~/.ssh/authorized_keys 2>/dev/null || echo '${PUB_KEY}' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys"

# 3. Garante permissao do .env local e envia o projeto para a VM
chmod 600 .env
rsync -avz --delete \
  --exclude='.git' \
  --exclude='.vagrant' \
  --exclude='bootstrap-and-deploy.sh' \
  ./ "${SSH_ALIAS}:${REMOTE_DIR}/"

# 4. Executa o install.sh na VM
ssh -t "${SSH_ALIAS}" "cd ${REMOTE_DIR} && chmod 600 .env && sudo ./install.sh"