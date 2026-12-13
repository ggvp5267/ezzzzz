#!/usr/bin/env bash
set -e

echo ">>> 1. Конфиг systemd-timesyncd"
sudo apt install systemd-timesyncd
sudo tee /etc/systemd/timesyncd.conf > /dev/null << EOF
[Time]
NTP=time.belgium.by
FallbackNTP=1.by.pool.ntp.org
RootDistanceMaxSec=5
PollIntervalMinSec=32
PollIntervalMaxSec=2048
EOF

echo ">>> 2. Установка часового пояса Минск"
sudo timedatectl set-timezone Europe/Minsk

echo ">>> 3. Активация и перезапуск службы"
sudo systemctl enable --now systemd-timesyncd.service
sudo systemctl restart systemd-timesyncd.service

echo ">>> 4. Перезапуск rsyslog, чтобы подхватить новую зону"
sudo systemctl restart rsyslog

echo ">>> ПРОВЕРКА:"
timedatectl status
timedatectl timesync-status



# === ПОДСТАВЬ СВОЙ IP ===
PC_IP="192.168.20.50"   # <-- замени на реальный IP ВМ Krivonosov PC
HOST_IP="10.0.2.2"      # стандартный адрес хоста через обычный NAT-адаптер
SURNAME="Krivonosov"
# =========================

echo ">>> 0. Установка iptables и iptables-persistent"
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y iptables iptables-persistent

echo ">>> 1. Очистка текущих правил INPUT (чистый старт)"
sudo iptables -F INPUT
sudo iptables -X LOG_DROP 2>/dev/null || true
sudo iptables -X LOG_DROP_TCPSCAN 2>/dev/null || true
sudo iptables -P INPUT ACCEPT   # временно, чтобы не отрезать себя от SSH при настройке

echo ">>> 2. Создание пользовательской цепочки LOG_DROP_TCPSCAN (XMAS + FIN scan)"
sudo iptables -N LOG_DROP_TCPSCAN
sudo iptables -A LOG_DROP_TCPSCAN -p tcp --tcp-flags ALL FIN,PSH,URG \
    -j LOG --log-prefix "TCP XMAS SCAN! " --log-level 4
sudo iptables -A LOG_DROP_TCPSCAN -p tcp --tcp-flags ALL FIN,PSH,URG -j DROP
sudo iptables -A LOG_DROP_TCPSCAN -p tcp --tcp-flags FIN,ACK FIN \
    -j LOG --log-prefix "TCP FIN SCAN! " --log-level 4
sudo iptables -A LOG_DROP_TCPSCAN -p tcp --tcp-flags FIN,ACK FIN -j DROP

echo ">>> 3. Создание пользовательской цепочки LOG_DROP (для неразрешённых SSH-попыток)"
sudo iptables -N LOG_DROP
sudo iptables -A LOG_DROP -p tcp -m tcp --dport 22 -m state --state NEW \
    -j LOG --log-prefix "Failed SSH connection: " --log-level 4
sudo iptables -A LOG_DROP -p tcp -m tcp --dport 22 -m state --state NEW -j DROP

echo ">>> 4. Сборка цепочки INPUT в нужном порядке"
# 4.1 Проверка на сканирование — САМОЕ ПЕРВОЕ правило, для всего трафика
sudo iptables -A INPUT -p tcp -j LOG_DROP_TCPSCAN

# 4.2 Разрешить весь трафик на loopback
sudo iptables -A INPUT -i lo -j ACCEPT

# 4.3 Логирование ВСЕХ новых SSH-подключений (разрешённых и нет — на этом этапе ещё не решено)
sudo iptables -A INPUT -p tcp -m tcp --dport 22 -m state --state NEW \
    -j LOG --log-prefix "New SSH connection: " --log-level 6

# 4.4 Логирование завершения SSH-соединений (флаг FIN)
sudo iptables -A INPUT -p tcp -m tcp --dport 22 --tcp-flags FIN FIN \
    -j LOG --log-prefix "SSH connection CLOSE: " --log-level 6

# 4.5 Разрешить SSH с ВМ Krivonosov PC
sudo iptables -A INPUT -s ${PC_IP} -p tcp -m tcp --dport 22 -j ACCEPT

# 4.6 Разрешить SSH с хоста (через обычный NAT-адаптер)
sudo iptables -A INPUT -s ${HOST_IP} -p tcp -m tcp --dport 22 -j ACCEPT

# 4.7 Все прочие попытки SSH (не от PC_IP и не от HOST_IP) — считаются неудачными/заблокированными
sudo iptables -A INPUT -p tcp -m tcp --dport 22 -m state --state NEW -j LOG_DROP

echo ">>> 5. Установка политики по умолчанию DROP (применяется последней!)"
sudo iptables -P INPUT DROP

echo ">>> 6. Проверка правил"
sudo iptables --line-numbers -vnL

echo ">>> 7. Сохранение правил в требуемый методичкой файл"
sudo mkdir -p /etc/iptables
sudo iptables-save | sudo tee /etc/iptables/iptables${SURNAME}.rules > /dev/null

echo ">>> 8. Копия в стандартный путь — ЭТО обеспечивает сохранение правил после перезагрузки"
sudo cp /etc/iptables/iptables${SURNAME}.rules /etc/iptables/rules.v4
sudo systemctl enable netfilter-persistent
sudo systemctl restart netfilter-persistent

echo ">>> ГОТОВО"



SURNAME="Krivonosov"

echo ">>> 1. Редирект логов 'New SSH / SSH connection CLOSE' в Surname_iptables_SSH.log"
sudo tee /etc/rsyslog.d/10-iptables-ssh.conf > /dev/null << EOF
:msg, contains, "New SSH connection:" -/var/log/${SURNAME}_iptables_SSH.log
& ~
:msg, contains, "SSH connection CLOSE:" -/var/log/${SURNAME}_iptables_SSH.log
& ~
EOF

echo ">>> 2. Редирект 'Failed SSH connection' в iptables_Failed_SSH.log"
sudo tee /etc/rsyslog.d/20-iptables-failedssh.conf > /dev/null << EOF
:msg, contains, "Failed SSH connection:" -/var/log/iptables_Failed_SSH.log
& ~
EOF

echo ">>> 3. Редирект сканирований XMAS/FIN в iptables_TCPSCAN.log"
sudo tee /etc/rsyslog.d/30-iptables-tcpscan.conf > /dev/null << EOF
:msg, contains, "TCP XMAS SCAN!" -/var/log/iptables_TCPSCAN.log
& ~
:msg, contains, "TCP FIN SCAN!" -/var/log/iptables_TCPSCAN.log
& ~
EOF

echo ">>> 4. Создание файлов логов заранее (чтобы не было ошибок прав)"
sudo touch /var/log/${SURNAME}_iptables_SSH.log /var/log/iptables_Failed_SSH.log /var/log/iptables_TCPSCAN.log
sudo chmod 640 /var/log/${SURNAME}_iptables_SSH.log /var/log/iptables_Failed_SSH.log /var/log/iptables_TCPSCAN.log

echo ">>> 5. Перезапуск rsyslog"
sudo systemctl restart rsyslog
sudo systemctl enable rsyslog

echo ">>> ГОТОВО"




SURNAME="Krivonosov"

sudo tee /etc/logrotate.d/iptables > /dev/null << EOF
/var/log/${SURNAME}_iptables_SSH.log {
daily
rotate 7
compress
create
missingok
notifempty
}
/var/log/iptables_Failed_SSH.log {
daily
rotate 7
compress
create
missingok
notifempty
}
/var/log/iptables_TCPSCAN.log {
daily
rotate 7
compress
create
missingok
notifempty
}
EOF

echo ">>> Проверка плана ротации (без фактического выполнения)"
sudo logrotate -d /etc/logrotate.d/iptables

echo ">>> Принудительный тестовый запуск ротации (создаёт архивы)"
sudo logrotate -f /etc/logrotate.d/iptables

echo ">>> Проверка созданных архивов"
ls -la /var/log/ | grep -E "${SURNAME}_iptables_SSH|iptables_Failed_SSH|iptables_TCPSCAN"







SURNAME="Krivonosov"

echo ">>> 1. Файлы логов iptables"
sudo chmod 777 /var/log/${SURNAME}_iptables_SSH.log 2>/dev/null || true
sudo chmod 777 /var/log/iptables_Failed_SSH.log      2>/dev/null || true
sudo chmod 777 /var/log/iptables_TCPSCAN.log         2>/dev/null || true

echo ">>> 2. Конфиги rsyslog"
sudo chmod 777 /etc/rsyslog.d/10-iptables-ssh.conf        2>/dev/null || true
sudo chmod 777 /etc/rsyslog.d/20-iptables-failedssh.conf  2>/dev/null || true
sudo chmod 777 /etc/rsyslog.d/30-iptables-tcpscan.conf    2>/dev/null || true
sudo chmod 777 /etc/rsyslog.d/01-iptables-custom.conf     2>/dev/null || true

echo ">>> 3. Конфиг logrotate"
sudo chmod 777 /etc/logrotate.d/iptables 2>/dev/null || true

echo ">>> 4. Сохранённые правила iptables"
sudo mkdir -p /etc/iptables
sudo chmod 777 /etc/iptables 2>/dev/null || true
sudo chmod 777 /etc/iptables/iptables${SURNAME}.rules 2>/dev/null || true
sudo chmod 777 /etc/iptables/rules.v4                 2>/dev/null || true

echo ">>> 5. Конфиг синхронизации времени"
sudo chmod 777 /etc/systemd/timesyncd.conf 2>/dev/null || true

echo ">>> 6. Скрипты, которые вы создавали в домашнем каталоге"
for f in setup_timesync.sh run_scans.sh setup-router.sh PZ5.sh; do
    if [ -f "$HOME/$f" ]; then
        chmod 777 "$HOME/$f"
    fi
done

echo ">>> 7. Каталог с логами (чтобы точно можно было писать/читать)"
sudo chmod 755 /var/log

echo ">>> Готово. Текущие права на целевые файлы:"
ls -la /var/log/${SURNAME}_iptables_SSH.log \
       /var/log/iptables_Failed_SSH.log \
       /var/log/iptables_TCPSCAN.log 2>/dev/null || true
ls -la /etc/rsyslog.d/*iptables* 2>/dev/null || true
ls -la /etc/logrotate.d/iptables 2>/dev/null || true
ls -la /etc/iptables/ 2>/dev/null || true
