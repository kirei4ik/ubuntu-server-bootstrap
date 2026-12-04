#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${TMPDIR:-/tmp}/ubuntu-bootstrap"
STATE_FILE="$STATE_DIR/state.json"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ubuntu-bootstrap.XXXXXX")"
INVENTORY_FILE="$TMP_DIR/inventory.yml"
VARS_FILE="$TMP_DIR/vars.yml"
KNOWN_HOSTS_FILE="$TMP_DIR/known_hosts"
KEYSCAN_ERROR_FILE="$TMP_DIR/known_hosts.error"
trap 'rm -rf "$TMP_DIR"' EXIT
umask 077
mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

die() {
  echo "Ошибка: $*" >&2
  exit 1
}

if [[ "${1:-}" == "audit" ]]; then
  shift
  AUDIT_INVENTORY=""
  AUDIT_OUTPUT="reports"
  AUDIT_PROFILES="base"
  while (($# > 0)); do
    case "$1" in
      -i|--inventory)
        [[ $# -ge 2 ]] || die "после $1 требуется путь к inventory"
        AUDIT_INVENTORY="$2"
        shift 2
        ;;
      --output)
        [[ $# -ge 2 ]] || die "после --output требуется каталог"
        AUDIT_OUTPUT="$2"
        shift 2
        ;;
      --profiles)
        [[ $# -ge 2 ]] || die "после --profiles требуется список"
        AUDIT_PROFILES="$2"
        shift 2
        ;;
      --help|-h)
        cat <<'EOF'
Использование:
  ./bootstrap.sh audit -i inventory.yml [--profiles base,docker] [--output reports]

Режим audit только собирает данные и создаёт Markdown/JSON-отчёты на контроллере.
EOF
        exit 0
        ;;
      *) die "неизвестный параметр audit: $1" ;;
    esac
  done
  [[ -n "$AUDIT_INVENTORY" ]] || die "укажите inventory через -i или --inventory"
  command -v ansible-playbook >/dev/null 2>&1 || die "не найден ansible-playbook"
  IFS=',' read -r -a AUDIT_PROFILE_ARRAY <<< "$AUDIT_PROFILES"
  AUDIT_PROFILE_JSON="["
  for profile in "${AUDIT_PROFILE_ARRAY[@]}"; do
    [[ "$profile" =~ ^[a-z0-9-]+$ ]] || die "некорректный профиль: $profile"
    AUDIT_PROFILE_JSON+="'$profile',"
  done
  AUDIT_PROFILE_JSON="${AUDIT_PROFILE_JSON%,}]"
  exec ansible-playbook -i "$AUDIT_INVENTORY" "$PROJECT_DIR/playbook_audit.yaml" \
    -e "audit_output_dir=$AUDIT_OUTPUT" \
    -e "server_profiles=$AUDIT_PROFILE_JSON"
fi

if [[ "${1:-}" == "servers" ]]; then
  shift
  command -v python3 >/dev/null 2>&1 || die "не найден python3 для реестра серверов"
  exec python3 "$PROJECT_DIR/server_registry.py" "$@"
fi

if [[ "${1:-}" == "events" || "${1:-}" == "protection" || "${1:-}" == "remediate" ]]; then
  MAINTENANCE_MODE="$1"
  shift
  MAINTENANCE_INVENTORY=""
  MAINTENANCE_OUTPUT="reports"
  MAINTENANCE_SINCE="24 hours ago"
  MAINTENANCE_ACTIONS=""
  MAINTENANCE_APPLY=false
  while (($# > 0)); do
    case "$1" in
      -i|--inventory)
        [[ $# -ge 2 ]] || die "после $1 требуется путь к inventory"
        MAINTENANCE_INVENTORY="$2"
        shift 2
        ;;
      --output)
        [[ $# -ge 2 ]] || die "после --output требуется каталог"
        MAINTENANCE_OUTPUT="$2"
        shift 2
        ;;
      --since)
        [[ $# -ge 2 ]] || die "после --since требуется период"
        MAINTENANCE_SINCE="$2"
        shift 2
        ;;
      --actions)
        [[ $# -ge 2 ]] || die "после --actions требуется список ID"
        MAINTENANCE_ACTIONS="$2"
        shift 2
        ;;
      --apply)
        MAINTENANCE_APPLY=true
        shift
        ;;
      --help|-h)
        cat <<'EOF'
Использование:
  ./bootstrap.sh events -i inventory.yml [--since "24 hours ago"] [--output reports]
  ./bootstrap.sh protection -i inventory.yml [--output reports]
  ./bootstrap.sh remediate -i inventory.yml --actions SSH-03 [--apply]
EOF
        exit 0
        ;;
      *) die "неизвестный параметр $MAINTENANCE_MODE: $1" ;;
    esac
  done
  [[ -n "$MAINTENANCE_INVENTORY" ]] || die "укажите inventory через -i или --inventory"
  command -v ansible-playbook >/dev/null 2>&1 || die "не найден ansible-playbook"
  case "$MAINTENANCE_MODE" in
    events)
      exec ansible-playbook -i "$MAINTENANCE_INVENTORY" "$PROJECT_DIR/playbook_events.yaml" \
        -e "events_output_dir=$MAINTENANCE_OUTPUT" -e "events_since=$MAINTENANCE_SINCE"
      ;;
    protection)
      exec ansible-playbook -i "$MAINTENANCE_INVENTORY" "$PROJECT_DIR/playbook_protection_status.yaml" \
        -e "protection_output_dir=$MAINTENANCE_OUTPUT"
      ;;
    remediate)
      [[ -n "$MAINTENANCE_ACTIONS" ]] || die "укажите --actions, например SSH-03"
      IFS=',' read -r -a ACTION_ARRAY <<< "$MAINTENANCE_ACTIONS"
      ACTION_JSON="["
      for action in "${ACTION_ARRAY[@]}"; do
        [[ "$action" =~ ^(SSH-02|SSH-03|LOG-01)$ ]] || die "исправление не разрешено: $action"
        ACTION_JSON+="'$action',"
      done
      ACTION_JSON="${ACTION_JSON%,}]"
      exec ansible-playbook -i "$MAINTENANCE_INVENTORY" "$PROJECT_DIR/playbook_remediate.yaml" \
        -e "remediation_actions=$ACTION_JSON" -e "apply_remediations=$MAINTENANCE_APPLY"
      ;;
  esac
fi

quote_yaml() {
  local value="$1"
  value="${value//\'/\'\'}"
  printf "'%s'" "$value"
}

valid_username() {
  [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

valid_hostname() {
  [[ "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]{0,62}$ ]]
}

valid_public_key() {
  [[ "$1" =~ ^(ssh-ed25519|ssh-rsa|ecdsa-[^[:space:]]+|sk-[^[:space:]]+)[[:space:]]+[A-Za-z0-9+/=]+([[:space:]]+.*)?$ ]]
}

save_input_state() {
  python3 "$PROJECT_DIR/bootstrap_state.py" save "$STATE_FILE" \
    "$SERVER_ADDRESS" "$SERVER_PORT" "$ROOT_USER" "$STATE_ROOT_PASSWORD" "$SERVER_HOSTNAME" \
    "$PRIMARY_USER" "$PRIMARY_KEY" "$USERS_YAML" "$USERS_SUMMARY" "$FIREWALL_RULES" \
    "$FIREWALL_SUMMARY" "$BOOTSTRAP_STEP"
}

run_ansible_with_retry() {
  local log_file="$TMP_DIR/ansible-attempt.log"
  local attempt=1
  local max_attempts=3

  while (( attempt <= max_attempts )); do
    if ANSIBLE_HOST_KEY_CHECKING=True \
      ANSIBLE_SSH_ARGS="-o UserKnownHostsFile=$KNOWN_HOSTS_FILE -o StrictHostKeyChecking=yes -o ConnectTimeout=10 -o ConnectionAttempts=3 -o ControlMaster=no -o ControlPath=none" \
      ansible-playbook "$@" 2>&1 | tee "$log_file"; then
      return 0
    fi

    if (( attempt == max_attempts )) || \
      ! grep -Eq 'UNREACHABLE|Failed to connect to the host via ssh|Connection closed by|Connection refused|Connection timed out' "$log_file"; then
      return 1
    fi

    echo "SSH-соединение временно прервано. Повторная попытка через 10 секунд ($((attempt + 1))/$max_attempts)..." >&2
    sleep 10
    attempt=$((attempt + 1))
  done
}

command -v ansible-playbook >/dev/null 2>&1 || die "не найден ansible-playbook"
command -v ssh >/dev/null 2>&1 || die "не найден ssh"
command -v ssh-keyscan >/dev/null 2>&1 || die "не найден ssh-keyscan"
command -v ssh-keygen >/dev/null 2>&1 || die "не найден ssh-keygen"
command -v python3 >/dev/null 2>&1 || die "не найден python3 для безопасного хранения состояния"

RESUME_STATE=false
if [[ -f "$STATE_FILE" ]]; then
  echo "Найдены сохранённые данные незавершённого bootstrap."
  read -r -p "Продолжить с ними? [Y/n]: " RESUME_CONFIRM
  if [[ ! "${RESUME_CONFIRM:-Y}" =~ ^([nN]|[nN][oO])$ ]]; then
    STATE_VALUES=()
    while IFS= read -r -d '' state_value; do
      STATE_VALUES+=("$state_value")
    done < <(python3 "$PROJECT_DIR/bootstrap_state.py" load "$STATE_FILE")
    ((${#STATE_VALUES[@]} == 12)) || die "повреждено сохранённое состояние"
    SERVER_ADDRESS="${STATE_VALUES[0]}"
    SERVER_PORT="${STATE_VALUES[1]}"
    ROOT_USER="${STATE_VALUES[2]}"
    ROOT_PASSWORD="${STATE_VALUES[3]}"
    SERVER_HOSTNAME="${STATE_VALUES[4]}"
    PRIMARY_USER="${STATE_VALUES[5]}"
    PRIMARY_KEY="${STATE_VALUES[6]}"
    USERS_YAML="${STATE_VALUES[7]}"
    USERS_SUMMARY="${STATE_VALUES[8]}"
    FIREWALL_RULES="${STATE_VALUES[9]}"
    FIREWALL_SUMMARY="${STATE_VALUES[10]}"
    BOOTSTRAP_STEP="${STATE_VALUES[11]}"
    SERVER_PORT="${SERVER_PORT:-22}"
    STATE_ROOT_PASSWORD="$ROOT_PASSWORD"
    if [[ -z "$ROOT_PASSWORD" ]]; then
      read -r -s -p "Пароль пользователя $ROOT_USER для продолжения: " ROOT_PASSWORD
      printf '\n'
      [[ -n "$ROOT_PASSWORD" ]] || die "пароль не может быть пустым"
      STATE_ROOT_PASSWORD="$ROOT_PASSWORD"
    fi
    RESUME_STATE=true
  else
    rm -f "$STATE_FILE"
  fi
fi

if [[ "$RESUME_STATE" == false ]]; then
  read -r -p "IP или hostname сервера: " SERVER_ADDRESS
  [[ -n "$SERVER_ADDRESS" ]] || die "адрес сервера не может быть пустым"

  read -r -p "SSH-порт [22]: " SERVER_PORT
  SERVER_PORT="${SERVER_PORT:-22}"
  [[ "$SERVER_PORT" =~ ^[0-9]+$ ]] && (( SERVER_PORT >= 1 && SERVER_PORT <= 65535 )) || die "некорректный SSH-порт"

  read -r -p "Root-пользователь [root]: " ROOT_USER
  ROOT_USER="${ROOT_USER:-root}"
  read -r -s -p "Пароль пользователя $ROOT_USER: " ROOT_PASSWORD
  printf '\n'
  [[ -n "$ROOT_PASSWORD" ]] || die "пароль не может быть пустым"
  read -r -p "Сохранить пароль в локальном состоянии (файл 0600)? [y/N]: " SAVE_PASSWORD
  if [[ "${SAVE_PASSWORD:-N}" =~ ^([yY]|[yY][eE][sS])$ ]]; then
    STATE_ROOT_PASSWORD="$ROOT_PASSWORD"
  else
    STATE_ROOT_PASSWORD=""
    echo "Пароль не будет сохранён; после прерывания его потребуется ввести повторно."
  fi

  DEFAULT_HOSTNAME="${SERVER_ADDRESS//./-}"
  read -r -p "Hostname [$DEFAULT_HOSTNAME]: " SERVER_HOSTNAME
  SERVER_HOSTNAME="${SERVER_HOSTNAME:-$DEFAULT_HOSTNAME}"
  valid_hostname "$SERVER_HOSTNAME" || die "некорректный hostname"

  read -r -p "Имя основного администратора [bestadmin]: " PRIMARY_USER
  PRIMARY_USER="${PRIMARY_USER:-bestadmin}"
  valid_username "$PRIMARY_USER" || die "некорректное имя пользователя"

  read -r -p "Публичный SSH-ключ для $PRIMARY_USER: " PRIMARY_KEY
  valid_public_key "$PRIMARY_KEY" || die "некорректный формат публичного SSH-ключа"

  USERS_YAML="  - name: $(quote_yaml "$PRIMARY_USER")\n    ssh_key: $(quote_yaml "$PRIMARY_KEY")\n    groups: [\"sudo\"]\n    shell: /bin/bash\n"
  USERS_SUMMARY="  - $PRIMARY_USER (admin)\n"

  while true; do
    read -r -p "Добавить ещё пользователя? [y/N]: " ADD_USER
    case "${ADD_USER:-N}" in
      y|Y|yes|Yes)
        read -r -p "Имя пользователя: " USER_NAME
        valid_username "$USER_NAME" || die "некорректное имя пользователя"
        [[ "$USER_NAME" != "$PRIMARY_USER" ]] || die "пользователь уже добавлен"
        read -r -p "Роль (admin/user) [user]: " USER_ROLE
        USER_ROLE="${USER_ROLE:-user}"
        [[ "$USER_ROLE" == "admin" || "$USER_ROLE" == "user" ]] || die "роль должна быть admin или user"
        read -r -p "Публичный SSH-ключ для $USER_NAME: " USER_KEY
        valid_public_key "$USER_KEY" || die "некорректный формат публичного SSH-ключа"
        if [[ "$USER_ROLE" == "admin" ]]; then
          USER_GROUPS='["sudo"]'
        else
          USER_GROUPS='[]'
        fi
        USERS_YAML+="  - name: $(quote_yaml "$USER_NAME")\n    ssh_key: $(quote_yaml "$USER_KEY")\n    groups: $USER_GROUPS\n    shell: /bin/bash\n"
        USERS_SUMMARY+="  - $USER_NAME ($USER_ROLE)\n"
        ;;
      n|N|no|No|'')
        break
        ;;
      *)
        echo "Введите y или n."
        ;;
    esac
  done

  FIREWALL_RULES="  - port: '22'\n    proto: tcp\n    comment: 'SSH доступ'\n"
  FIREWALL_SUMMARY="  - 22/tcp — SSH (обязательно)\n"
  while true; do
    read -r -p "Добавить дополнительный входящий порт (кроме SSH 22/tcp)? [y/N]: " ADD_PORT
    case "${ADD_PORT:-N}" in
      y|Y|yes|Yes)
        read -r -p "Порт (например 80 или 443): " PORT
        [[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT >= 1 && PORT <= 65535 )) || die "некорректный порт"
        read -r -p "Протокол (tcp/udp) [tcp]: " PROTO
        PROTO="${PROTO:-tcp}"
        [[ "$PROTO" == "tcp" || "$PROTO" == "udp" ]] || die "протокол должен быть tcp или udp"
        read -r -p "Комментарий [custom]: " COMMENT
        COMMENT="${COMMENT:-custom}"
        FIREWALL_RULES+="  - port: $(quote_yaml "$PORT")\n    proto: $(quote_yaml "$PROTO")\n    comment: $(quote_yaml "$COMMENT")\n"
        FIREWALL_SUMMARY+="  - $PORT/$PROTO — $COMMENT\n"
        ;;
      n|N|no|No|'')
        break
        ;;
      *)
        echo "Введите y или n."
        ;;
    esac
  done

  BOOTSTRAP_STEP="input_saved"
  save_input_state
  echo "Введённые данные сохранены во временный файл для возможности продолжить."
fi

echo
echo "Проверка host key сервера"
if ! ssh-keyscan -T 10 -p "$SERVER_PORT" -t ed25519,ecdsa,rsa "$SERVER_ADDRESS" \
  >"$KNOWN_HOSTS_FILE" 2>"$KEYSCAN_ERROR_FILE"; then
  echo "Не удалось получить host key сервера." >&2
  if [[ -s "$KEYSCAN_ERROR_FILE" ]]; then
    echo "Причина от ssh-keyscan:" >&2
    sed 's/^/  /' "$KEYSCAN_ERROR_FILE" >&2
  fi
  echo "Проверьте адрес сервера, доступность TCP-порта $SERVER_PORT и запущенный SSH-сервис." >&2
  exit 1
fi
[[ -s "$KNOWN_HOSTS_FILE" ]] || die "сервер не вернул host key"
echo "Полученные fingerprints:"
ssh-keygen -lf "$KNOWN_HOSTS_FILE" -E sha256
read -r -p "Сверьте fingerprint с панелью провайдера и подтвердите? [y/N]: " HOST_KEY_CONFIRM
[[ "${HOST_KEY_CONFIRM:-N}" =~ ^([yY]|[yY][eE][sS])$ ]] \
  || { echo "Настройка отменена: host key не подтверждён."; exit 0; }

cat >"$INVENTORY_FILE" <<EOF
all:
  hosts:
    target:
      ansible_host: $(quote_yaml "$SERVER_ADDRESS")
      ansible_user: $(quote_yaml "$ROOT_USER")
      ansible_password: $(quote_yaml "$ROOT_PASSWORD")
      ansible_port: $(quote_yaml "$SERVER_PORT")
EOF

{
  printf 'bootstrap_hostname: %s\n' "$(quote_yaml "$SERVER_HOSTNAME")"
  printf 'bootstrap_users:\n'
  printf '%b' "$USERS_YAML"
  printf 'bootstrap_firewall_rules:\n'
  printf '%b' "$FIREWALL_RULES"
} >"$VARS_FILE"

cat <<EOF

Будет настроен сервер:
  Адрес: $SERVER_ADDRESS
  SSH-порт: $SERVER_PORT
  Hostname: $SERVER_HOSTNAME

Пользователи:
$(printf '%b' "$USERS_SUMMARY")
SSH после настройки:
  root SSH: запрещён
  Вход по паролю: запрещён
  Вход: только по SSH-ключам

UFW — разрешённые входящие подключения:
$(printf '%b' "$FIREWALL_SUMMARY")
Все дополнительные порты добавляются к обязательному SSH-порту 22.

Будут применены:
  - UFW, fail2ban, auditd, AppArmor
  - timezone, locale, chrony
  - logrotate/journald, sysctl и swap
  - обновление системы

Будут установлены:
  curl, git, htop, vim, tmux, ufw, fail2ban,
  apparmor, auditd, chrony, logrotate, rsync, ca-certificates

Monitoring: не устанавливается
Backup: не устанавливается
EOF

read -r -p "Начать настройку? [y/N]: " CONFIRM
[[ "${CONFIRM:-N}" =~ ^([yY]|[yY][eE][sS])$ ]] || { echo "Настройка отменена."; exit 0; }

if [[ "$BOOTSTRAP_STEP" == "input_saved" ]]; then
  echo "[1/8] Подготавливаем сервер и создаём пользователей"
  run_ansible_with_retry \
    -i "$INVENTORY_FILE" \
    "$PROJECT_DIR/playbook_bootstrap_prepare.yaml" \
    -e "@$VARS_FILE"
  BOOTSTRAP_STEP="prepare_done"
  save_input_state
fi

if [[ "$BOOTSTRAP_STEP" == "prepare_done" ]]; then
  echo "[2/8] Проверяем SSH-вход под $PRIMARY_USER"
  ssh -p "$SERVER_PORT" -o BatchMode=yes -o ConnectTimeout=10 -o ConnectionAttempts=3 -o PasswordAuthentication=no \
    -o UserKnownHostsFile="$KNOWN_HOSTS_FILE" -o StrictHostKeyChecking=yes \
    "$PRIMARY_USER@$SERVER_ADDRESS" true \
    || die "не удалось войти под $PRIMARY_USER. Проверьте, что соответствующий приватный ключ доступен ssh-agent или стандартному SSH-клиенту"
  BOOTSTRAP_STEP="admin_login_done"
  save_input_state
fi

cat >"$INVENTORY_FILE" <<EOF
all:
  hosts:
    target:
      ansible_host: $(quote_yaml "$SERVER_ADDRESS")
      ansible_user: $(quote_yaml "$PRIMARY_USER")
      ansible_port: $(quote_yaml "$SERVER_PORT")
EOF

if [[ "$BOOTSTRAP_STEP" == "admin_login_done" ]]; then
  echo "[3/8] Применяем SSH hardening, UFW и security-сервисы"
  run_ansible_with_retry \
    -i "$INVENTORY_FILE" \
    "$PROJECT_DIR/playbook_bootstrap_harden.yaml" \
    -e "@$VARS_FILE"
  BOOTSTRAP_STEP="harden_done"
  save_input_state
fi

if [[ "$BOOTSTRAP_STEP" == "harden_done" ]]; then
  echo "[4/8] Проверяем доступ под $PRIMARY_USER после hardening"
  ssh -p "$SERVER_PORT" -o BatchMode=yes -o ConnectTimeout=10 -o ConnectionAttempts=3 -o PasswordAuthentication=no \
    -o UserKnownHostsFile="$KNOWN_HOSTS_FILE" -o StrictHostKeyChecking=yes \
    "$PRIMARY_USER@$SERVER_ADDRESS" true \
    || die "SSH-проверка после hardening не прошла"
  BOOTSTRAP_STEP="post_harden_verified"
  save_input_state
fi

if [[ "$BOOTSTRAP_STEP" == "post_harden_verified" ]]; then
  echo "[5/8] Проверяем UFW"
  ssh -p "$SERVER_PORT" -o BatchMode=yes -o ConnectionAttempts=3 -o UserKnownHostsFile="$KNOWN_HOSTS_FILE" -o StrictHostKeyChecking=yes "$PRIMARY_USER@$SERVER_ADDRESS" \
    'sudo ufw status verbose'
  BOOTSTRAP_STEP="ufw_verified"
  save_input_state
fi

if [[ "$BOOTSTRAP_STEP" == "ufw_verified" ]]; then
  echo "[6/8] Проверяем fail2ban и auditd"
  ssh -p "$SERVER_PORT" -o BatchMode=yes -o ConnectionAttempts=3 -o UserKnownHostsFile="$KNOWN_HOSTS_FILE" -o StrictHostKeyChecking=yes "$PRIMARY_USER@$SERVER_ADDRESS" \
    'systemctl is-active fail2ban; systemctl is-active auditd'
  BOOTSTRAP_STEP="security_verified"
  save_input_state
fi

rm -f "$STATE_FILE"
echo "[7/8] Host key сохранён только во временном файле и удалён после завершения"
echo "[8/8] Настройка завершена"
echo "Подключение: ssh -p $SERVER_PORT $PRIMARY_USER@$SERVER_ADDRESS"
