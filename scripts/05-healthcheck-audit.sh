#!/usr/bin/env bash
set -uo pipefail

OK_COUNT=0
WARN_COUNT=0
CRIT_COUNT=0

BACKUP_DIR="${BACKUP_DIR:-/var/backups/nginx}"
BACKUP_MAX_AGE_HOURS="${BACKUP_MAX_AGE_HOURS:-48}"
ADMIN_USER="${ADMIN_USER:-devopsadmin}"
DISK_WARN_PCT="${DISK_WARN_PCT:-80}"
DISK_CRIT_PCT="${DISK_CRIT_PCT:-90}"
REQUIRED_UFW_PORTS="${REQUIRED_UFW_PORTS:-22/tcp 80/tcp 443/tcp}"

pass() {
  OK_COUNT=$((OK_COUNT + 1))
  printf '[OK]   %s - %s\n' "$1" "$2"
}

warn() {
  WARN_COUNT=$((WARN_COUNT + 1))
  printf '[WARN] %s - %s\n' "$1" "$2"
}

fail() {
  CRIT_COUNT=$((CRIT_COUNT + 1))
  printf '[CRIT] %s - %s\n' "$1" "$2"
}

check_services() {
  local svc
  for svc in ufw fail2ban nginx; do
    if systemctl is-active --quiet "$svc"; then
      pass "service:$svc" "ativo (running)"
    else
      fail "service:$svc" "inativo ou com falha"
    fi
  done
}

check_ufw() {
  if ! command -v ufw >/dev/null 2>&1; then
    fail "ufw:binary" "comando ufw não encontrado"
    return
  fi

  local ufw_out
  ufw_out="$(ufw status 2>/dev/null || true)"
  if [[ "$ufw_out" != *"Status: active"* ]]; then
    fail "ufw:status" "firewall não está ativo"
    return
  fi
  pass "ufw:status" "firewall ativo"

  local port
  for port in $REQUIRED_UFW_PORTS; do
    if printf '%s\n' "$ufw_out" | grep -qE "(^|[[:space:]])${port}([[:space:]]|$)"; then
      pass "ufw:rule:$port" "regra presente"
    else
      fail "ufw:rule:$port" "regra ausente no UFW"
    fi
  done
}

check_sshd() {
  if ! command -v sshd >/dev/null 2>&1; then
    fail "sshd:config" "comando sshd não encontrado"
    return
  fi

  if sshd -t >/dev/null 2>&1; then
    pass "sshd:config" "configuração válida (sshd -t)"
  else
    fail "sshd:config" "falha na validação sshd -t"
  fi
}

check_fail2ban() {
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    fail "fail2ban:jail" "comando fail2ban-client não encontrado"
    return
  fi

  if fail2ban-client status sshd >/dev/null 2>&1; then
    pass "fail2ban:jail" "jail sshd ativa"
  else
    fail "fail2ban:jail" "jail sshd inativa ou inacessível"
  fi
}

check_nginx_http() {
  if nginx -t >/dev/null 2>&1; then
    pass "nginx:config" "sintaxe válida (nginx -t)"
  else
    fail "nginx:config" "falha na validação nginx -t"
    return
  fi

  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1 || true)"
  if [[ "$code" =~ ^(200|301|302|401|403)$ ]]; then
    pass "nginx:http" "resposta local HTTP $code"
  else
    fail "nginx:http" "resposta inesperada em 127.0.0.1 (HTTP $code)"
  fi
}

check_backup() {
  if [[ ! -d "$BACKUP_DIR" ]]; then
    fail "backup:dir" "diretório $BACKUP_DIR inexistente"
    return
  fi
  pass "backup:dir" "diretório $BACKUP_DIR presente"

  local latest_tgz latest_sha now_epoch mtime_epoch age_hours
  latest_tgz="$(
    find "$BACKUP_DIR" -maxdepth 1 -type f -name 'backup-*.tar.gz' -printf '%T@ %p\n' 2>/dev/null \
      | sort -nr \
      | head -n 1 \
      | cut -d' ' -f2- || true
  )"

  if [[ -z "$latest_tgz" || ! -s "$latest_tgz" ]]; then
    fail "backup:archive" "nenhum arquivo backup-*.tar.gz válido encontrado"
    return
  fi

  if ! tar -tzf "$latest_tgz" >/dev/null 2>&1; then
    fail "backup:archive" "arquivo corrompido ou ilegível: $(basename "$latest_tgz")"
    return
  fi
  pass "backup:archive" "estrutura íntegra em $(basename "$latest_tgz")"

  latest_sha="${latest_tgz}.sha256"
  if [[ ! -s "$latest_sha" ]]; then
    fail "backup:sha256" "checksum ausente ou vazio para $(basename "$latest_tgz")"
    return
  fi

  if (cd "$(dirname "$latest_tgz")" && sha256sum -c "$(basename "$latest_sha")" >/dev/null 2>&1); then
    pass "backup:sha256" "integridade confirmada em $(basename "$latest_tgz")"
  else
    fail "backup:sha256" "checksum inválido em $(basename "$latest_tgz")"
    return
  fi

  now_epoch="$(date +%s)"
  mtime_epoch="$(stat -c %Y "$latest_tgz")"
  age_hours="$(( (now_epoch - mtime_epoch) / 3600 ))"

  if (( age_hours > BACKUP_MAX_AGE_HOURS )); then
    warn "backup:age" "último backup tem ${age_hours}h (limite: ${BACKUP_MAX_AGE_HOURS}h)"
  else
    pass "backup:age" "idade de ${age_hours}h (limite: ${BACKUP_MAX_AGE_HOURS}h)"
  fi
}

check_disk() {
  local used_pct
  used_pct="$(df -P / | awk 'NR==2 {gsub(/%/,"",$5); print $5}')"
  if [[ -n "$used_pct" ]]; then
    if (( used_pct >= DISK_CRIT_PCT )); then
      fail "disk:/" "uso em ${used_pct}% (limite crítico ${DISK_CRIT_PCT}%)"
    elif (( used_pct >= DISK_WARN_PCT )); then
      warn "disk:/" "uso em ${used_pct}% (limite de alerta ${DISK_WARN_PCT}%)"
    else
      pass "disk:/" "uso em ${used_pct}%"
    fi
  fi
}

main() {
  echo "=== Auditoria e Healthcheck — $(hostname) ==="
  if id "$ADMIN_USER" >/dev/null 2>&1; then
    pass "user:$ADMIN_USER" "usuário administrativo existe"
  else
    warn "user:$ADMIN_USER" "usuário administrativo não encontrado"
  fi

  check_services
  check_ufw
  check_sshd
  check_fail2ban
  check_nginx_http
  check_backup
  check_disk

  echo "--------------------------------------------"
  printf 'Resumo: %d OK | %d WARN | %d CRIT\n' "$OK_COUNT" "$WARN_COUNT" "$CRIT_COUNT"

  if (( CRIT_COUNT > 0 )); then
    exit 1
  fi
  exit 0
}

main "$@"