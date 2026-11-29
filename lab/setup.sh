#!/usr/bin/env bash
# =====================================================================
#  session-hijacking-lab  ·  통합 자동 설치 스크립트 (Ubuntu 22.04)
#  단일 Ubuntu VM = 타겟(웹앱) + 게이트웨이(WAF/IDS) 겸용.
#  - LAMP + 취약 그룹웨어 앱 배포
#  - Apache + ModSecurity(mod_security2) + OWASP CRS  (WAF, 실제 403 차단)
#  - Snort NIDS (경보 전용) + 저장소 local.rules
#  - labctl 제어 도구 설치 (방어 ON/OFF 일괄 토글 + 로그 수집)
#  ⚠️ 교육용 격리망 전용. root 로 실행: sudo bash setup.sh
# =====================================================================
set -euo pipefail

# ===== 환경 변수 (현장과 다르면 여기만 수정) =====
SUBNET="192.168.100.0/24"
SERVER_IP="192.168.100.20"      # 이 Ubuntu VM (타겟+게이트웨이)
ATTACKER_IP="192.168.100.5"     # Kali
VICTIM_IP="192.168.100.30"      # Win10
REPO_URL="https://github.com/0HWAN1/session-hijacking-lab.git"
LAB_DIR="/opt/session-hijacking-lab"
WEB_DIR="/var/www/html/groupware"
DB_NAME="groupware"; DB_USER="groupware"; DB_PASS="p@ssw0rd"
CRS_TAG="v3.3.7"

[ "$(id -u)" -eq 0 ] || { echo "root 로 실행하세요:  sudo bash setup.sh"; exit 1; }

IFACE="$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}')"
IFACE="${IFACE:-ens33}"
echo "[*] 기본 인터페이스: ${IFACE} / 서브넷: ${SUBNET}"

export DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------------
# 1) 패키지 설치 (snort/tshark 프롬프트 미리 응답)
# ---------------------------------------------------------------------
echo "[*] 패키지 설치"
echo "snort snort/address_range string ${SUBNET}"  | debconf-set-selections
echo "snort snort/interface string ${IFACE}"        | debconf-set-selections
echo "wireshark-common wireshark-common/install-setuid boolean true" | debconf-set-selections

apt-get update
apt-get install -y apache2 mariadb-server php php-mysqli libapache2-mod-php \
                   libapache2-mod-security2 git curl
apt-get install -y snort  || echo "[!] snort 설치 실패 — IDS 없이 계속 (나중에 수동 설치 가능)"
apt-get install -y tshark || true

systemctl enable --now apache2 mariadb

# ---------------------------------------------------------------------
# 2) 저장소 받기 (NAT 인터넷 연결 상태에서 실행)
# ---------------------------------------------------------------------
echo "[*] 저장소 준비: ${LAB_DIR}"
if [ -d "${LAB_DIR}/.git" ]; then
  git -C "${LAB_DIR}" pull --ff-only || true
else
  git clone --depth 1 "${REPO_URL}" "${LAB_DIR}"
fi
SRC="${LAB_DIR}/target-app"

# ---------------------------------------------------------------------
# 3) DB + 스키마 + 앱 배포
# ---------------------------------------------------------------------
echo "[*] DB/스키마 생성"
mysql <<SQL
CREATE DATABASE IF NOT EXISTS ${DB_NAME};
CREATE USER IF NOT EXISTS '${DB_USER}'@'localhost' IDENTIFIED BY '${DB_PASS}';
GRANT ALL ON ${DB_NAME}.* TO '${DB_USER}'@'localhost';
FLUSH PRIVILEGES;
SQL
mysql "${DB_NAME}" < "${SRC}/schema.sql"

echo "[*] 앱 배포: ${WEB_DIR}"
mkdir -p "${WEB_DIR}"
cp -r "${SRC}/." "${WEB_DIR}/"
chown -R www-data:www-data "${WEB_DIR}"

# 취약/안전 버전 guestbook 보관 (labctl escape 토글용)
install -d /opt/lab
cp "${WEB_DIR}/guestbook.php" /opt/lab/guestbook.vuln.php
python3 - "${WEB_DIR}/guestbook.php" /opt/lab/guestbook.safe.php <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
t = open(src, encoding='utf-8').read()
vuln = "echo '<b>' . $row['name'] . '</b>: ' . $row['message'];"
safe = ("echo '<b>' . htmlspecialchars($row['name'], ENT_QUOTES, 'UTF-8') . '</b>: ' "
        ". htmlspecialchars($row['message'], ENT_QUOTES, 'UTF-8');")
if vuln not in t:
    raise SystemExit('[!] guestbook.php 취약 라인을 찾지 못함 — 저장소 버전 확인 필요')
open(dst, 'w', encoding='utf-8').write(t.replace(vuln, safe))
print('[+] guestbook 안전 버전 생성')
PY

# ---------------------------------------------------------------------
# 4) ModSecurity(WAF) + OWASP CRS
# ---------------------------------------------------------------------
echo "[*] ModSecurity + CRS 구성"
[ -f /etc/modsecurity/modsecurity.conf ] || \
  cp /etc/modsecurity/modsecurity.conf-recommended /etc/modsecurity/modsecurity.conf
sed -i 's/^SecRuleEngine .*/SecRuleEngine On/' /etc/modsecurity/modsecurity.conf
sed -i 's#^SecAuditLog .*#SecAuditLog /var/log/apache2/modsec_audit.log#' /etc/modsecurity/modsecurity.conf

if [ ! -d /etc/modsecurity/crs ]; then
  git clone --depth 1 -b "${CRS_TAG}" https://github.com/coreruleset/coreruleset /etc/modsecurity/crs
fi
[ -f /etc/modsecurity/crs/crs-setup.conf ] || \
  cp /etc/modsecurity/crs/crs-setup.conf.example /etc/modsecurity/crs/crs-setup.conf
cp "${LAB_DIR}/modsecurity/custom-rules.conf" /etc/modsecurity/custom-rules.conf

mkdir -p /var/cache/modsecurity
# 베이스라인: WAF OFF (labctl 로 토글)
echo "SecRuleEngine Off" > /etc/modsecurity/waf-engine.conf

cat > /etc/apache2/mods-available/security2.conf <<'CONF'
<IfModule security2_module>
    SecDataDir /var/cache/modsecurity
    IncludeOptional /etc/modsecurity/modsecurity.conf
    IncludeOptional /etc/modsecurity/waf-engine.conf
    IncludeOptional /etc/modsecurity/crs/crs-setup.conf
    IncludeOptional /etc/modsecurity/crs/rules/*.conf
    IncludeOptional /etc/modsecurity/custom-rules.conf
</IfModule>
CONF
a2enmod security2 headers >/dev/null

# ---------------------------------------------------------------------
# 5) 세션 하드닝 토글 (php.ini, 베이스라인 OFF)
# ---------------------------------------------------------------------
PHP_CONFD="$(ls -d /etc/php/*/apache2/conf.d 2>/dev/null | head -1)"
if [ -n "${PHP_CONFD}" ]; then
  printf 'session.cookie_httponly = 0\nsession.cookie_samesite =\n' \
    > "${PHP_CONFD}/99-lab-harden.ini"
fi

systemctl restart apache2

# ---------------------------------------------------------------------
# 6) Snort NIDS 룰/네트워크 설정
# ---------------------------------------------------------------------
if command -v snort >/dev/null 2>&1; then
  echo "[*] Snort 룰/네트워크 설정"
  install -d /etc/snort/rules /var/log/snort
  cp "${LAB_DIR}/snort/local.rules" /etc/snort/rules/local.rules
  if [ -f /etc/snort/snort.debian.conf ]; then
    sed -i "s#^DEBIAN_SNORT_HOME_NET=.*#DEBIAN_SNORT_HOME_NET=\"${SUBNET}\"#"  /etc/snort/snort.debian.conf || true
    sed -i "s#^DEBIAN_SNORT_INTERFACE=.*#DEBIAN_SNORT_INTERFACE=\"${IFACE}\"#" /etc/snort/snort.debian.conf || true
  fi
  if [ -f /etc/snort/snort.conf ]; then
    sed -i "s#^ipvar HOME_NET .*#ipvar HOME_NET ${SUBNET}#"     /etc/snort/snort.conf || true
    sed -i "s#^var HOME_NET .*#var HOME_NET ${SUBNET}#"         /etc/snort/snort.conf || true
    sed -i "s#^ipvar EXTERNAL_NET .*#ipvar EXTERNAL_NET any#"   /etc/snort/snort.conf || true
    sed -i "s#^var EXTERNAL_NET .*#var EXTERNAL_NET any#"       /etc/snort/snort.conf || true
    grep -q 'local.rules' /etc/snort/snort.conf || echo 'include $RULE_PATH/local.rules' >> /etc/snort/snort.conf
  fi
else
  echo "[!] snort 미설치 — IDS 단계는 건너뜀"
fi

# ---------------------------------------------------------------------
# 7) labctl 제어 도구 설치
# ---------------------------------------------------------------------
echo "[*] labctl 설치: /usr/local/bin/labctl"
cat > /usr/local/bin/labctl <<'LABCTL_EOF'
#!/usr/bin/env bash
# labctl — 세션 하이재킹 랩 제어 (방어 토글 + 로그 수집)
WEB_DIR="/var/www/html/groupware"
ENGINE="/etc/modsecurity/waf-engine.conf"
HARDEN="$(ls /etc/php/*/apache2/conf.d/99-lab-harden.ini 2>/dev/null | head -1)"
VULN="/opt/lab/guestbook.vuln.php"
SAFE="/opt/lab/guestbook.safe.php"
RESULTS="/opt/lab/results"
MODSEC_LOG="/var/log/apache2/modsec_audit.log"
ACCESS="/var/log/apache2/access.log"
SNORT_LIVE="/var/log/snort/lab-alert.txt"
IFACE="$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}')"; IFACE="${IFACE:-ens33}"

[ "$(id -u)" -eq 0 ] || exec sudo "$0" "$@"
reload(){ systemctl reload apache2 2>/dev/null || systemctl restart apache2; }

waf(){ case "${1:-}" in
  on)  echo "SecRuleEngine On"  > "$ENGINE"; reload; echo "[WAF] On (403 차단)";;
  off) echo "SecRuleEngine Off" > "$ENGINE"; reload; echo "[WAF] Off";;
  *)   awk '{print $2}' "$ENGINE" 2>/dev/null;; esac; }

harden(){ case "${1:-}" in
  on)  printf 'session.cookie_httponly = 1\nsession.cookie_samesite = Strict\n' > "$HARDEN"; reload; echo "[Harden] On (HttpOnly+SameSite)";;
  off) printf 'session.cookie_httponly = 0\nsession.cookie_samesite =\n'        > "$HARDEN"; reload; echo "[Harden] Off";;
  *)   grep -q 'httponly = 1' "$HARDEN" 2>/dev/null && echo on || echo off;; esac; }

escape(){ case "${1:-}" in
  on)  cp "$SAFE" "$WEB_DIR/guestbook.php"; echo "[Escape] On (htmlspecialchars 적용)";;
  off) cp "$VULN" "$WEB_DIR/guestbook.php"; echo "[Escape] Off (저장형 XSS 취약)";;
  *)   diff -q "$SAFE" "$WEB_DIR/guestbook.php" >/dev/null 2>&1 && echo on || echo off;; esac; }

clean(){
  mysql groupware -e "TRUNCATE TABLE guestbook;" 2>/dev/null || true
  : > "$MODSEC_LOG" 2>/dev/null || true
  : > "$SNORT_LIVE" 2>/dev/null || true
  : > /var/log/snort/alert 2>/dev/null || true
  echo "[clean] 방명록/로그 초기화"
}

status(){
  echo "WAF(ModSecurity) : $(waf)"
  echo "세션 하드닝       : $(harden)"
  echo "출력 이스케이프   : $(escape)"
}

phase(){ case "${1:-}" in
  baseline) waf off; harden off; escape off; clean; echo "== [단계] 방어 미적용 베이스라인 ==";;
  waf)      waf on;  harden off; escape off; clean; echo "== [단계] 단일 방어(WAF) ==";;
  full)     waf on;  harden on;  escape on;  clean; echo "== [단계] 다층 방어(NIDS+WAF+하드닝) ==";;
  *) echo "사용: labctl phase {baseline|waf|full}";; esac; status; }

snortrun(){
  command -v snort >/dev/null || { echo "snort 미설치"; exit 1; }
  mkdir -p /var/log/snort
  echo "[snort] ${IFACE} 실시간 경보 (Ctrl+C 종료). 로그: ${SNORT_LIVE}"
  stdbuf -oL snort -A console -q -c /etc/snort/snort.conf -i "$IFACE" -k none 2>&1 | tee -a "$SNORT_LIVE"
}

collect(){
  local tag="${1:-run}" ts dir
  ts="$(date +%Y%m%d_%H%M%S)"; dir="${RESULTS}/${ts}_${tag}"; mkdir -p "$dir"
  status > "$dir/01_toggle-status.txt" 2>&1
  cat "$SNORT_LIVE" /var/log/snort/alert 2>/dev/null > "$dir/02_snort-alerts.txt" || true
  cp "$MODSEC_LOG" "$dir/03_modsec_audit.log" 2>/dev/null || true
  awk '$9 ~ /403/' "$ACCESS" 2>/dev/null > "$dir/04_apache-403.txt" || true
  local s1 s2 s3 w403
  s1=$(grep -c 1000001 "$dir/02_snort-alerts.txt" 2>/dev/null || true); s1=${s1:-0}
  s2=$(grep -c 1000002 "$dir/02_snort-alerts.txt" 2>/dev/null || true); s2=${s2:-0}
  s3=$(grep -c 1000003 "$dir/02_snort-alerts.txt" 2>/dev/null || true); s3=${s3:-0}
  w403=$(wc -l < "$dir/04_apache-403.txt" 2>/dev/null || true); w403=${w403:-0}
  cat > "$dir/00_summary.txt" <<SUM
[수집 요약] ${ts}  단계=${tag}
$(status)
--- Snort 경보 건수 ---
XSS 쿠키유출(sid 1000001) : ${s1}
RST 폭주(sid 1000002)     : ${s2}
C2 PHPSESSID(sid 1000003) : ${s3}
--- WAF ---
ModSecurity 403 차단 건수 : ${w403}
SUM
  cat "$dir/00_summary.txt"
  tar -czf "${dir}.tar.gz" -C "$RESULTS" "${ts}_${tag}" 2>/dev/null || true
  echo "[collect] 저장: ${dir}"
  echo "[collect] 전달용 압축: ${dir}.tar.gz"
}

netip(){
  local ip="${1:-192.168.100.20}"
  cat > /etc/netplan/99-lab.yaml <<NET
network:
  version: 2
  ethernets:
    ${IFACE}:
      dhcp4: no
      addresses: [${ip}/24]
NET
  chmod 600 /etc/netplan/99-lab.yaml
  netplan apply
  echo "[netip] ${IFACE} -> ${ip}/24 (VMnet10 격리망 고정 IP)"
}

cmd="${1:-status}"; shift || true
case "$cmd" in
  waf) waf "$@";; harden) harden "$@";; escape) escape "$@";;
  phase) phase "$@";; clean) clean;; status) status;;
  snort) snortrun;; collect) collect "$@";; netip) netip "$@";;
  *) cat <<HELP
labctl — 세션 하이재킹 랩 제어
  labctl status                   현재 방어 토글 상태
  labctl phase baseline|waf|full  실험 단계 일괄 설정 (+방명록/로그 초기화)
  labctl waf on|off               WAF(ModSecurity) 403 차단 토글
  labctl harden on|off            세션 쿠키 HttpOnly/SameSite 토글
  labctl escape on|off            방명록 출력 이스케이프 토글
  labctl clean                    방명록/로그 초기화
  labctl snort                    실시간 Snort 경보 보기 (스크린샷용)
  labctl collect <이름>           로그 수집 -> /opt/lab/results/
  labctl netip [IP]               VMnet10 고정 IP 적용 (기본 .20)
HELP
;;
esac
LABCTL_EOF
chmod +x /usr/local/bin/labctl

# ---------------------------------------------------------------------
# 완료 안내
# ---------------------------------------------------------------------
cat <<DONE

=====================================================================
[+] 설치 완료
    타겟 앱 :  http://${SERVER_IP}/groupware/login.php   (admin / password)
    현재 상태: 방어 전부 OFF (베이스라인)

다음 순서:
  1) VM 을 NAT -> VMnet10 으로 전환
  2) sudo labctl netip ${SERVER_IP}      # 고정 IP (.20)
  3) sudo labctl status                  # 토글 상태 확인
  4) 실험:
       sudo labctl phase baseline   # 방어 미적용
       sudo labctl phase waf        # 단일 방어(WAF)
       sudo labctl phase full       # 다층 방어
     각 단계: labctl snort (경보) + 공격 재현 후 -> sudo labctl collect <단계명>
=====================================================================
DONE
