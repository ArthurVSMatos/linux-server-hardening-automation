#!/usr/bin/env bats

setup() {
  TEST_DIR="$(mktemp -d)"
  cp "${BATS_TEST_DIRNAME}/../install.sh" "${TEST_DIR}/install.sh"
  chmod +x "${TEST_DIR}/install.sh"
}

teardown() {
  rm -rf "${TEST_DIR}"
}

@test "Deve falhar se executado sem privilégios de root" {
  run bash "${TEST_DIR}/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Execute este script como root"* ]]
}

@test "Deve rejeitar .env com permissões inseguras (644)" {
  cat << 'EOF' > "${TEST_DIR}/.env"
SERVER_NAME="srv-test-01"
EOF
  chmod 644 "${TEST_DIR}/.env"

  run sudo bash "${TEST_DIR}/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Permissões inseguras"* ]]
}

@test "Deve rejeitar .env que seja um link simbólico (symlink)" {
  echo 'SERVER_NAME="srv-test-01"' > "${TEST_DIR}/real.env"
  chmod 600 "${TEST_DIR}/real.env"
  ln -s "${TEST_DIR}/real.env" "${TEST_DIR}/.env"

  run sudo bash "${TEST_DIR}/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"não pode ser symlink"* ]]
}

@test "Deve rejeitar variável fora da allowlist no .env" {
  cat << 'EOF' > "${TEST_DIR}/.env"
MALICIOUS_VAR="rm -rf /"
EOF
  chmod 600 "${TEST_DIR}/.env"

  run sudo bash "${TEST_DIR}/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Variável não permitida"* ]]
}

@test "Deve abortar (Fail-Fast) quando ADMIN_USER=root ou SSH_PORT inválida" {
  cat << 'EOF' > "${TEST_DIR}/.env"
SERVER_NAME="srv-test-01"
ADMIN_USER="root"
SSH_PORT="99999"
SSH_PUBLIC_KEY="chave-invalida"
BACKUP_DIR="/etc/nginx"
RETENTION_DAYS="0"
EOF
  chmod 600 "${TEST_DIR}/.env"

  run sudo bash "${TEST_DIR}/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"[ABORTADO]"* ]]
}

@test "Deve passar na validação semântica com .env válido (sem módulos em scripts/)" {
  cat << 'EOF' > "${TEST_DIR}/.env"
SERVER_NAME="srv-web-prod-01"
ADMIN_USER="devopsadmin"
SSH_PORT="22"
SSH_PUBLIC_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockKeyForTestingOnly1234567890 test@lab"
BACKUP_DIR="/var/backups/nginx"
RETENTION_DAYS="7"
EOF
  chmod 600 "${TEST_DIR}/.env"

  run sudo bash "${TEST_DIR}/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[OK] Todas as variáveis passaram na validação semântica."* ]]
}