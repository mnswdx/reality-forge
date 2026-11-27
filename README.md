# ⚡ Reality Forge

> **Автоматический One-Click инсталлятор эталонного узла VLESS-REALITY + 3x-ui для Linux VPS (v1.4.0).**  
> Развернул, отсканировал QR-код и пользуешься. С живой проверкой SNI-доноров (TLS 1.3 + `h2` + `X25519`), выбором политики Рунета (`block russia`), быстрым добавлением клиентов (`--add-client`), Swap + TCP BBR и изоляцией админки за SSH-туннелем.

[![License: Unlicense](https://img.shields.io/badge/License-Unlicense-blue.svg)](LICENSE)
[![Protocol](https://img.shields.io/badge/Protocol-VLESS--REALITY-success.svg)](https://github.com/XTLS/Xray-core)
[![Flow](https://img.shields.io/badge/Flow-xtls--rprx--vision-orange.svg)](https://github.com/XTLS/Xray-core)
[![Platform](https://img.shields.io/badge/OS-Ubuntu%20%7C%20Debian-lightgrey.svg)](https://ubuntu.com)

---

## 🚀 Быстрый старт (Развертывание в 1 команду)

Подключитесь к чистому VPS по SSH (`root@<IP_СЕРВЕРА>`) и выполните одну команду:

```bash
curl -sSL https://raw.githubusercontent.com/mnswdx/reality-forge/main/install.sh | bash
```

> [!NOTE]
> Скрипт совместим с **Ubuntu 20.04 / 22.04 / 24.04** и **Debian 11 / 12**. Время развертывания — около 1–2 минут.

### Дополнительные флаги запуска
Для автоматизации или кастомизации скрипт поддерживает параметры:

```bash
bash <(curl -sSL https://raw.githubusercontent.com/mnswdx/reality-forge/main/install.sh) --donor tweakers.net --inbound my-nl --client egorka --fp firefox --block-ru --non-interactive
```

- `--donor <домен>` — задать маскировочный SNI вручную;
- `--inbound <название>` (или `--name`) — задать название входящего подключения (Remark) в `3x-ui`;
- `--client <имя>` — задать имя первого клиента в `3x-ui`;
- `--add-client <имя>` — быстро добавить ещё одного клиента к существующему узлу на порту `443` без переустановки (выдаёт новую ссылку и QR-код);
- `--fp <отпечаток>` — выбрать клиентский uTLS fingerprint (`chrome`, `firefox`, `safari`, `ios`, `randomized`);
- `--block-ru` — закрыть трафик к Рунету (`geoip:ru`, `*.ru`, `*.su`, `*.рф`) прямо на сервере (`block russia`, режим по умолчанию — защищает VPS);
- `--allow-ru` — пропустить Рунет через сервер для клиентской раздельной маршрутизации (**внимание: риск блокировки/бана сервера выше!**);
- `-y, --non-interactive` — полностью автоматический режим без вопросов.

---

## ⚠️ Как правильно подбирать SNI-донора для REALITY

Многие руководства советуют брать случайные популярные домены (`microsoft.com`, `google.com`, `yahoo.com`) без проверки. Это может привести к проблемам по трём причинам:

```
┌────────────────────────────────────────────────────────────────────────────────────────┐
│  ❌ ЧТО ЛОМАЕТ МАСКИРОВКУ VLESS-REALITY?                                               │
├────────────────────────────────────────────────────────────────────────────────────────┤
│  1. IP-SNI / ASN Mismatch:                                                             │
│     Если ваш сервер стоит на бюджетном европейском хостинге, а SNI указывает на домен  │
│     крупной корпорации с собственной сетью (и не совпадает по локации/ASN), это        │
│     создаёт статистическую аномалию при анализе трафика.                               │
│                                                                                        │
│  2. Отсутствие TLS 1.3 / ALPN h2 / X25519 или 301-редиректы:                           │
│     Если домен перенаправляет на другой URL (301/302) или не держит HTTP/2 (h2),       │
│     при активной проверке (Fallback) DPI заметит некорректный ответ.                   │
│                                                                                        │
│  3. Блокировка самого SNI в сети клиента:                                              │
│     Даже идеальный локальный сайт не подойдёт, если он заблокирован вашим домашним     │
│     провайдером / ТСПУ — в этом случае клиент не сможет завершить TLS-рукопожатие.     │
└────────────────────────────────────────────────────────────────────────────────────────┘
```

### ✅ Как делает Reality Forge (v1.2.0):
1. Определяет страну и ASN вашего VPS и прогоняет пул проверенных доноров региона через **живой тест** (`TLSv1.3` + `ALPN h2` + `X25519` + валидный сертификат + отсутствие `301/302` редиректов).
2. Позволяет задать свой домен с автоматической очисткой и проверкой параметров перед записью в конфиг.
3. После установки напоминает проверить доступность выбранного домена с вашего домашнего ПК:
   `curl -sI https://<SELECTED_DONOR>` (должен возвращать `200`/`400`/`404` без VPN).

---

## 🛠️ Что Reality Forge делает «из коробки»

1. **Анализ геолокации и живая валидация донора:**
   - Определяет внешний IPv4, город и страну сервера (`ip-api.com` с резервом `ipinfo.io` через `jq`).
   - Проверяет кандидатов SNI живым `openssl s_client` и `curl` перед настройкой.
2. **Подготовка ОС (Swap + TCP BBR):**
   - Автоматически создаёт `1G Swap` (`/swapfile`), если swap отсутствует — защищает бюджетные VPS (512MB–1GB RAM) от падения по OOM-killer.
   - Включает алгоритм контроля перегрузки **TCP BBR** и планировщик `fq`, оптимизирует буферы и лимиты сокетов.
3. **Установка и харденинг `3x-ui` (MHSanaei):**
   - Использует официальный non-interactive режим `3x-ui` и штатный CLI (`x-ui setting`) с корректным bcrypt-хэшированием пароля.
   - Панель привязывается **исключительно к `127.0.0.1`** — веб-интерфейс недоступен из интернета для ботов Shodan/Censys и сканеров.
   - Порт панели выбирается автоматически с проверкой занятости (базовый `5541`).
4. **Файрвол (UFW) и защита от брутфорса (Fail2ban):**
   - Открывает только активный порт SSH (`22/tcp` или кастомный из `sshd -T`) и `443/tcp` для VLESS-REALITY.
   - Включает защиту SSH и IP Limit через Fail2ban.
5. **Настройка VLESS-REALITY через API панели:**
   - Генерирует ключи `x25519` (совместимо как со старым, так и с новым форматом Xray v25+/v26+ `PrivateKey` / `Password`), UUID и 8-символьный `Short ID`.
   - Создаёт Inbound (`VLESS`, порт `443`, `xtls-rprx-vision`, сниффинг `http/tls/quic`) через локальный REST API `3x-ui` (с резервным fallback в SQLite и `client_traffics`).
6. **Клиентская ссылка и QR-код:**
   - Выводит готовую ссылку `vless://...` и ASCII QR-код прямо в терминал.
   - Сохраняет реквизиты в `/root/reality-forge-credentials.txt` с правами `chmod 600`.

---

## 🖥️ Как зайти в веб-панель 3x-ui (Безопасный SSH-туннель)

Поскольку панель привязана к `127.0.0.1`, доступ к ней осуществляется через зашифрованный SSH-туннель:

1. На вашем компьютере (в Windows PowerShell, терминале macOS или Linux) выполните команду:
   ```bash
   ssh -N -L 5541:127.0.0.1:5541 root@<IP_ВАШЕГО_СЕРВЕРА>
   ```
2. Откройте браузер и перейдите по адресу:
   ```text
   http://127.0.0.1:5541/forge-xxxxxxxx/
   ```
   *(точные данные порта, пути, логина и пароля скрипт выведет в конце установки и сохранит в `/root/reality-forge-credentials.txt`)*.

---

## 📱 Клиенты для подключения

| Платформа | Рекомендуемый клиент | Как добавить |
| :--- | :--- | :--- |
| **iOS / iPadOS** | **Happ** или **V2Box** / **Streisand** | Отсканировать QR-код камерой в приложении |
| **Android** | **Happ**, **v2rayNG** или **NekoBox** | Отсканировать QR-код или вставить `vless://` из буфера |
| **Windows** | **Happ**, **v2rayN** или **NekoBox** | Скопировать ссылку `vless://` и нажать `Ctrl+V` |
| **macOS** | **V2Box** или **FoXray** | Добавить через буфер обмена или QR-код |

---

## ⚡ Простая маршрутизация для РФ (в 2 клика)

Для большинства пользователей не нужны сложные конфиги или загрузка внешних `.dat`-баз с GitHub:

1. **На сервере (выбирается при установке):**
   - **Закрыть Рунет (`block russia`, по умолчанию)** — сервер сам блокирует доступ к `*.ru`, `*.su`, `*.рф` и `geoip:ru` через туннель. Это страхует сервер, если клиент забыл включить обход РФ.
   - **Разрешить Рунет (`--allow-ru`)** — сервер пропускает российский трафик. **Внимание:** при прогоне трафика к российским сервисам через зарубежный VPS риск блокировки или деградации IP сервера выше.
2. **На вашем устройстве:**
   - **В любом клиенте** (**Happ**, **v2rayNG**, **v2rayN**, **NekoBox**, **V2Box**, **Streisand**, **Hiddify**) просто включите в настройках маршрутизации встроенный режим **«Обход РФ» / «Bypass Russia»** — российские банки, Госуслуги, Ozon, WB и Яндекс сразу пойдут напрямую с домашнего интернета без потери скорости.
   - **Опционально для Happ (автономный пресет без внешних ссылок):** если хочется импортировать правило одним копированием без скачивания `.dat`-файлов с GitHub и без `FakeDNS`, используйте эту ссылку в Happ:

```text
happ://routing/add/eyJOYW1lIjoiUlUgRGlyZWN0IChSZWFsaXR5IEZvcmdlKSIsIkRpcmVjdElwIjpbIjEwLjAuMC4wLzgiLCIxMDAuNjQuMC4wLzEwIiwiMTI3LjAuMC4wLzgiLCIxNjkuMjU0LjAuMC8xNiIsIjE3Mi4xNi4wLjAvMTIiLCIxOTIuMTY4LjAuMC8xNiIsIjIyNC4wLjAuMC80IiwiMjU1LjI1NS4yNTUuMjU1IiwiZ2VvaXA6cHJpdmF0ZSIsImdlb2lwOnJ1Il0sIkRpcmVjdFNpdGVzIjpbImRvbWFpbjpydSIsImRvbWFpbjpzdSIsImRvbWFpbjp4bi0tcDFhaSIsImRvbWFpbjp2ay5jb20iLCJkb21haW46eWFuZGV4LmNvbSJdLCJQcm94eVNpdGVzIjpbXSwiUHJveHlJcCI6W10sIkJsb2NrU2l0ZXMiOltdLCJCbG9ja0lwIjpbXSwiR2xvYmFsUHJveHkiOnRydWUsIlJvdXRlT3JkZXIiOiJibG9jay1kaXJlY3QtcHJveHkiLCJEb21haW5TdHJhdGVneSI6IklQSWZOb25NYXRjaCIsIkZha2VEbnMiOmZhbHNlLCJEb21lc3RpY0ROU0lwIjoiNzcuODguOC44IiwiRG9tZXN0aWNETlNUeXBlIjoiRG9VIiwiUmVtb3RlRE5TSXAiOiIxLjEuMS4xIiwiUmVtb3RlRE5TVHlwZSI6IkRvVSJ9
```

---

## 🧩 Единая экосистема инструментов

Reality Forge идеально дополняется другими компонентами этой экосистемы:

1. **[Reality Radar & Sentinel CLI](https://github.com/mnswdx/reality-radar-cli):**  
   Инструмент на ПК для сканирования и скоринга альтернативных доноров REALITY, смены SNI в 1 клик, контроля здоровья VPS, проверки пинга/джиттера и управления SSH-туннелем к панели.
2. **[Project Phoenix](https://github.com/mnswdx/phoenix-vps):**  
   Система автономного шифрованного бэкапа и аварийного восстановления конфигурации вашего сервера (Disaster Recovery).

*(Быстрое добавление второго ключа другу или на другое устройство после установки:)*
```bash
bash <(curl -sSL https://raw.githubusercontent.com/mnswdx/reality-forge/main/install.sh) --add-client phone2
```

---

## 📄 Лицензия

Распространяется свободно в общественном достоянии под лицензией [The Unlicense](LICENSE). Никаких ограничений, свободно для личного и коммерческого использования.
