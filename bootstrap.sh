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

quote_yaml_value() {
  local value="$1"
  value="${value//\'/\'\'}"
  printf "'%s'" "$value"
}

prepare_maintenance_inventory() {
  local maintenance_address maintenance_port maintenance_user maintenance_password maintenance_confirm

  read -r -p "IP или hostname сервера: " maintenance_address
  [[ -n "$maintenance_address" ]] || die "адрес сервера не может быть пустым"
  read -r -p "SSH-порт [22]: " maintenance_port
  maintenance_port="${maintenance_port:-22}"
  [[ "$maintenance_port" =~ ^[0-9]+$ ]] && (( maintenance_port >= 1 && maintenance_port <= 65535 )) \
    || die "некорректный SSH-порт"
  read -r -p "SSH-пользователь [root]: " maintenance_user
  maintenance_user="${maintenance_user:-root}"
  read -r -s -p "SSH-пароль (оставьте пустым для SSH-ключа): " maintenance_password
  printf '\n'

  command -v ssh-keyscan >/dev/null 2>&1 || die "не найден ssh-keyscan"
  command -v ssh-keygen >/dev/null 2>&1 || die "не найден ssh-keygen"
  if ! ssh-keyscan -T 10 -p "$maintenance_port" -t ed25519,ecdsa,rsa "$maintenance_address" \
    >"$KNOWN_HOSTS_FILE" 2>"$KEYSCAN_ERROR_FILE"; then
    die "не удалось получить host key сервера; проверьте адрес, SSH-порт и доступность сервера"
  fi
  [[ -s "$KNOWN_HOSTS_FILE" ]] || die "сервер не вернул host key"
  echo "Полученные fingerprints:"
  ssh-keygen -lf "$KNOWN_HOSTS_FILE" -E sha256
  read -r -p "Сверьте fingerprint с панелью провайдера и подтвердите? [y/N]: " maintenance_confirm
  [[ "${maintenance_confirm:-N}" =~ ^([yY]|[yY][eE][sS])$ ]] || die "host key не подтверждён"

  {
    printf 'all:\n  hosts:\n    target:\n'
    printf '      ansible_host: %s\n' "$(quote_yaml_value "$maintenance_address")"
    printf '      ansible_user: %s\n' "$(quote_yaml_value "$maintenance_user")"
    printf '      ansible_port: %s\n' "$(quote_yaml_value "$maintenance_port")"
    printf '      ansible_ssh_common_args: %s\n' \
      "$(quote_yaml_value "-o UserKnownHostsFile=$KNOWN_HOSTS_FILE -o StrictHostKeyChecking=yes -o ConnectTimeout=10")"
    if [[ -n "$maintenance_password" ]]; then
      printf '      ansible_password: %s\n' "$(quote_yaml_value "$maintenance_password")"
    fi
  } >"$INVENTORY_FILE"
  MAINTENANCE_LABEL="$maintenance_address"
  MAINTENANCE_INVENTORY="$INVENTORY_FILE"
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
  ./bootstrap.sh audit [-i inventory.yml] [--profiles base,docker] [--output reports]

Режим audit только собирает данные и создаёт Markdown/JSON-отчёты на контроллере.
EOF
        exit 0
        ;;
      *) die "неизвестный параметр audit: $1" ;;
    esac
  done
  if [[ -z "$AUDIT_INVENTORY" ]]; then
    prepare_maintenance_inventory
    AUDIT_INVENTORY="$MAINTENANCE_INVENTORY"
  fi
  AUDIT_REPORT_BASENAME="audit-$(date +%Y%m%d-%H%M%S)"
  AUDIT_OUTPUT="$AUDIT_OUTPUT/$AUDIT_REPORT_BASENAME"
  command -v ansible-playbook >/dev/null 2>&1 || die "не найден ansible-playbook"
  IFS=',' read -r -a AUDIT_PROFILE_ARRAY <<< "$AUDIT_PROFILES"
  AUDIT_PROFILE_JSON="["
  for profile in "${AUDIT_PROFILE_ARRAY[@]}"; do
    [[ "$profile" =~ ^[a-z0-9-]+$ ]] || die "некорректный профиль: $profile"
    AUDIT_PROFILE_JSON+="\"$profile\","
  done
  AUDIT_PROFILE_JSON="${AUDIT_PROFILE_JSON%,}]"
  exec ansible-playbook -i "$AUDIT_INVENTORY" "$PROJECT_DIR/playbook_audit.yaml" \
    -e "audit_output_dir=$AUDIT_OUTPUT" \
    -e "audit_report_basename=$AUDIT_REPORT_BASENAME" \
    -e "{\"server_profiles\":$AUDIT_PROFILE_JSON}"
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
  REMEDIATION_PORTS=""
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
      --ports)
        [[ $# -ge 2 ]] || die "после --ports требуется список TCP-портов"
        REMEDIATION_PORTS="$2"
        shift 2
        ;;
      --apply)
        MAINTENANCE_APPLY=true
        shift
        ;;
      --help|-h)
        cat <<'EOF'
Использование:
  ./bootstrap.sh events [-i inventory.yml] [--since "24 hours ago"] [--output reports]
  ./bootstrap.sh protection [-i inventory.yml] [--output reports]
  ./bootstrap.sh remediate [-i inventory.yml] --actions SSH-03 [--apply]
  ./bootstrap.sh remediate [-i inventory.yml] --actions NET-08 --ports 8000 [--apply]
EOF
        exit 0
        ;;
      *) die "неизвестный параметр $MAINTENANCE_MODE: $1" ;;
    esac
  done
  if [[ -z "$MAINTENANCE_INVENTORY" ]]; then
    prepare_maintenance_inventory
  fi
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
        [[ "$action" =~ ^(SSH-02|SSH-03|LOG-01|NET-08)$ ]] || die "исправление не разрешено: $action"
        ACTION_JSON+="\"$action\","
      done
      ACTION_JSON="${ACTION_JSON%,}]"
      PORT_JSON="[]"
      if [[ -n "$REMEDIATION_PORTS" ]]; then
        PORT_JSON="["
        IFS=',' read -r -a PORT_ARRAY <<< "$REMEDIATION_PORTS"
        for port in "${PORT_ARRAY[@]}"; do
          [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || die "некорректный TCP-порт: $port"
          PORT_JSON+="\"$port\","
        done
        PORT_JSON="${PORT_JSON%,}]"
      fi
      exec ansible-playbook -i "$MAINTENANCE_INVENTORY" "$PROJECT_DIR/playbook_remediate.yaml" \
        -e "{\"remediation_actions\":$ACTION_JSON,\"remediation_public_ports\":$PORT_JSON,\"apply_remediations\":$MAINTENANCE_APPLY}"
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

read_access_sources() {
  local source raw_source
  ACCESS_SOURCES=()
  read -r -p "$1" ACCESS_SOURCES_INPUT
  [[ -n "$ACCESS_SOURCES_INPUT" ]] || return 0
  IFS=',' read -r -a ACCESS_SOURCE_ARRAY <<< "$ACCESS_SOURCES_INPUT"
  for raw_source in "${ACCESS_SOURCE_ARRAY[@]}"; do
    source="${raw_source// /}"
    python3 -c 'import ipaddress, sys; ipaddress.ip_network(sys.argv[1], strict=False)' "$source" \
      >/dev/null 2>&1 || die "некорректный IP или CIDR: $source"
    ACCESS_SOURCES+=("$source")
  done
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

run_menu_apply_audit_fixes() {
  local report_file="$1" profile_json="$2" selected_indices index action
  local action_json="[" port_json="[]" port_sources_json="{}" selected_ports selected_sources port source candidate_data public_ports candidate_ports public_services
  local -a candidate_ids=() candidate_names=() candidate_recommendations=() candidate_findings=() candidate_changes=() candidate_checks=() selected_candidates selected_actions=()

  candidate_data="$(python3 - "$report_file" <<'PY'
import json
import re
import sys

allowed = {"OS-03", "SSH-02", "SSH-03", "LOG-01", "NET-08"}
changes = {
    "OS-03": ("Включит unattended-upgrades и ежедневную установку обновлений безопасности.",
              "Проверьте, что автоматическая установка обновлений разрешена. Перезагрузка не включается без отдельного подтверждения."),
    "SSH-02": ("Запретит прямой вход root по SSH.",
               "Убедитесь, что у вас есть рабочий SSH-ключ администратора и доступ под обычным администратором."),
    "SSH-03": ("Отключит вход по паролю и оставит только аутентификацию SSH-ключом.",
               "Проверьте текущую SSH-сессию и резервный доступ по ключу до применения."),
    "LOG-01": ("Создаст /var/log/journal и включит постоянное хранение journald.",
               "Убедитесь, что на диске достаточно места для журналов."),
    "NET-08": ("Добавит правило UFW deny для выбранного TCP-порта.",
               "Если порт опубликован Docker, UFW не заменяет удаление публикации или привязку к localhost/VPN."),
}
with open(sys.argv[1], encoding="utf-8") as report_file:
    report = json.load(report_file)
for result in report.get("results", []):
    if result.get("id") in allowed and result.get("autofix") and result.get("status") in {"FAIL", "WARNING"}:
        ports = []
        services = []
        if result.get("id") == "NET-08":
            for line in result.get("actual", "").splitlines():
                fields = line.split()
                if len(fields) >= 4:
                    endpoint = fields[3]
                    port = endpoint.rsplit(":", 1)[-1]
                    service_match = re.search(r'users:\(\("([^"]+)"', line)
                    service = service_match.group(1) if service_match else "процесс не определён"
                    if port.isdigit() and port not in ports:
                        ports.append(port)
                        services.append(f"{port} — {service}")
        finding = " ".join(result.get("actual", "").split())
        if len(finding) > 240:
            finding = finding[:237] + "..."
        change, check = changes[result.get("id")]
        print("\t".join([
            result.get("id", ""),
            result.get("name", ""),
            result.get("recommendation", ""),
            ",".join(ports),
            "; ".join(services),
            finding,
            change,
            check,
        ]))
PY
  )"

  if [[ -n "$candidate_data" ]]; then
    while IFS=$'\t' read -r candidate_id candidate_name candidate_recommendation candidate_ports candidate_services candidate_finding candidate_change candidate_check; do
      candidate_ids+=("$candidate_id")
      candidate_names+=("$candidate_name")
      candidate_recommendations+=("$candidate_recommendation")
      candidate_findings+=("$candidate_finding")
      candidate_changes+=("$candidate_change")
      candidate_checks+=("$candidate_check")
      if [[ "$candidate_id" == "NET-08" ]]; then
        public_ports="$candidate_ports"
        public_services="$candidate_services"
      fi
    done <<< "$candidate_data"
  fi

  if ((${#candidate_ids[@]} == 0)); then
    echo "Автоматически исправимых проблем не найдено. Подробности: $report_file"
    return 0
  fi

  echo
  echo "По результатам аудита доступны автоматические исправления:"
  for index in "${!candidate_ids[@]}"; do
    echo "  $((index + 1))) ${candidate_ids[$index]} — ${candidate_names[$index]}"
    echo "      ${candidate_recommendations[$index]}"
    echo "      Найдено: ${candidate_findings[$index]}"
    echo "      Будет сделано: ${candidate_changes[$index]}"
    echo "      Проверьте: ${candidate_checks[$index]}"
  done
  if [[ -n "$public_ports" ]]; then
    echo "Обнаружены публичные TCP-порты и процессы:"
    echo "  $public_services"
  fi
  while :; do
    read -r -p "Введите номера исправлений через запятую (пусто — только отчёт): " selected_indices
    [[ -n "$selected_indices" ]] || return 0
    IFS=',' read -r -a selected_candidates <<< "$selected_indices"
    selected_actions=()
    selection_valid=true
    for index in "${selected_candidates[@]}"; do
      if [[ ! "$index" =~ ^[0-9]+$ ]]; then
        echo "Ошибка: номер исправления должен быть числом: $index" >&2
        selection_valid=false
        break
      fi
      if (( index < 1 || index > ${#candidate_ids[@]} )); then
        echo "Ошибка: исправление с номером $index отсутствует в списке." >&2
        selection_valid=false
        break
      fi
      action="${candidate_ids[$((index - 1))]}"
      selected_actions+=("$action")
    done
    [[ "$selection_valid" == true ]] && break
    echo "Повторите выбор, используя номера из списка выше." >&2
  done

  if [[ " ${selected_actions[*]} " == *" OS-03 "* ]]; then
    read -r -p "Включить автоматическую перезагрузку после обновлений? [y/N]: " enable_reboot
    if [[ "${enable_reboot:-N}" =~ ^([yY]|[yY][eE][sS])$ ]]; then
      selected_actions+=("OS-03-REBOOT")
    fi
  fi

  action_json="["
  for action in "${selected_actions[@]}"; do action_json+="\"$action\","; done
  action_json="${action_json%,}]"

  if [[ "$action_json" == *'"NET-08"'* ]]; then
    echo "Выберите только те порты, которые не должны быть доступны из интернета."
    echo "Не выбирайте SSH-порт и порты сервисов, которые должны работать публично."
    read -r -p "Какие из найденных портов закрыть [$public_ports] (пусто — отмена): " selected_ports
    [[ -n "$selected_ports" ]] || { echo "Изменения отменены."; return 0; }
    port_json="["
    IFS=',' read -r -a selected_port_array <<< "$selected_ports"
    for port in "${selected_port_array[@]}"; do
      [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || die "некорректный TCP-порт: $port"
      [[ ",$public_ports," == *",$port,"* ]] || die "порт $port не входит в список найденных публичных портов: $public_ports"
      port_json+="\"$port\","
    done
    port_json="${port_json%,}]"

    read -r -p "Разрешить доступ к выбранным портам из внутренних сетей? CIDR через запятую, например 100.64.0.0/10; пусто — закрыть полностью: " selected_sources
    if [[ -n "$selected_sources" ]]; then
      source_json="["
      IFS=',' read -r -a selected_source_array <<< "$selected_sources"
      for source in "${selected_source_array[@]}"; do
        source="${source// /}"
        python3 -c 'import ipaddress, sys; ipaddress.ip_network(sys.argv[1], strict=False)' "$source" \
          >/dev/null 2>&1 || die "некорректная сеть или CIDR: $source"
        source_json+="\"$source\","
      done
      source_json="${source_json%,}]"
      port_sources_json="{"
      for port in "${selected_port_array[@]}"; do
        port_sources_json+="\"$port\":$source_json,"
      done
      port_sources_json="${port_sources_json%,}}"
      echo "Доступ к выбранным портам будет разрешён из сетей: $selected_sources"
    else
      echo "Порт будет закрыт для всех входящих подключений."
    fi
  fi

  echo
  echo "Будут рассмотрены исправления: $action_json"
  read -r -p "Сначала показать план исправлений? [y/N]: " confirm_plan
  [[ "${confirm_plan:-N}" =~ ^([yY]|[yY][eE][sS])$ ]] || { echo "Изменения отменены."; return 0; }
  run_ansible_with_retry \
    -i "$MAINTENANCE_INVENTORY" \
    "$PROJECT_DIR/playbook_remediate.yaml" \
    -e "{\"remediation_actions\":$action_json,\"remediation_public_ports\":$port_json,\"remediation_public_port_sources\":$port_sources_json,\"apply_remediations\":false,\"server_profiles\":$profile_json}"
  read -r -p "Применить показанный план на сервере? [y/N]: " apply_fixes
  [[ "${apply_fixes:-N}" =~ ^([yY]|[yY][eE][sS])$ ]] || { echo "Изменения отменены."; return 0; }
  run_ansible_with_retry \
    -i "$MAINTENANCE_INVENTORY" \
    "$PROJECT_DIR/playbook_remediate.yaml" \
    -e "{\"remediation_actions\":$action_json,\"remediation_public_ports\":$port_json,\"remediation_public_port_sources\":$port_sources_json,\"apply_remediations\":true,\"server_profiles\":$profile_json}"
}

run_menu_audit() {
  local audit_output_base="reports" audit_output audit_report_basename server_label
  local audit_profile_json profile_choice profile
  local -a profile_names=() profile_descriptions=() selected_profile_choices

  prepare_maintenance_inventory
  while IFS='|' read -r profile_name profile_description; do
    profile_names+=("$profile_name")
    profile_descriptions+=("$profile_description")
  done < <(awk '
    /^  [a-z0-9-]+:$/ { name=$1; sub(/:$/, "", name); next }
    /^    description:/ { description=$0; sub(/^    description: /, "", description); print name "|" description }
  ' "$PROJECT_DIR/profiles.yml")

  server_label="${MAINTENANCE_LABEL//[^a-zA-Z0-9._-]/-}"
  audit_report_basename="audit-${server_label}-$(date +%Y%m%d-%H%M%S)"
  audit_output="$audit_output_base/$audit_report_basename"

  echo "Доступные профили аудита:"
  for profile_index in "${!profile_names[@]}"; do
    echo "  $((profile_index + 1))) ${profile_names[$profile_index]} — ${profile_descriptions[$profile_index]}"
  done
  while :; do
    read -r -p "Выберите профили через запятую [1]: " profile_choice
    profile_choice="${profile_choice:-1}"
    IFS=',' read -r -a selected_profile_choices <<< "$profile_choice"

    audit_profile_json="["
    profile_input_valid=true
    for profile_choice in "${selected_profile_choices[@]}"; do
      if [[ ! "$profile_choice" =~ ^[0-9]+$ ]]; then
        echo "Ошибка: некорректный номер профиля: $profile_choice" >&2
        profile_input_valid=false
        break
      fi
      if (( profile_choice < 1 || profile_choice > ${#profile_names[@]} )); then
        echo "Ошибка: профиль не найден: $profile_choice" >&2
        profile_input_valid=false
        break
      fi
      profile="${profile_names[$((profile_choice - 1))]}"
      audit_profile_json+="\"$profile\","
    done
    if [[ "$profile_input_valid" == true ]]; then
      break
    fi
    echo "Повторите ввод, используя номера из списка выше." >&2
  done
  audit_profile_json="${audit_profile_json%,}]"
  echo "Отчёт будет сохранён в $audit_output/"
  run_ansible_with_retry \
    -i "$MAINTENANCE_INVENTORY" \
    "$PROJECT_DIR/playbook_audit.yaml" \
    -e "audit_output_dir=$audit_output" \
    -e "audit_report_basename=$audit_report_basename" \
    -e "{\"server_profiles\":$audit_profile_json}"
  run_menu_apply_audit_fixes "$audit_output/$audit_report_basename.json" "$audit_profile_json"
}

run_menu_public_port_review() {
  local selected_ports port apply_confirm port_json coolify_endpoint coolify_code coolify_verified=false

  prepare_maintenance_inventory
  echo
  echo "Проверяем публичные TCP-порты. Изменения пока не применяются."
  run_ansible_with_retry \
    -i "$MAINTENANCE_INVENTORY" \
    "$PROJECT_DIR/playbook_remediate.yaml" \
    -e '{"remediation_actions":["NET-08"],"remediation_public_ports":[],"apply_remediations":false}'

  read -r -p "Если это Coolify, домен dashboard или 'vpn' (пусто = обычный сервер): " coolify_endpoint
  if [[ "$coolify_endpoint" == "vpn" ]]; then
    read -r -p "Проверили доступ к Coolify dashboard и terminal через VPN? [y/N]: " apply_confirm
    [[ "${apply_confirm:-N}" =~ ^([yY]|[yY][eE][sS])$ ]] && coolify_verified=true
  elif [[ -n "$coolify_endpoint" ]]; then
    command -v curl >/dev/null 2>&1 || die "для проверки домена Coolify нужен curl"
    coolify_code="$(curl -ksS -o /dev/null -w '%{http_code}' --max-time 10 "https://$coolify_endpoint/" || true)"
    if [[ "$coolify_code" =~ ^[23][0-9][0-9]$ ]]; then
      echo "Coolify через https://$coolify_endpoint/ отвечает (HTTP $coolify_code)."
      coolify_verified=true
    else
      echo "Не удалось подтвердить Coolify через https://$coolify_endpoint/ (HTTP ${coolify_code:-нет ответа})."
    fi
  fi

  read -r -p "Какие найденные порты закрыть? (например 8000,8080; пусто — отмена): " selected_ports
  [[ -n "$selected_ports" ]] || { echo "Изменения отменены."; return 0; }
  port_json="["
  IFS=',' read -r -a selected_port_array <<< "$selected_ports"
  for port in "${selected_port_array[@]}"; do
    [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || die "некорректный TCP-порт: $port"
    if [[ "$port" =~ ^(8000|6001|6002)$ && "$coolify_verified" != true ]]; then
      die "нельзя закрыть Coolify-порт $port без подтверждённого доступа через домен или VPN"
    fi
    port_json+="\"$port\","
  done
  port_json="${port_json%,}]"
  echo "Будут закрыты TCP-порты: $selected_ports"
  read -r -p "Применить изменения? [y/N]: " apply_confirm
  [[ "${apply_confirm:-N}" =~ ^([yY]|[yY][eE][sS])$ ]] || { echo "Изменения отменены."; return 0; }
  run_ansible_with_retry \
    -i "$MAINTENANCE_INVENTORY" \
    "$PROJECT_DIR/playbook_remediate.yaml" \
    -e "{\"remediation_actions\":[\"NET-08\"],\"remediation_public_ports\":$port_json,\"apply_remediations\":true}"
}

if [[ $# -eq 0 ]]; then
  echo "Ubuntu Server Bootstrap"
  echo "  1) Первичная настройка сервера"
  echo "  2) Аудит и исправление найденных проблем"
  echo "  3) Проверить и закрыть публичные TCP-порты"
  echo "  4) Выход"
  read -r -p "Выберите режим [1]: " bootstrap_mode
  case "${bootstrap_mode:-1}" in
    1) ;;
    2) run_menu_audit; exit 0 ;;
    3) run_menu_public_port_review; exit 0 ;;
    4) echo "Выход."; exit 0 ;;
    *) die "некорректный режим" ;;
  esac
fi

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
  read_access_sources "Разрешённые IP/CIDR для SSH $PRIMARY_USER (пусто = без ограничения): "
  PRIMARY_SSH_ACCESS=""
  if ((${#ACCESS_SOURCES[@]} > 0)); then
    PRIMARY_SSH_ACCESS="    ssh_allow_from: ["
    for source in "${ACCESS_SOURCES[@]}"; do PRIMARY_SSH_ACCESS+="$(quote_yaml "$source"), "; done
    PRIMARY_SSH_ACCESS="${PRIMARY_SSH_ACCESS%, }]\n"
  fi

  USERS_YAML="  - name: $(quote_yaml "$PRIMARY_USER")\n    ssh_key: $(quote_yaml "$PRIMARY_KEY")\n    groups: [\"sudo\"]\n    shell: /bin/bash\n${PRIMARY_SSH_ACCESS}"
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
        read_access_sources "Разрешённые IP/CIDR для SSH $USER_NAME (пусто = без ограничения): "
        USER_SSH_ACCESS=""
        if ((${#ACCESS_SOURCES[@]} > 0)); then
          USER_SSH_ACCESS="    ssh_allow_from: ["
          for source in "${ACCESS_SOURCES[@]}"; do USER_SSH_ACCESS+="$(quote_yaml "$source"), "; done
          USER_SSH_ACCESS="${USER_SSH_ACCESS%, }]\n"
        fi
        if [[ "$USER_ROLE" == "admin" ]]; then
          USER_GROUPS='["sudo"]'
        else
          USER_GROUPS='[]'
        fi
        USERS_YAML+="  - name: $(quote_yaml "$USER_NAME")\n    ssh_key: $(quote_yaml "$USER_KEY")\n    groups: $USER_GROUPS\n    shell: /bin/bash\n${USER_SSH_ACCESS}"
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
  read_access_sources "Разрешённые IP/CIDR для SSH на уровне сервера (пусто = весь интернет): "
  if ((${#ACCESS_SOURCES[@]} > 0)); then
    FIREWALL_RULES=""
    FIREWALL_SUMMARY=""
    for source in "${ACCESS_SOURCES[@]}"; do
      FIREWALL_RULES+="  - port: '22'\n    proto: tcp\n    from_ip: $(quote_yaml "$source")\n    comment: $(quote_yaml "SSH доступ ($source)")\n"
      FIREWALL_SUMMARY+="  - 22/tcp — SSH ($source)\n"
    done
  fi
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
        read_access_sources "Разрешённые IP/CIDR для порта (пусто = весь интернет): "
        if ((${#ACCESS_SOURCES[@]} == 0)); then
          FIREWALL_RULES+="  - port: $(quote_yaml "$PORT")\n    proto: $(quote_yaml "$PROTO")\n    comment: $(quote_yaml "$COMMENT")\n"
        else
          for source in "${ACCESS_SOURCES[@]}"; do
            FIREWALL_RULES+="  - port: $(quote_yaml "$PORT")\n    proto: $(quote_yaml "$PROTO")\n    from_ip: $(quote_yaml "$source")\n    comment: $(quote_yaml "$COMMENT ($source)")\n"
          done
        fi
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
