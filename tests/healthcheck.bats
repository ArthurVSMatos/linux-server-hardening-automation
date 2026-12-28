#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  SCRIPT_PATH="$REPO_ROOT/scripts/05-healthcheck-audit.sh"

  TEST_WORK="$BATS_TMPDIR/work_$$"
  MOCK_BIN="$TEST_WORK/bin"
  MOCK_BACKUP_DIR="$TEST_WORK/backups/nginx"
  STAGE_SRC="$TEST_WORK/src"

  mkdir -p "$MOCK_BIN" "$MOCK_BACKUP_DIR" "$STAGE_SRC"

  printf 'fake-nginx-backup-content\n' > "$STAGE_SRC/sample.txt"
  tar -czf "$MOCK_BACKUP_DIR/backup-srv-web-prod-01-20261228-020000.tar.gz" -C "$STAGE_SRC" sample.txt
  (
    cd "$MOCK_BACKUP_DIR" || exit 1
    sha256sum backup-srv-web-prod-01-20261228-020000.tar.gz > backup-srv-web-prod-01-20261228-020000.tar.gz.sha256
  )

  cat <<'EOF' > "$MOCK_BIN/hostname"
#!/usr/bin/env bash
echo "srv-web-prod-01"
EOF

  cat <<'EOF' > "$MOCK_BIN/id"
#!/usr/bin/env bash
exit 0
EOF

  cat <<'EOF' > "$MOCK_BIN/systemctl"
#!/usr/bin/env bash
if [[ "${1:-}" == "is-active" && "${2:-}" == "--quiet" ]]; then
  exit 0
fi
exit 0
EOF

  cat <<'EOF' > "$MOCK_BIN/ufw"
#!/usr/bin/env bash
if [[ "${1:-}" == "status" ]]; then
  cat <<'UFW_OUT'
Status: active

To                         Action      From
--                         ------      ----
22/tcp                     ALLOW       Anywhere
80/tcp                     ALLOW       Anywhere
443/tcp                    ALLOW       Anywhere
UFW_OUT
  exit 0
fi
exit 0
EOF

  cat <<'EOF' > "$MOCK_BIN/sshd"
#!/usr/bin/env bash
if [[ "${1:-}" == "-t" ]]; then
  exit 0
fi
exit 0
EOF

  cat <<'EOF' > "$MOCK_BIN/fail2ban-client"
#!/usr/bin/env bash
if [[ "${1:-}" == "status" && "${2:-}" == "sshd" ]]; then
  echo "Status for the jail: sshd"
  exit 0
fi
exit 1
EOF

  cat <<'EOF' > "$MOCK_BIN/nginx"
#!/usr/bin/env bash
if [[ "${1:-}" == "-t" ]]; then
  exit 0
fi
exit 0
EOF

  cat <<'EOF' > "$MOCK_BIN/curl"
#!/usr/bin/env bash
echo "200"
exit 0
EOF

  cat <<'EOF' > "$MOCK_BIN/df"
#!/usr/bin/env bash
echo "Filesystem 1K-blocks Used Available Use% Mounted on"
echo "/dev/sda1   20480000  4096000  16384000  20% /"
EOF

  chmod +x "$MOCK_BIN"/*

  export PATH="$MOCK_BIN:$PATH"
  export BACKUP_DIR="$MOCK_BACKUP_DIR"
  export ADMIN_USER="devopsadmin"
  export DISK_WARN_PCT="80"
  export DISK_CRIT_PCT="90"
  export REQUIRED_UFW_PORTS="22/tcp 80/tcp 443/tcp"
}

teardown() {
  rm -rf "$TEST_WORK"
}

@test "Deve retornar OK (exit 0) quando todos os serviços, segurança, backup e disco estiverem saudáveis" {
  run bash "$SCRIPT_PATH"

  [ "$status" -eq 0 ]
  [[ "$output" == *"[OK]   service:ufw - ativo (running)"* ]]
  [[ "$output" == *"[OK]   ufw:status - firewall ativo"* ]]
  [[ "$output" == *"[OK]   ufw:rule:22/tcp - regra presente"* ]]
  [[ "$output" == *"[OK]   ufw:rule:80/tcp - regra presente"* ]]
  [[ "$output" == *"[OK]   ufw:rule:443/tcp - regra presente"* ]]
  [[ "$output" == *"[OK]   sshd:config - configuração válida (sshd -t)"* ]]
  [[ "$output" == *"[OK]   fail2ban:jail - jail sshd ativa"* ]]
  [[ "$output" == *"[OK]   nginx:http - resposta local HTTP 200"* ]]
  [[ "$output" == *"[OK]   backup:sha256 - integridade confirmada"* ]]
  [[ "$output" == *"Resumo: "*" OK | 0 WARN | 0 CRIT"* ]]
}

@test "Deve retornar WARN (exit 0) quando o uso de disco atingir o limite de alerta sem crítico" {
  cat <<'EOF' > "$MOCK_BIN/df"
#!/usr/bin/env bash
echo "Filesystem 1K-blocks Used Available Use% Mounted on"
echo "/dev/sda1   20480000 17408000   3072000  85% /"
EOF
  chmod +x "$MOCK_BIN/df"

  run bash "$SCRIPT_PATH"

  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN] disk:/ - uso em 85%"* ]]
  [[ "$output" == *"| 1 WARN | 0 CRIT"* ]]
}

@test "Deve retornar CRIT (exit 1) quando faltar regra obrigatória no UFW" {
  cat <<'EOF' > "$MOCK_BIN/ufw"
#!/usr/bin/env bash
cat <<'UFW_OUT'
Status: active

To                         Action      From
--                         ------      ----
22/tcp                     ALLOW       Anywhere
80/tcp                     ALLOW       Anywhere
UFW_OUT
EOF
  chmod +x "$MOCK_BIN/ufw"

  run bash "$SCRIPT_PATH"

  [ "$status" -eq 1 ]
  [[ "$output" == *"[CRIT] ufw:rule:443/tcp - regra ausente no UFW"* ]]
}

@test "Deve retornar CRIT (exit 1) quando sshd -t falhar" {
  cat <<'EOF' > "$MOCK_BIN/sshd"
#!/usr/bin/env bash
exit 1
EOF
  chmod +x "$MOCK_BIN/sshd"

  run bash "$SCRIPT_PATH"

  [ "$status" -eq 1 ]
  [[ "$output" == *"[CRIT] sshd:config - falha na validação sshd -t"* ]]
}

@test "Deve retornar CRIT (exit 1) quando a jail sshd do Fail2ban estiver inativa" {
  cat <<'EOF' > "$MOCK_BIN/fail2ban-client"
#!/usr/bin/env bash
exit 1
EOF
  chmod +x "$MOCK_BIN/fail2ban-client"

  run bash "$SCRIPT_PATH"

  [ "$status" -eq 1 ]
  [[ "$output" == *"[CRIT] fail2ban:jail - jail sshd inativa ou inacessível"* ]]
}

@test "Deve retornar CRIT (exit 1) quando um serviço crítico como nginx estiver inativo" {
  cat <<'EOF' > "$MOCK_BIN/systemctl"
#!/usr/bin/env bash
if [[ "${1:-}" == "is-active" && "${2:-}" == "--quiet" && "${3:-}" == "nginx" ]]; then
  exit 1
fi
exit 0
EOF
  chmod +x "$MOCK_BIN/systemctl"

  run bash "$SCRIPT_PATH"

  [ "$status" -eq 1 ]
  [[ "$output" == *"[CRIT] service:nginx - inativo ou com falha"* ]]
}

@test "Deve retornar CRIT (exit 1) quando o checksum SHA-256 do backup falhar" {
  local tamper_src="$TEST_WORK/tamper_src"
  mkdir -p "$tamper_src"
  printf 'conteudo-adulterado\n' > "$tamper_src/sample.txt"
  tar -czf "$MOCK_BACKUP_DIR/backup-srv-web-prod-01-20261228-020000.tar.gz" -C "$tamper_src" sample.txt

  run bash "$SCRIPT_PATH"

  [ "$status" -eq 1 ]
  [[ "$output" == *"[CRIT] backup:sha256 - checksum inválido"* ]]
}

@test "Deve retornar CRIT (exit 1) quando o disco ultrapassar o limite crítico" {
  cat <<'EOF' > "$MOCK_BIN/df"
#!/usr/bin/env bash
echo "Filesystem 1K-blocks Used Available Use% Mounted on"
echo "/dev/sda1   20480000 19456000   1024000  95% /"
EOF
  chmod +x "$MOCK_BIN/df"

  run bash "$SCRIPT_PATH"

  [ "$status" -eq 1 ]
  [[ "$output" == *"[CRIT] disk:/ - uso em 95%"* ]]
}