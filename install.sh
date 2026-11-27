#!/usr/bin/env bash
# ==============================================================================
# Reality Forge (v1.4.0) — Автоматический установщик VLESS-REALITY + 3x-ui
# Создан для безопасного, быстрого и эталонного развертывания VPN-узлов.
# Лицензия: The Unlicense (Общественное достояние / Public Domain)
# ==============================================================================

set -euo pipefail

# Цвета для вывода в терминале
C_RESET="\033[0m"
C_BOLD="\033[1m"
C_RED="\033[1;31m"
C_GREEN="\033[1;32m"
C_YELLOW="\033[1;33m"
C_CYAN="\033[1;36m"
C_WHITE="\033[1;37m"
C_DIM="\033[2m"

# Параметры запуска по умолчанию
NON_INTERACTIVE=0
CLI_DONOR=""
CLI_INBOUND=""
CLI_CLIENT=""
CLI_ADD_CLIENT=""
CLIENT_FP="chrome"
BLOCK_RU=1
CLI_RU_POLICY=""

usage() {
    cat << 'EOF'
Использование: install.sh [ПАРАМЕТРЫ]

Параметры:
  --donor <домен>       Задать маскировочный SNI-донор вручную
  --inbound <название>  Название входящего подключения (Remark) в 3x-ui
  --client <имя>        Имя первого клиента в 3x-ui
  --add-client <имя>    Добавить ещё одного клиента к существующему узлу 443 без переустановки
  --fp <отпечаток>      uTLS-отпечаток клиента (chrome, firefox, safari, ios, randomized). По умолчанию: chrome
  --block-ru            Закрыть доступ к Рунету через VPN на сервере (по умолчанию, защищает VPS)
  --allow-ru            Разрешить доступ к Рунету через VPN (выше риск бана VPS, для своей маршрутизации)
  -y, --non-interactive Автоматический режим без интерактивных вопросов
  -h, --help            Показать эту справку
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --donor)
            [ $# -ge 2 ] || { echo -e "${C_RED}[!] Для флага --donor нужно указать домен.${C_RESET}"; exit 1; }
            CLI_DONOR="$2"
            shift 2
            ;;
        --inbound|--name)
            [ $# -ge 2 ] || { echo -e "${C_RED}[!] Для флага $1 нужно указать название.${C_RESET}"; exit 1; }
            CLI_INBOUND="$2"
            shift 2
            ;;
        --client)
            [ $# -ge 2 ] || { echo -e "${C_RED}[!] Для флага --client нужно указать имя.${C_RESET}"; exit 1; }
            CLI_CLIENT="$2"
            shift 2
            ;;
        --add-client)
            [ $# -ge 2 ] || { echo -e "${C_RED}[!] Для флага --add-client нужно указать имя клиента.${C_RESET}"; exit 1; }
            CLI_ADD_CLIENT="$2"
            shift 2
            ;;
        --fp)
            [ $# -ge 2 ] || { echo -e "${C_RED}[!] Для флага --fp нужно указать значение.${C_RESET}"; exit 1; }
            CLIENT_FP="$2"
            shift 2
            ;;
        --block-ru)
            BLOCK_RU=1
            CLI_RU_POLICY="block"
            shift
            ;;
        --allow-ru)
            BLOCK_RU=0
            CLI_RU_POLICY="allow"
            shift
            ;;
        -y|--non-interactive)
            NON_INTERACTIVE=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo -e "${C_RED}[!] Неизвестный параметр: $1${C_RESET}"
            usage
            exit 1
            ;;
    esac
done

# Если нет доступного TTY (например, cloud-init), включаем неинтерактивный режим
if [ ! -r /dev/tty ]; then
    NON_INTERACTIVE=1
fi

# Проверка прав суперпользователя (root) и поддерживаемой ОС
if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo -e "${C_RED}[!] Ошибка: Этот скрипт должен быть запущен с правами root (sudo).${C_RESET}"
    exit 1
fi

if ! command -v apt-get > /dev/null 2>&1; then
    echo -e "${C_RED}[!] Ошибка: Скрипт поддерживает только Ubuntu / Debian (не найден apt-get).${C_RESET}"
    exit 1
fi

# Вспомогательная функция безопасного чтения ввода с терминала даже при запуске через curl ... | bash
prompt_tty() {
    local __var="$1"
    local __prompt="$2"
    local __default="${3:-}"
    local __val=""

    if [ "$NON_INTERACTIVE" -eq 1 ]; then
        printf -v "$__var" '%s' "$__default"
        return 0
    fi

    if read -rp "$__prompt" __val < /dev/tty; then
        printf -v "$__var" '%s' "${__val:-$__default}"
    else
        printf -v "$__var" '%s' "$__default"
    fi
}

# Очистка имени входящего / клиента от пробелов и небезопасных символов
sanitize_name() {
    echo "$1" \
        | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]+/-/g' \
        | tr -cd 'A-Za-z0-9._@-'
}

# Очистка домена от схемы, пути, порта и лишних пробелов
sanitize_domain() {
    echo "$1" \
        | tr -d '[:space:]' \
        | tr '[:upper:]' '[:lower:]' \
        | sed -E 's#^https?://##; s#/.*$##; s#:[0-9]+$##'
}

# Проверка донора на поддержку TLS 1.3, ALPN h2, X25519, валидного сертификата и отсутствие редиректов
check_sni_donor() {
    local domain="$1"
    local ssl_out alpn kex cert_ok http_code

    [ -n "$domain" ] || return 1

    ssl_out=$(timeout 4 openssl s_client -connect "${domain}:443" -servername "$domain" -alpn h2 -tls1_3 </dev/null 2>/dev/null | tr -d '\0' || true)
    if ! echo "$ssl_out" | grep -q 'TLSv1\.3'; then
        return 1
    fi

    alpn=$(echo "$ssl_out" | awk -F': ' '/ALPN protocol:/{gsub(/[[:space:]]/, "", $2); print $2; exit}')
    kex=$(echo "$ssl_out" | awk -F': ' '/Server Temp Key:/{print $2; exit}' | awk -F',' '{gsub(/^[[:space:]]+/, "", $1); print $1}')
    cert_ok=$(echo "$ssl_out" | grep -q 'Verify return code: 0 (ok)' && echo "OK" || echo "FAIL")
    http_code=$(curl -sI -o /dev/null -w "%{http_code}" --connect-timeout 4 --max-time 5 "https://${domain}" || echo "000")

    [ "$alpn" = "h2" ] || return 1
    [ "$kex" = "X25519" ] || return 1
    [ "$cert_ok" = "OK" ] || return 1

    case "$http_code" in
        200|204|400|403|404) return 0 ;;
        *) return 1 ;;
    esac
}

# Проверка, занят ли локальный TCP-порт
is_port_busy() {
    local port="$1"
    ss -ltn 2>/dev/null | awk -v p=":${port}$" '$4 ~ p {found=1} END {exit !found}'
}

# Определение внешнего IPv4 сервера (с fallback на ручной ввод при TTY)
detect_server_ip() {
    SERVER_IP=""
    local ip_ep cand
    for ip_ep in "https://api4.ipify.org" "https://ipv4.icanhazip.com" "https://v4.api.ipinfo.io/ip" "https://ifconfig.me"; do
        cand=$(curl -s4 --max-time 4 "$ip_ep" 2>/dev/null | tr -d '[:space:]' || true)
        if [[ "$cand" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            SERVER_IP="$cand"
            break
        fi
    done

    if [ -z "$SERVER_IP" ]; then
        if [ "$NON_INTERACTIVE" -eq 1 ]; then
            echo -e "${C_RED}[!] Не удалось автоматически определить внешний IPv4 сервера.${C_RESET}"
            exit 1
        fi
        echo -e "${C_YELLOW}[!] Не удалось автоматически определить IP. Введите публичный IPv4 сервера вручную:${C_RESET}"
        prompt_tty SERVER_IP "IPv4 сервера: " ""
        SERVER_IP=$(echo "$SERVER_IP" | tr -d '[:space:]')
        if [[ ! "$SERVER_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            echo -e "${C_RED}[!] Некорректный IPv4 адрес: ${SERVER_IP}${C_RESET}"
            exit 1
        fi
    fi
}

# Быстрое добавление нового клиента к уже настроенному узлу 443 без переустановки
run_add_client() {
    local raw_name="$1"
    local new_client
    new_client=$(sanitize_name "$raw_name")
    if [ -z "$new_client" ]; then
        echo -e "${C_RED}[!] Ошибка: имя клиента должно содержать латиницу, цифры или символы ._@-.${C_RESET}"
        exit 1
    fi
    if [ ! -f /etc/x-ui/x-ui.db ]; then
        echo -e "${C_RED}[!] База /etc/x-ui/x-ui.db не найдена. Сначала выполните базовую установку (без --add-client).${C_RESET}"
        exit 1
    fi
    command -v python3 > /dev/null 2>&1 || { echo -e "${C_RED}[!] Не найден python3.${C_RESET}"; exit 1; }

    detect_server_ip

    local res_line
    res_line=$(RF_ADD_CLIENT="$new_client" RF_CLIENT_FP="$CLIENT_FP" python3 - << 'PYEOF'
import json
import os
import re
import secrets
import sqlite3
import subprocess
import sys
import uuid

db_path = "/etc/x-ui/x-ui.db"
client_name = os.environ["RF_ADD_CLIENT"]
fallback_fp = os.environ.get("RF_CLIENT_FP", "chrome")

subprocess.run(["systemctl", "stop", "x-ui"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
conn = None
try:
    conn = sqlite3.connect(db_path)
    cur = conn.cursor()
    cur.execute(
        "SELECT id, remark, port, settings, stream_settings FROM inbounds "
        "WHERE protocol = 'vless' ORDER BY CASE WHEN port = 443 THEN 0 ELSE 1 END, enable DESC, id ASC LIMIT 1"
    )
    row = cur.fetchone()
    if not row:
        print("ERR|Активный VLESS inbound не найден в x-ui.db")
        sys.exit(1)

    inbound_id, remark, port, settings_raw, stream_raw = row
    settings = json.loads(settings_raw)
    stream = json.loads(stream_raw)
    clients = settings.setdefault("clients", [])
    if any(isinstance(c, dict) and c.get("email") == client_name for c in clients):
        print(f"ERR|Клиент с именем '{client_name}' уже существует")
        sys.exit(1)

    new_uuid = str(uuid.uuid4())
    clients.append({
        "id": new_uuid,
        "flow": "xtls-rprx-vision",
        "email": client_name,
        "limitIp": 0,
        "totalGB": 0,
        "expiryTime": 0,
        "enable": True,
        "tgId": "",
        "subId": secrets.token_hex(8),
        "reset": 0,
    })

    cur.execute("UPDATE inbounds SET settings = ? WHERE id = ?", (json.dumps(settings), inbound_id))
    cur.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='client_traffics'")
    if cur.fetchone():
        cur.execute(
            "INSERT INTO client_traffics (inbound_id, enable, email, up, down, expiry_time, total, reset) "
            "VALUES (?, 1, ?, 0, 0, 0, 0, 0)",
            (inbound_id, client_name),
        )
    conn.commit()

    r_set = stream.get("realitySettings") or {}
    r_sub = r_set.get("settings") or {}
    pbk = r_sub.get("publicKey") or ""
    if not pbk and r_set.get("privateKey"):
        xray_bin = "/usr/local/x-ui/bin/xray-linux-amd64"
        if os.path.exists(xray_bin):
            out = subprocess.check_output([xray_bin, "x25519", "-i", r_set["privateKey"]], text=True)
            m = re.search(r'(?:Public(?:\s*key)?|Password)[^:]*:\s*(\S+)', out, re.I)
            if m:
                pbk = m.group(1)
    sni = (r_set.get("serverNames") or [""])[0] or (r_set.get("dest", "").split(":")[0])
    sid = (r_set.get("shortIds") or [""])[0]
    fp = r_sub.get("fingerprint") or fallback_fp or "chrome"
    remark_clean = remark or "Reality-Forge"
    print(f"OK|{new_uuid}|{pbk}|{sid}|{sni}|{fp}|{port}|{remark_clean}|{len(clients)}")
finally:
    if conn is not None:
        conn.close()
    subprocess.run(["systemctl", "start", "x-ui"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
PYEOF
    ) || true

    if [[ ! "$res_line" == OK\|* ]]; then
        local err_msg="${res_line#ERR|}"
        echo -e "${C_RED}[!] Не удалось добавить клиента: ${err_msg:-неизвестная ошибка}${C_RESET}"
        exit 1
    fi

    local c_uuid c_pbk c_sid c_sni c_fp c_port c_remark c_total
    IFS='|' read -r _ c_uuid c_pbk c_sid c_sni c_fp c_port c_remark c_total <<< "$res_line"
    local new_link="vless://${c_uuid}@${SERVER_IP}:${c_port}?type=tcp&security=reality&pbk=${c_pbk}&fp=${c_fp}&sni=${c_sni}&sid=${c_sid}&spx=%2F&flow=xtls-rprx-vision#${c_remark}-${new_client}"

    echo -e "\n${C_GREEN}[✓] Клиент '${new_client}' добавлен в '${c_remark}' (всего клиентов: ${c_total}).${C_RESET}\n"
    echo -e "${C_YELLOW}🔑 ССЫЛКА ПОДКЛЮЧЕНИЯ:${C_RESET}"
    echo -e "${C_CYAN}${new_link}${C_RESET}\n"
    if command -v qrencode > /dev/null 2>&1; then
        echo -e "${C_BOLD}QR-код для импорта:${C_RESET}"
        qrencode -t UTF8 "${new_link}" || true
        echo ""
    fi
    if [ -f /root/reality-forge-credentials.txt ]; then
        {
            echo ""
            echo "--- Добавлен клиент ${new_client} ($(date -u)) ---"
            echo "UUID: ${c_uuid}"
            echo "Ссылка: ${new_link}"
        } >> /root/reality-forge-credentials.txt
        echo -e "Данные клиента дописаны в ${C_GREEN}/root/reality-forge-credentials.txt${C_RESET}"
    fi
    exit 0
}

if [ -n "$CLI_ADD_CLIENT" ]; then
    run_add_client "$CLI_ADD_CLIENT"
fi

clear 2>/dev/null || true

echo -e "${C_CYAN}"
cat << "EOF"
  ____            _ _ _            _____
 |  _ \ ___  __ _| (_) |_ _   _   |  ___|__  _ __ __ _  ___
 | |_) / _ \/ _` | | | __| | | |  | |_ / _ \| '__/ _` |/ _ \
 |  _ <  __/ (_| | | | |_| |_| |  |  _| (_) | | | (_| |  __/
 |_| \_\___|\__,_|_|_|\__|\__, |  |_|  \___/|_|  \__, |\___|
                          |___/                  |___/
EOF
echo -e "${C_RESET}"
echo -e "${C_BOLD}Reality Forge v1.4.0 — Zero-Touch VLESS-REALITY & 3x-ui Deployer${C_RESET}"
echo -e "${C_DIM}TLS 1.3 + X25519 + h2 | Защита от ТСПУ/DPI | Админка строго на 127.0.0.1 через SSH-туннель${C_RESET}"
echo -e "${C_CYAN}--------------------------------------------------------------------------------${C_RESET}\n"

# ==============================================================================
# Памятка по выбору SNI для REALITY
# ==============================================================================
echo -e "${C_YELLOW}┌──────────────────────────────────────────────────────────────────────────────┐${C_RESET}"
echo -e "${C_YELLOW}│  [!] КАК ПРАВИЛЬНО ВЫБИРАТЬ ДОНОРА SNI ДЛЯ VLESS-REALITY                     │${C_RESET}"
echo -e "${C_YELLOW}└──────────────────────────────────────────────────────────────────────────────┘${C_RESET}"
echo -e "${C_WHITE}1. Донор должен поддерживать TLS 1.3, ALPN h2, X25519 и отдавать ответ без 301.${C_RESET}"
echo -e "${C_WHITE}2. Желательно совпадение региона/ASN с вашим VPS (минимум аномалий при пробинге).${C_RESET}"
echo -e "${C_WHITE}3. Важно: домен также должен открываться из клиентской сети в РФ без блокировок.${C_RESET}"
echo -e "${C_CYAN}--------------------------------------------------------------------------------${C_RESET}\n"

# 1. Установка базовых пакетов заранее (чтобы jq, openssl, curl и ufw были готовы)
echo -e "${C_CYAN}[1/8]${C_RESET} Обновление пакетов и установка системных зависимостей..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y > /dev/null
apt-get install -y -q curl wget jq tar python3 openssl ufw fail2ban qrencode ca-certificates cron socat > /dev/null
echo -e "  » Базовые пакеты (curl, jq, openssl, ufw, fail2ban, qrencode) установлены."

# 2. Определение внешнего IPv4 и геолокации сервера
echo -e "\n${C_CYAN}[2/8]${C_RESET} Определение внешнего IP-адреса и геолокации VPS..."
detect_server_ip
echo -e "  » Внешний IPv4: ${C_GREEN}${SERVER_IP}${C_RESET}"

# Сначала пробуем ipinfo.io (точнее атрибутирует перепроданные подсети RIPE), затем ip-api.com как резерв
IPINFO_JSON=$(curl -s --max-time 5 "https://ipinfo.io/${SERVER_IP}/json" 2>/dev/null || true)
COUNTRY_CODE=$(echo "$IPINFO_JSON" | jq -r '.country // empty' 2>/dev/null || true)
if [ -n "$COUNTRY_CODE" ]; then
    COUNTRY_NAME="$COUNTRY_CODE"
    CITY_NAME=$(echo "$IPINFO_JSON" | jq -r '.city // empty' 2>/dev/null || true)
    AS_INFO=$(echo "$IPINFO_JSON" | jq -r '.org // empty' 2>/dev/null || true)
else
    GEO_JSON=$(curl -s --max-time 5 "http://ip-api.com/json/${SERVER_IP}?fields=status,countryCode,country,city,as" 2>/dev/null || true)
    if echo "$GEO_JSON" | jq -e '.status == "success"' >/dev/null 2>&1; then
        COUNTRY_CODE=$(echo "$GEO_JSON" | jq -r '.countryCode // empty')
        COUNTRY_NAME=$(echo "$GEO_JSON" | jq -r '.country // empty')
        CITY_NAME=$(echo "$GEO_JSON" | jq -r '.city // empty')
        AS_INFO=$(echo "$GEO_JSON" | jq -r '.as // empty')
    fi
fi

COUNTRY_CODE="${COUNTRY_CODE:-NL}"
COUNTRY_CODE="${COUNTRY_CODE^^}"
COUNTRY_NAME="${COUNTRY_NAME:-$COUNTRY_CODE}"
CITY_NAME="${CITY_NAME:-Unknown}"
AS_INFO="${AS_INFO:-Hosting AS}"

if [ "$COUNTRY_NAME" = "$COUNTRY_CODE" ]; then
    LOC_LABEL="${CITY_NAME}, ${COUNTRY_CODE}"
else
    LOC_LABEL="${CITY_NAME}, ${COUNTRY_NAME} (${COUNTRY_CODE})"
fi
echo -e "  » Локация VPS: ${C_GREEN}${LOC_LABEL}${C_RESET} [${C_DIM}${AS_INFO}${C_RESET}]"

# 3. Живой подбор и проверка донора SNI
echo -e "\n${C_CYAN}[3/8]${C_RESET} Подбор и проверка SNI-донора на TLS 1.3 + ALPN h2 + X25519..."

case "$COUNTRY_CODE" in
    "NL")
        CANDIDATES=("tweakers.net" "www.uva.nl" "speedtest.serverius.net" "gateway.icloud.com")
        ;;
    "FI")
        CANDIDATES=("www.csc.fi" "www.aalto.fi" "www.helsinki.fi" "gateway.icloud.com")
        ;;
    "LT")
        CANDIDATES=("www.vu.lt" "www.ktu.edu" "gateway.icloud.com")
        ;;
    "DE")
        CANDIDATES=("mirror.de.leaseweb.net" "www.tum.de" "www.lmu.de" "gateway.icloud.com")
        ;;
    "FR")
        CANDIDATES=("www.ovhcloud.com" "www.sorbonne-universite.fr" "gateway.icloud.com")
        ;;
    "SE")
        CANDIDATES=("www.sunet.se" "www.kth.se" "gateway.icloud.com")
        ;;
    "US")
        CANDIDATES=("www.gatech.edu" "www.mit.edu" "gateway.icloud.com")
        ;;
    *)
        CANDIDATES=("gateway.icloud.com" "swdist.apple.com" "tweakers.net" "speedtest.serverius.net")
        ;;
esac

AUTO_DONOR=""
for cand in "${CANDIDATES[@]}"; do
    echo -ne "  » Проверка кандидата ${C_DIM}${cand}${C_RESET}... "
    if check_sni_donor "$cand"; then
        echo -e "${C_GREEN}OK (TLS 1.3 + h2 + X25519)${C_RESET}"
        AUTO_DONOR="$cand"
        break
    else
        echo -e "${C_YELLOW}пропуск${C_RESET}"
    fi
done

if [ -z "$AUTO_DONOR" ]; then
    AUTO_DONOR="gateway.icloud.com"
    echo -e "  ${C_YELLOW}» Региональные кандидаты не прошли автотест, выбран запасной вариант: ${AUTO_DONOR}${C_RESET}"
fi

SELECTED_DONOR=""
if [ -n "$CLI_DONOR" ]; then
    SELECTED_DONOR=$(sanitize_domain "$CLI_DONOR")
    if ! check_sni_donor "$SELECTED_DONOR"; then
        echo -e "  ${C_YELLOW}[!] Предупреждение: указанный через --donor домен '${SELECTED_DONOR}' не прошёл строгий тест (TLS 1.3 + h2 + X25519 без редиректов).${C_RESET}"
    fi
elif [ "$NON_INTERACTIVE" -eq 1 ]; then
    SELECTED_DONOR="$AUTO_DONOR"
else
    echo ""
    echo -e "Выберите донора для маскировки REALITY:"
    echo -e "  ${C_BOLD}[1]${C_RESET} Использовать проверенный системой: ${C_GREEN}${AUTO_DONOR}${C_RESET}"
    echo -e "  ${C_BOLD}[2]${C_RESET} Ввести свой домен вручную"
    prompt_tty DONOR_CHOICE "Ваш выбор [1]: " "1"

    if [ "$DONOR_CHOICE" = "2" ]; then
        while true; do
            prompt_tty RAW_DONOR "Введите домен (например, tweakers.net): " ""
            SELECTED_DONOR=$(sanitize_domain "$RAW_DONOR")
            if [ -z "$SELECTED_DONOR" ]; then
                echo -e "${C_RED}[!] Домен не может быть пустым.${C_RESET}"
                continue
            fi
            echo -ne "  » Проверка ${SELECTED_DONOR}... "
            if check_sni_donor "$SELECTED_DONOR"; then
                echo -e "${C_GREEN}OK${C_RESET}"
                break
            else
                echo -e "${C_RED}не прошёл проверку TLS 1.3 / h2 / X25519 / без редиректов.${C_RESET}"
                prompt_tty FORCE_CUSTOM "Всё равно использовать ${SELECTED_DONOR}? [y/N]: " "n"
                if [[ "${FORCE_CUSTOM,,}" == "y" ]]; then
                    break
                fi
            fi
        done
    else
        SELECTED_DONOR="$AUTO_DONOR"
    fi
fi

echo -e "  » Выбранный донор SNI: ${C_GREEN}${SELECTED_DONOR}${C_RESET}"

# Выбор названия входящего подключения (Remark) и имени первого клиента
DEFAULT_INBOUND_REMARK="Reality-Forge-${COUNTRY_CODE}"
DEFAULT_CLIENT_NAME="forge_user"

if [ -n "$CLI_INBOUND" ]; then
    INBOUND_REMARK=$(sanitize_name "$CLI_INBOUND")
elif [ "$NON_INTERACTIVE" -eq 1 ]; then
    INBOUND_REMARK="$DEFAULT_INBOUND_REMARK"
else
    prompt_tty RAW_INBOUND "Название входящего (латиница/цифры, Remark) [${DEFAULT_INBOUND_REMARK}]: " "$DEFAULT_INBOUND_REMARK"
    INBOUND_REMARK=$(sanitize_name "$RAW_INBOUND")
fi
INBOUND_REMARK="${INBOUND_REMARK:-$DEFAULT_INBOUND_REMARK}"

if [ -n "$CLI_CLIENT" ]; then
    CLIENT_NAME=$(sanitize_name "$CLI_CLIENT")
elif [ "$NON_INTERACTIVE" -eq 1 ]; then
    CLIENT_NAME="$DEFAULT_CLIENT_NAME"
else
    prompt_tty RAW_CLIENT "Имя первого клиента (латиница/цифры) [${DEFAULT_CLIENT_NAME}]: " "$DEFAULT_CLIENT_NAME"
    CLIENT_NAME=$(sanitize_name "$RAW_CLIENT")
fi
CLIENT_NAME="${CLIENT_NAME:-$DEFAULT_CLIENT_NAME}"

echo -e "  » Входящее: ${C_GREEN}${INBOUND_REMARK}${C_RESET} | Клиент: ${C_GREEN}${CLIENT_NAME}${C_RESET}"

# Выбор политики доступа к Рунету через VPN
if [ -z "$CLI_RU_POLICY" ] && [ "$NON_INTERACTIVE" -eq 0 ]; then
    echo -e "\n${C_YELLOW}Политика доступа к российским сайтам (Рунету) через этот VPN:${C_RESET}"
    echo -e "  ${C_GREEN}[1]${C_RESET} Закрыть Рунет на сервере (${C_GREEN}block russia${C_RESET} — Рекомендуется)"
    echo -e "      Сервер блокирует ${C_DIM}*.ru / *.su / *.рф / geoip:ru${C_RESET} внутри туннеля."
    echo -e "      Безопаснее для VPS; российские сайты работают с домашней сети при «Обходе РФ» в приложении."
    echo -e "  ${C_YELLOW}[2]${C_RESET} Разрешить Рунет через VPN (полный туннель / своя маршрутизация)"
    echo -e "      ${C_RED}[!] ВНИМАНИЕ: При пропуске российского трафика через зарубежный VPS риск блокировки сервера ВЫШЕ.${C_RESET}"
    prompt_tty RU_POLICY_CHOICE "Ваш выбор [1]: " "1"
    if [ "$RU_POLICY_CHOICE" = "2" ]; then
        BLOCK_RU=0
    else
        BLOCK_RU=1
    fi
fi

export RF_BLOCK_RU="${BLOCK_RU}"
if [ "$BLOCK_RU" -eq 1 ]; then
    echo -e "  » Политика Рунета: ${C_GREEN}Закрыт на сервере (block russia — защита VPS)${C_RESET}"
else
    echo -e "  » Политика Рунета: ${C_YELLOW}Разрешён через VPN (ВНИМАНИЕ: риск бана VPS выше!)${C_RESET}"
fi

# 4. Создание Swap 1G (для защиты 512MB-1GB VPS от OOM) и включение TCP BBR
echo -e "\n${C_CYAN}[4/8]${C_RESET} Настройка Swap и включение алгоритма TCP BBR..."

if [ -z "$(swapon --show --noheadings 2>/dev/null || true)" ] && [ ! -f /swapfile ]; then
    AVAIL_GB=$(df -BG --output=avail / | tail -n 1 | tr -dc '0-9')
    if [ "${AVAIL_GB:-0}" -ge 3 ]; then
        if fallocate -l 1G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=1024 status=none; then
            chmod 600 /swapfile
            mkswap /swapfile > /dev/null
            swapon /swapfile
            if ! grep -q '^/swapfile ' /etc/fstab 2>/dev/null; then
                echo '/swapfile none swap sw 0 0' >> /etc/fstab
            fi
            echo -e "  » Создан и активирован страховочный Swap: ${C_GREEN}1.0 GiB${C_RESET}"
        fi
    else
        echo -e "  ${C_YELLOW}» Недостаточно свободного места для создания Swap (${AVAIL_GB}G), пропускаем.${C_RESET}"
    fi
else
    echo -e "  » Swap уже активен в системе."
fi

cat > /etc/sysctl.d/99-reality-forge.conf << 'EOF'
# Reality Forge: TCP BBR Congestion Control & Network Tweaks
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.ipv4.tcp_fastopen = 3
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.tcp_slow_start_after_idle = 0
EOF
sysctl --system > /dev/null 2>&1 || true

ACTIVE_CC=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "unknown")
echo -e "  » Алгоритм перегрузки TCP: ${C_GREEN}${ACTIVE_CC}${C_RESET}"

# 5. Установка и безопасная конфигурация 3x-ui (официальный non-interactive режим)
echo -e "\n${C_CYAN}[5/8]${C_RESET} Установка актуальной панели 3x-ui (MHSanaei)..."

PANEL_LOCAL_PORT=5541
while is_port_busy "$PANEL_LOCAL_PORT"; do
    PANEL_LOCAL_PORT=$((PANEL_LOCAL_PORT + 1))
done
PANEL_USERNAME="forge_$(openssl rand -hex 3)"
PANEL_PASSWORD=$(openssl rand -base64 24 | tr -dc 'a-zA-Z0-9' | head -c 16)
PANEL_SECRET_SLUG="forge-$(openssl rand -hex 4)"
PANEL_SECRET_PATH="/${PANEL_SECRET_SLUG}/"

export XUI_NONINTERACTIVE=1
export XUI_DB_TYPE="sqlite"
export XUI_PANEL_PORT="${PANEL_LOCAL_PORT}"
export XUI_USERNAME="${PANEL_USERNAME}"
export XUI_PASSWORD="${PANEL_PASSWORD}"
export XUI_WEB_BASE_PATH="${PANEL_SECRET_SLUG}"
export XUI_SSL_MODE="none"
export XUI_SERVER_IP="${SERVER_IP}"
export XUI_ENABLE_FAIL2BAN="true"

# Передаём </dev/null, чтобы инсталлятор гарантированно работал неинтерактивно
bash <(curl -Ls https://raw.githubusercontent.com/MHSanaei/3x-ui/master/install.sh) < /dev/null

# Явно применяем настройки через штатный CLI панели (включая bcrypt-хэш пароля и привязку к 127.0.0.1)
/usr/local/x-ui/x-ui setting \
    -username "${PANEL_USERNAME}" \
    -password "${PANEL_PASSWORD}" \
    -port "${PANEL_LOCAL_PORT}" \
    -webBasePath "${PANEL_SECRET_SLUG}" \
    -listenIP "127.0.0.1" > /dev/null

systemctl restart x-ui
echo -e "  » Веб-панель 3x-ui переведена на ${C_GREEN}127.0.0.1:${PANEL_LOCAL_PORT}${C_RESET}."

# 6. Генерация ключей x25519 и создание Inbound VLESS-REALITY
echo -e "\n${C_CYAN}[6/8]${C_RESET} Генерация ключей x25519 и настройка Inbound VLESS-REALITY..."

CLIENT_UUID=$(python3 -c 'import uuid; print(str(uuid.uuid4()))')
SHORT_ID=$(openssl rand -hex 4)

XRAY_BIN="/usr/local/x-ui/bin/xray-linux-amd64"
if [ ! -x "$XRAY_BIN" ]; then
    XRAY_BIN=$(find /usr/local/x-ui/bin -maxdepth 1 -type f -name 'xray-linux-*' | head -n 1 || true)
fi

if [ -z "${XRAY_BIN:-}" ] || [ ! -x "$XRAY_BIN" ]; then
    echo -e "${C_RED}[!] Ошибка: Бинарник Xray не найден в /usr/local/x-ui/bin/${C_RESET}"
    exit 1
fi

# Парсим как старый формат (Private key / Public key), так и новый формат Xray v25+/v26+ (PrivateKey / Password (PublicKey))
X25519_OUTPUT=$("$XRAY_BIN" x25519 2>&1)
KEYS_PAIR=$(X25519_OUTPUT="$X25519_OUTPUT" python3 - << 'PYEOF'
import os, re, sys

out = os.environ.get("X25519_OUTPUT", "")
priv = re.search(r'^\s*Private(?:\s*key)?[^:]*:\s*(\S+)', out, re.I | re.M)
pub = re.search(r'^\s*(?:Public(?:\s*key)?|Password)[^:]*:\s*(\S+)', out, re.I | re.M)

if not priv or not pub:
    sys.exit(1)

print(f"{priv.group(1)} {pub.group(1)}")
PYEOF
) || {
    echo -e "${C_RED}[!] Ошибка: Не удалось распарсить ключи из 'xray x25519'. Вывод:${C_RESET}"
    echo "$X25519_OUTPUT"
    exit 1
}

PRIVATE_KEY=$(echo "$KEYS_PAIR" | awk '{print $1}')
PUBLIC_KEY=$(echo "$KEYS_PAIR" | awk '{print $2}')

if [ -z "$PRIVATE_KEY" ] || [ -z "$PUBLIC_KEY" ]; then
    echo -e "${C_RED}[!] Ошибка: Получены пустые криптографические ключи.${C_RESET}"
    exit 1
fi

# Ждём старта локального веб-сервера панели (до 15 секунд)
for _ in $(seq 1 15); do
    if is_port_busy "$PANEL_LOCAL_PORT"; then
        break
    fi
    sleep 1
done

API_TOKEN=""
if [ -r /etc/x-ui/install-result.env ]; then
    API_TOKEN=$(grep -E '^XUI_API_TOKEN=' /etc/x-ui/install-result.env | cut -d'=' -f2- | tr -d "\"'" || true)
fi
if [ -z "$API_TOKEN" ]; then
    API_TOKEN=$(/usr/local/x-ui/x-ui setting -getApiToken 2>/dev/null | awk -F': ' '/apiToken:/{print $2}' | tr -d '[:space:]' || true)
fi

# Пытаемся создать/обновить Inbound через официальный локальный HTTP API (Bearer Token -> CSRF+Cookie -> SQLite fallback)
export RF_PORT="$PANEL_LOCAL_PORT"
export RF_SLUG="$PANEL_SECRET_SLUG"
export RF_USER="$PANEL_USERNAME"
export RF_PASS="$PANEL_PASSWORD"
export RF_TOKEN="$API_TOKEN"
export RF_UUID="$CLIENT_UUID"
export RF_DONOR="$SELECTED_DONOR"
export RF_PRIV="$PRIVATE_KEY"
export RF_PUB="$PUBLIC_KEY"
export RF_SID="$SHORT_ID"
export RF_FP="$CLIENT_FP"
export RF_REMARK="$INBOUND_REMARK"
export RF_CLIENT="$CLIENT_NAME"

SYNC_JSON=$(python3 - << 'PYEOF'
import http.cookiejar
import json
import os
import re
import secrets
import sqlite3
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

port = os.environ["RF_PORT"]
slug = os.environ["RF_SLUG"].strip("/")
username = os.environ["RF_USER"]
password = os.environ["RF_PASS"]
token = os.environ.get("RF_TOKEN", "")
block_ru = os.environ.get("RF_BLOCK_RU", "1") == "1"

base_url = f"http://127.0.0.1:{port}/{slug}" if slug else f"http://127.0.0.1:{port}"

inbound_settings = {
    "clients": [
        {
            "id": os.environ["RF_UUID"],
            "flow": "xtls-rprx-vision",
            "email": os.environ["RF_CLIENT"],
            "limitIp": 0,
            "totalGB": 0,
            "expiryTime": 0,
            "enable": True,
            "tgId": "",
            "subId": secrets.token_hex(8),
            "reset": 0,
        }
    ],
    "decryption": "none",
    "fallbacks": [],
}

stream_settings = {
    "network": "tcp",
    "security": "reality",
    "externalProxy": [],
    "realitySettings": {
        "show": False,
        "xver": 0,
        "dest": f"{os.environ['RF_DONOR']}:443",
        "serverNames": [os.environ["RF_DONOR"]],
        "privateKey": os.environ["RF_PRIV"],
        "minClientVer": "",
        "maxClientVer": "",
        "maxTimeDiff": 0,
        "shortIds": [os.environ["RF_SID"]],
        "settings": {
            "publicKey": os.environ["RF_PUB"],
            "fingerprint": os.environ["RF_FP"],
            "serverName": "",
            "spiderX": "/",
        },
    },
    "tcpSettings": {
        "acceptProxyProtocol": False,
        "header": {"type": "none"},
    },
}

sniffing_settings = {
    "enabled": True,
    "destOverride": ["http", "tls", "quic"],
    "metadataOnly": False,
    "routeOnly": False,
}

remark = os.environ["RF_REMARK"]
client_email = os.environ["RF_CLIENT"]

payload = {
    "up": 0,
    "down": 0,
    "total": 0,
    "remark": remark,
    "enable": True,
    "expiryTime": 0,
    "listen": "",
    "port": 443,
    "protocol": "vless",
    "settings": json.dumps(inbound_settings),
    "streamSettings": json.dumps(stream_settings),
    "sniffing": json.dumps(sniffing_settings),
}

DEFAULT_XRAY_TEMPLATE = {
    "api": {
        "services": ["HandlerService", "LoggerService", "StatsService", "RoutingService"],
        "tag": "api",
    },
    "inbounds": [
        {
            "listen": "127.0.0.1",
            "port": 62789,
            "protocol": "tunnel",
            "settings": {"rewriteAddress": "127.0.0.1"},
            "tag": "api",
        }
    ],
    "log": {"access": "none", "dnsLog": False, "error": "", "loglevel": "warning", "maskAddress": ""},
    "outbounds": [
        {"protocol": "freedom", "settings": {}, "tag": "direct"},
        {"protocol": "blackhole", "settings": {}, "tag": "blocked"},
    ],
    "policy": {
        "levels": {"0": {"statsUserDownlink": True, "statsUserUplink": True}},
        "system": {
            "statsInboundDownlink": True,
            "statsInboundUplink": True,
            "statsOutboundDownlink": False,
            "statsOutboundUplink": False,
        },
    },
    "routing": {
        "domainStrategy": "AsIs",
        "rules": [
            {"inboundTag": ["api"], "outboundTag": "api", "type": "field"},
            {"ip": ["geoip:private"], "outboundTag": "blocked", "type": "field"},
            {"outboundTag": "blocked", "protocol": ["bittorrent"], "type": "field"},
        ],
    },
    "stats": {},
}

def call_api(opener, method, path, body=None, headers=None):
    req_headers = {"Content-Type": "application/json"}
    if headers:
        req_headers.update(headers)
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(f"{base_url}{path}", data=data, headers=req_headers, method=method)
    with opener.open(req, timeout=10) as resp:
        return json.loads(resp.read().decode("utf-8"))

def call_form_api(opener, path, form_fields, headers=None):
    req_headers = {"Content-Type": "application/x-www-form-urlencoded"}
    if headers:
        for k, v in headers.items():
            if k.lower() != "content-type":
                req_headers[k] = v
    data = urllib.parse.urlencode(form_fields).encode("utf-8")
    req = urllib.request.Request(f"{base_url}{path}", data=data, headers=req_headers, method="POST")
    with opener.open(req, timeout=15) as resp:
        return json.loads(resp.read().decode("utf-8"))

def fetch_csrf(opener):
    # В актуальном 3x-ui /csrf-token возвращает {"success": true, "obj": "<token>"}
    try:
        with opener.open(f"{base_url}/csrf-token", timeout=5) as r:
            d = json.loads(r.read().decode("utf-8"))
            tok = d.get("obj") or d.get("token") or d.get("csrfToken") or r.headers.get("x-csrf-token") or ""
            if tok:
                return str(tok)
    except Exception:
        pass
    try:
        with opener.open(f"{base_url}/", timeout=10) as r:
            html = r.read().decode("utf-8", errors="ignore")
            m = re.search(r'<meta[^>]+name=["\']csrf-token["\'][^>]+content=["\']([^"\']+)["\']', html, re.I)
            if m:
                return m.group(1)
    except Exception:
        pass
    return ""

def build_updated_xray_template(raw_setting, block_ru_flag):
    # Поддержка строки и словаря для унифицированного обновления шаблона Xray
    tpl = json.loads(raw_setting) if isinstance(raw_setting, str) else json.loads(json.dumps(raw_setting))
    outbounds = tpl.get("outbounds")
    if isinstance(outbounds, list) and not any(
        isinstance(o, dict) and o.get("tag") == "blocked" for o in outbounds
    ):
        outbounds.append({"tag": "blocked", "protocol": "blackhole", "settings": {}})
    routing = tpl.setdefault("routing", {})
    rules = routing.get("rules")
    if not isinstance(rules, list):
        rules = []

    cleaned_rules = []
    for r in rules:
        if not isinstance(r, dict):
            cleaned_rules.append(r)
            continue
        is_old_ru = (
            r.get("ruleTag") == "block russia"
            or (r.get("outboundTag") == "blocked" and "geoip:ru" in (r.get("ip") or []))
        )
        if not is_old_ru:
            cleaned_rules.append(r)

    if not any(
        isinstance(r, dict) and r.get("outboundTag") == "blocked" and "geoip:private" in (r.get("ip") or [])
        for r in cleaned_rules
    ):
        cleaned_rules.append({"type": "field", "ip": ["geoip:private"], "outboundTag": "blocked"})

    if not any(
        isinstance(r, dict) and r.get("outboundTag") == "blocked" and "bittorrent" in (r.get("protocol") or [])
        for r in cleaned_rules
    ):
        cleaned_rules.append({"type": "field", "protocol": ["bittorrent"], "outboundTag": "blocked"})

    if block_ru_flag:
        ru_rule = {
            "type": "field",
            "ip": ["geoip:ru"],
            "domain": ["domain:ru", "domain:su", "domain:xn--p1ai"],
            "outboundTag": "blocked",
            "ruleTag": "block russia",
        }
        insert_idx = 0
        for idx, r in enumerate(cleaned_rules):
            if isinstance(r, dict) and "api" in (r.get("inboundTag") or []):
                insert_idx = idx + 1
                break
        cleaned_rules.insert(insert_idx, ru_rule)

    routing["rules"] = cleaned_rules
    return json.dumps(tpl, ensure_ascii=False, indent=2)

def apply_routing_via_opener(opener, extra_headers=None):
    xray_res = call_api(opener, "POST", "/panel/api/xray/", {}, headers=extra_headers)
    if not xray_res.get("success"):
        return False, xray_res.get("msg") or "API /panel/api/xray/ error"

    # В 3x-ui (XraySettingController.getXraySetting) obj сериализуется как JSON-строка
    obj = xray_res.get("obj")
    if isinstance(obj, str):
        obj = json.loads(obj) if obj.strip() else {}
    if not isinstance(obj, dict):
        obj = {}

    raw_setting = obj.get("xraySetting") or ""
    outbound_test_url = obj.get("outboundTestUrl") or ""
    if not raw_setting or raw_setting == "null":
        def_res = call_api(opener, "GET", "/panel/api/xray/getDefaultJsonConfig", headers=extra_headers)
        if not def_res.get("success") or not def_res.get("obj"):
            return False, def_res.get("msg") or "getDefaultJsonConfig failed"
        raw_setting = def_res.get("obj")

    updated_json = build_updated_xray_template(raw_setting, block_ru)
    form_fields = {"xraySetting": updated_json}
    if outbound_test_url:
        form_fields["outboundTestUrl"] = outbound_test_url
    upd_res = call_form_api(opener, "/panel/api/xray/update", form_fields, headers=extra_headers)
    if upd_res.get("success"):
        return True, ""
    return False, upd_res.get("msg") or "/panel/api/xray/update failed"

def apply_via_opener(opener, extra_headers=None):
    list_res = call_api(opener, "GET", "/panel/api/inbounds/list", headers=extra_headers)
    if not list_res.get("success"):
        return False, False, list_res.get("msg") or "inbounds/list failed"
    # Удаляем существующий inbound на 443 порту перед add: в 3x-ui метод update/{id}
    # включает keepStoredClients и при повторной установке оставляет старых клиентов/UUID.
    for item in list_res.get("obj") or []:
        if item.get("port") == 443 and item.get("id") is not None:
            del_res = call_api(opener, "POST", f"/panel/api/inbounds/del/{item.get('id')}", {}, headers=extra_headers)
            if not del_res.get("success"):
                return False, False, del_res.get("msg") or f"inbounds/del/{item.get('id')} failed"
    res = call_api(opener, "POST", "/panel/api/inbounds/add", payload, headers=extra_headers)
    if not res.get("success"):
        return False, False, res.get("msg") or "inbounds add failed"
    try:
        r_ok, r_err = apply_routing_via_opener(opener, extra_headers)
        return True, r_ok, r_err
    except Exception as err:
        return True, False, str(err)

def apply_sqlite_fallback(need_inbound, need_routing):
    subprocess.run(["systemctl", "stop", "x-ui"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    conn = None
    try:
        conn = sqlite3.connect("/etc/x-ui/x-ui.db")
        cur = conn.cursor()

        if need_inbound:
            cur.execute("SELECT id FROM users ORDER BY id ASC LIMIT 1")
            u_row = cur.fetchone()
            admin_id = u_row[0] if u_row else 1

            cur.execute("SELECT id FROM inbounds WHERE port = 443")
            row = cur.fetchone()
            if row:
                inbound_id = row[0]
                cur.execute(
                    """
                    UPDATE inbounds
                    SET user_id = ?, protocol = 'vless', settings = ?, stream_settings = ?, sniffing = ?,
                        remark = ?, enable = 1
                    WHERE id = ?
                    """,
                    (
                        admin_id,
                        json.dumps(inbound_settings),
                        json.dumps(stream_settings),
                        json.dumps(sniffing_settings),
                        remark,
                        inbound_id,
                    ),
                )
            else:
                cur.execute(
                    """
                    INSERT INTO inbounds (
                        user_id, up, down, total, remark, enable, port, protocol,
                        settings, stream_settings, tag, sniffing
                    ) VALUES (?, 0, 0, 0, ?, 1, 443, 'vless', ?, ?, 'inbound-443', ?)
                    """,
                    (
                        admin_id,
                        remark,
                        json.dumps(inbound_settings),
                        json.dumps(stream_settings),
                        json.dumps(sniffing_settings),
                    ),
                )
                inbound_id = cur.lastrowid

            # Синхронизируем client_traffics для корректного учёта статистики клиента
            cur.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='client_traffics'")
            if cur.fetchone():
                cur.execute("DELETE FROM client_traffics WHERE inbound_id = ? AND email != ?", (inbound_id, client_email))
                cur.execute("SELECT id FROM client_traffics WHERE email = ?", (client_email,))
                if cur.fetchone():
                    cur.execute("UPDATE client_traffics SET inbound_id = ?, enable = 1 WHERE email = ?", (inbound_id, client_email))
                else:
                    cur.execute(
                        """
                        INSERT INTO client_traffics (inbound_id, enable, email, up, down, expiry_time, total, reset)
                        VALUES (?, 1, ?, 0, 0, 0, 0, 0)
                        """,
                        (inbound_id, client_email),
                    )

        if need_routing:
            cur.execute("SELECT id, value FROM settings WHERE key = 'xrayTemplateConfig' ORDER BY id ASC LIMIT 1")
            s_row = cur.fetchone()
            raw_tpl = s_row[1] if (s_row and s_row[1] and s_row[1].strip()) else DEFAULT_XRAY_TEMPLATE
            updated_tpl = build_updated_xray_template(raw_tpl, block_ru)
            if s_row:
                cur.execute("UPDATE settings SET value = ? WHERE id = ?", (updated_tpl, s_row[0]))
            else:
                cur.execute("INSERT INTO settings (key, value) VALUES ('xrayTemplateConfig', ?)", (updated_tpl,))

        conn.commit()
        return True, ""
    except Exception as err:
        return False, str(err)
    finally:
        if conn is not None:
            conn.close()
        subprocess.run(["systemctl", "start", "x-ui"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

mode = "error"
inbound_done = False
routing_done = False
last_err = ""

# 1. Пробуем Bearer API Token
if token:
    try:
        opener = urllib.request.build_opener()
        inb_ok, r_ok, r_err = apply_via_opener(opener, {"Authorization": f"Bearer {token}"})
        if inb_ok:
            inbound_done = True
            mode = "api_bearer"
            if r_ok:
                routing_done = True
            else:
                last_err = r_err
    except Exception as err:
        last_err = str(err)

# 2. Если inbound или routing ещё не применены — пробуем Cookie + CSRF логин
if not (inbound_done and routing_done):
    try:
        cj = http.cookiejar.CookieJar()
        opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))
        csrf_token = fetch_csrf(opener)
        login_headers = {
            "Content-Type": "application/x-www-form-urlencoded",
            "Origin": f"http://127.0.0.1:{port}",
            "Referer": f"{base_url}/",
        }
        if csrf_token:
            login_headers["x-csrf-token"] = csrf_token

        form = urllib.parse.urlencode({"username": username, "password": password}).encode("utf-8")
        req = urllib.request.Request(f"{base_url}/login", data=form, headers=login_headers, method="POST")
        with opener.open(req, timeout=10) as resp:
            login_res = json.loads(resp.read().decode("utf-8"))
            if login_res.get("success"):
                csrf_after = fetch_csrf(opener) or csrf_token
                extra = {"x-csrf-token": csrf_after} if csrf_after else None
                inb_ok, r_ok, r_err = apply_via_opener(opener, extra)
                if inb_ok:
                    inbound_done = True
                    mode = "api_session"
                    if r_ok:
                        routing_done = True
                        last_err = ""
                    elif r_err:
                        last_err = r_err
    except Exception as err:
        if not last_err:
            last_err = str(err)

# 3. Если через HTTP API не удалось применить inbound или routing — fallback напрямую в x-ui.db
if not (inbound_done and routing_done):
    need_inb = not inbound_done
    need_rt = not routing_done
    fb_ok, fb_err = apply_sqlite_fallback(need_inb, need_rt)
    if fb_ok:
        inbound_done = True
        routing_done = True
        last_err = ""
        mode = "sqlite_fallback" if need_inb else f"{mode}+sqlite_routing"
    elif not inbound_done:
        mode = "error"
        last_err = fb_err or last_err
    elif not routing_done:
        last_err = fb_err or last_err

print(json.dumps({
    "mode": mode,
    "inbound_ok": inbound_done,
    "routing_ok": routing_done,
    "routing_err": last_err,
}, ensure_ascii=False))
PYEOF
) || SYNC_JSON='{"mode":"error","inbound_ok":false,"routing_ok":false,"routing_err":"python error"}'

API_MODE=$(echo "$SYNC_JSON" | jq -r '.mode // "error"' 2>/dev/null || echo "error")
INBOUND_APPLIED=$(echo "$SYNC_JSON" | jq -r 'if .inbound_ok then "1" else "0" end' 2>/dev/null || echo "0")
ROUTING_APPLIED=$(echo "$SYNC_JSON" | jq -r 'if .routing_ok then "1" else "0" end' 2>/dev/null || echo "0")
ROUTING_ERR=$(echo "$SYNC_JSON" | jq -r '.routing_err // ""' 2>/dev/null || true)

if [ "$INBOUND_APPLIED" != "1" ]; then
    echo -e "${C_RED}[!] Ошибка настройки Inbound в 3x-ui (${ROUTING_ERR}).${C_RESET}"
    exit 1
fi

echo -e "  » Ядро Xray и Inbound VLESS-REALITY успешно сконфигурированы (режим: ${API_MODE})."
if [ "$ROUTING_APPLIED" != "1" ]; then
    echo -e "  ${C_YELLOW}[!] Предупреждение политики Рунета: ${ROUTING_ERR}${C_RESET}"
fi

# 7. Настройка файрвола (UFW) и Fail2ban
echo -e "\n${C_CYAN}[7/8]${C_RESET} Настройка файрвола (UFW) и Fail2ban..."

SSH_PORT=$(sshd -T 2>/dev/null | awk '/^port /{print $2; exit}' || true)
if [ -z "$SSH_PORT" ]; then
    SSH_PORT=$(ss -tlpn | grep sshd | awk '{print $4}' | awk -F':' '{print $NF}' | head -n1 || echo "22")
fi
SSH_PORT=${SSH_PORT:-22}

ufw --force reset > /dev/null 2>&1 || true
ufw default deny incoming > /dev/null
ufw default allow outgoing > /dev/null
ufw allow "${SSH_PORT}/tcp" comment "SSH Port" > /dev/null
ufw allow 443/tcp comment "VLESS-REALITY HTTPS" > /dev/null
ufw --force enable > /dev/null

systemctl enable fail2ban > /dev/null 2>&1 || true
systemctl restart fail2ban > /dev/null 2>&1 || true

# Контрольная проверка прослушивания 443-го порта процессом Xray
LISTENING_443=0
for _ in $(seq 1 8); do
    if ss -tlpn | grep -q ':443\b'; then
        LISTENING_443=1
        break
    fi
    sleep 1
done

echo -e "  » Файрвол UFW активен:"
echo -e "    - Открыт SSH: порт ${SSH_PORT}/tcp"
echo -e "    - Открыт VLESS-REALITY: порт 443/tcp (статус сокета: $([ "$LISTENING_443" -eq 1 ] && echo 'LISTEN' || echo 'ОЖИДАНИЕ'))"
echo -e "    - ${C_GREEN}Порт веб-панели (${PANEL_LOCAL_PORT}) закрыт снаружи${C_RESET} (привязка к 127.0.0.1)"

# 8. Генерация клиентской ссылки, QR-кода и сохранение реквизитов
echo -e "\n${C_CYAN}[8/8]${C_RESET} Генерация клиентской ссылки и QR-кода..."

REMARK="${INBOUND_REMARK}-${CLIENT_NAME}"
VLESS_LINK="vless://${CLIENT_UUID}@${SERVER_IP}:443?type=tcp&security=reality&pbk=${PUBLIC_KEY}&fp=${CLIENT_FP}&sni=${SELECTED_DONOR}&sid=${SHORT_ID}&spx=%2F&flow=xtls-rprx-vision#${REMARK}"

# Автономный пресет маршрутизации для Happ (без внешних загрузок и FakeDNS)
ROUTING_BASE64="eyJOYW1lIjoiUlUgRGlyZWN0IChSZWFsaXR5IEZvcmdlKSIsIkRpcmVjdElwIjpbIjEwLjAuMC4wLzgiLCIxMDAuNjQuMC4wLzEwIiwiMTI3LjAuMC4wLzgiLCIxNjkuMjU0LjAuMC8xNiIsIjE3Mi4xNi4wLjAvMTIiLCIxOTIuMTY4LjAuMC8xNiIsIjIyNC4wLjAuMC80IiwiMjU1LjI1NS4yNTUuMjU1IiwiZ2VvaXA6cHJpdmF0ZSIsImdlb2lwOnJ1Il0sIkRpcmVjdFNpdGVzIjpbImRvbWFpbjpydSIsImRvbWFpbjpzdSIsImRvbWFpbjp4bi0tcDFhaSIsImRvbWFpbjp2ay5jb20iLCJkb21haW46eWFuZGV4LmNvbSJdLCJQcm94eVNpdGVzIjpbXSwiUHJveHlJcCI6W10sIkJsb2NrU2l0ZXMiOltdLCJCbG9ja0lwIjpbXSwiR2xvYmFsUHJveHkiOnRydWUsIlJvdXRlT3JkZXIiOiJibG9jay1kaXJlY3QtcHJveHkiLCJEb21haW5TdHJhdGVneSI6IklQSWZOb25NYXRjaCIsIkZha2VEbnMiOmZhbHNlLCJEb21lc3RpY0ROU0lwIjoiNzcuODguOC44IiwiRG9tZXN0aWNETlNUeXBlIjoiRG9VIiwiUmVtb3RlRE5TSXAiOiIxLjEuMS4xIiwiUmVtb3RlRE5TVHlwZSI6IkRvVSJ9"
HAPP_ROUTING_LINK="happ://routing/add/${ROUTING_BASE64}"

if [ "$BLOCK_RU" -eq 1 ]; then
    if [ "${ROUTING_APPLIED:-0}" = "1" ]; then
        RU_POLICY_TEXT="Закрыт на сервере (block russia — активно в 3x-ui, режим: ${API_MODE})"
    else
        RU_POLICY_TEXT="ВНИМАНИЕ: Не удалось автоматически применить block russia (${ROUTING_ERR})"
    fi
else
    if [ "${ROUTING_APPLIED:-0}" = "1" ]; then
        RU_POLICY_TEXT="Разрешён через VPN (ВНИМАНИЕ: риск бана VPS выше — включите Обход РФ в клиенте)"
    else
        RU_POLICY_TEXT="Разрешён через VPN (предупреждение обновления маршрутизации: ${ROUTING_ERR})"
    fi
fi

CREDENTIALS_FILE="/root/reality-forge-credentials.txt"
cat > "$CREDENTIALS_FILE" << EOF
================================================================================
              REALITY FORGE — РЕКВИЗИТЫ ДОСТУПА К СЕРВЕРУ
================================================================================
Дата создания: $(date -u)
IP сервера: ${SERVER_IP}
Локация: ${LOC_LABEL}
Входящее (Remark): ${INBOUND_REMARK}
Клиент: ${CLIENT_NAME}
Маскировочный донор REALITY: ${SELECTED_DONOR}
uTLS Fingerprint: ${CLIENT_FP}
Политика Рунета: ${RU_POLICY_TEXT}

--------------------------------------------------------------------------------
1. ДОСТУП К ВЕБ-ПАНЕЛИ 3X-UI (ТОЛЬКО ЧЕРЕЗ SSH-ТУННЕЛЬ)
--------------------------------------------------------------------------------
Локальный порт: ${PANEL_LOCAL_PORT}
Секретный URL-путь: ${PANEL_SECRET_PATH}
Логин: ${PANEL_USERNAME}
Пароль: ${PANEL_PASSWORD}

Команда для запуска SSH-туннеля на вашем ПК (Windows / macOS / Linux):
ssh -N -L ${PANEL_LOCAL_PORT}:127.0.0.1:${PANEL_LOCAL_PORT} -p ${SSH_PORT} root@${SERVER_IP}

После запуска туннеля откройте в браузере:
http://127.0.0.1:${PANEL_LOCAL_PORT}${PANEL_SECRET_PATH}

--------------------------------------------------------------------------------
2. КЛЮЧ ПОДКЛЮЧЕНИЯ VLESS-REALITY (ДЛЯ КЛИЕНТОВ HAPP / V2RAYN / V2BOX)
--------------------------------------------------------------------------------
UUID: ${CLIENT_UUID}
Public Key: ${PUBLIC_KEY}
Short ID: ${SHORT_ID}
SNI: ${SELECTED_DONOR}
Fingerprint (fp): ${CLIENT_FP}
Flow: xtls-rprx-vision

Готовая ссылка:
${VLESS_LINK}

--------------------------------------------------------------------------------
3. ПРОСТАЯ МАРШРУТИЗАЦИЯ ДЛЯ РФ (ОБХОД РФ В 2 КЛИКА)
--------------------------------------------------------------------------------
В настройках вашего VPN-клиента (Happ, v2rayNG, v2rayN, NekoBox, V2Box, Streisand,
Hiddify) включите встроенный режим «Обход РФ» / «Bypass Russia», чтобы российские
банки, Госуслуги, Ozon, WB и Яндекс работали напрямую с домашнего интернета.

Опциональный автономный пресет маршрутизации для Happ (без внешних загрузок):
${HAPP_ROUTING_LINK}
================================================================================
EOF
chmod 600 "$CREDENTIALS_FILE"

# Итоговый экран успеха
clear 2>/dev/null || true
echo -e "${C_GREEN}"
cat << "EOF"
  ██████╗ ███████╗██████╗ ██╗      ██████╗ ██╗   ██╗███████╗██████╗
  ██╔══██╗██╔════╝██╔══██╗██║     ██╔═══██╗╚██╗ ██╔╝██╔════╝██╔══██╗
  ██║  ██║█████╗  ██████╔╝██║     ██║   ██║ ╚████╔╝ █████╗  ██║  ██║
  ██║  ██║██╔══╝  ██╔═══╝ ██║     ██║   ██║  ╚██╔╝  ██╔══╝  ██║  ██║
  ██████╔╝███████╗██║     ███████╗╚██████╔╝   ██║   ███████╗██████╔╝
  ╚═════╝ ╚══════╝╚═╝     ╚══════╝ ╚═════╝    ╚═╝   ╚══════╝╚═════╝
EOF
echo -e "${C_RESET}"
echo -e "${C_BOLD}Установка успешно завершена! Ваш узел VLESS-REALITY полностью готов к работе.${C_RESET}\n"

echo -e "${C_YELLOW}╔══════════════════════════════════════════════════════════════════════════════╗${C_RESET}"
echo -e "${C_YELLOW}║ [KEY] ВАША ГОТОВАЯ ССЫЛКА ПОДКЛЮЧЕНИЯ VLESS-REALITY                          ║${C_RESET}"
echo -e "${C_YELLOW}╚══════════════════════════════════════════════════════════════════════════════╝${C_RESET}"
echo -e "${C_CYAN}${VLESS_LINK}${C_RESET}\n"

# Вывод компактного UTF8 QR-кода
echo -e "${C_BOLD}Сканируйте QR-код через Happ / V2Box / v2rayN прямо с экрана:${C_RESET}"
qrencode -t UTF8 "${VLESS_LINK}" || true
echo ""

echo -e "${C_CYAN}--------------------------------------------------------------------------------${C_RESET}"
echo -e "${C_BOLD}🛡️ ДОСТУП К ВЕБ-ПАНЕЛИ 3X-UI:${C_RESET}"
echo -e "  » Локальный порт:  ${C_GREEN}${PANEL_LOCAL_PORT}${C_RESET} (закрыт снаружи в целях безопасности)"
echo -e "  » Секретный путь:  ${C_GREEN}${PANEL_SECRET_PATH}${C_RESET}"
echo -e "  » Логин:           ${C_GREEN}${PANEL_USERNAME}${C_RESET}"
echo -e "  » Пароль:          ${C_GREEN}${PANEL_PASSWORD}${C_RESET}"
echo ""
echo -e "${C_WHITE}Для входа в панель выполните на своём ПК в терминале:${C_RESET}"
echo -e "  ${C_YELLOW}ssh -N -L ${PANEL_LOCAL_PORT}:127.0.0.1:${PANEL_LOCAL_PORT} -p ${SSH_PORT} root@${SERVER_IP}${C_RESET}"
echo -e "  ${C_DIM}(после ввода пароля терминал будет молчать — туннель работает, не закрывайте окно!)${C_RESET}"
echo -e "Затем откройте в браузере: ${C_CYAN}http://127.0.0.1:${PANEL_LOCAL_PORT}${PANEL_SECRET_PATH}${C_RESET}"
echo -e "${C_CYAN}--------------------------------------------------------------------------------${C_RESET}"

echo -e "${C_BOLD}🌐 ПОЛИТИКА ДОСТУПА К РУНЕТУ И МАРШРУТИЗАЦИЯ:${C_RESET}"
if [ "$BLOCK_RU" -eq 1 ]; then
    if [ "${ROUTING_APPLIED:-0}" = "1" ]; then
        echo -e "  » На сервере: ${C_GREEN}Рунет закрыт (block russia — активно в Xray, режим: ${API_MODE})${C_RESET}"
    else
        echo -e "  » На сервере: ${C_RED}[!] Не удалось автоматически применить block russia (${ROUTING_ERR})${C_RESET}"
        echo -e "    ${C_YELLOW}Откройте 3x-ui → Xray Настройки → Маршрутизация и проверьте правило вручную.${C_RESET}"
    fi
else
    echo -e "  » На сервере: ${C_YELLOW}Рунет разрешён через VPN (ВНИМАНИЕ: риск бана VPS выше!)${C_RESET}"
    if [ "${ROUTING_APPLIED:-0}" != "1" ]; then
        echo -e "  » ${C_YELLOW}[!] Примечание обновления маршрутизации: ${ROUTING_ERR}${C_RESET}"
    fi
fi
echo -e "  » На телефоне/ПК: включите встроенный режим ${C_GREEN}«Обход РФ / Bypass Russia»${C_RESET}"
echo -e "    в вашем клиенте (Happ, v2rayNG, v2rayN, NekoBox, V2Box), чтобы банки,"
echo -e "    Госуслуги, Ozon и WB открывались напрямую без потерь скорости."
echo -e "  » Готовый офлайн-пресет для Happ (без внешних загрузок):"
echo -e "    ${C_DIM}${HAPP_ROUTING_LINK}${C_RESET}"
echo -e "${C_CYAN}--------------------------------------------------------------------------------${C_RESET}"

echo -e "Совет: проверьте на домашнем ПК без VPN, что донор открывается: ${C_DIM}curl -sI https://${SELECTED_DONOR}${C_RESET}"
echo -e "Все реквизиты доступа сохранены в файл: ${C_GREEN}${CREDENTIALS_FILE}${C_RESET} (chmod 600)"
echo -e "${C_GREEN}[✓] Развертывание завершено!${C_RESET}\n"
