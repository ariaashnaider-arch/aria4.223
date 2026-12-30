#!/usr/bin/env bash
# Bootstrap the VPS panel from a clean Ubuntu/Debian host or update an existing checkout.
set -euo pipefail
umask 077

repo='https://github.com/ariaashnaider-arch/aria4.223.git'
project='ariaatashin'
install_dir='/opt/ariaatashin'
domain=''
dry_run=0

die() { printf 'خطا: %s\n' "$*" >&2; exit 1; }
note() { printf '\n%s\n' "$*"; }
usage() {
  cat <<'HELP'
نصب پنل روی Linux amd64:
  curl -fsSL https://raw.githubusercontent.com/ariaashnaider-arch/aria4.223/main/one-click-install.sh | sudo bash

گزینه‌ها: --domain DOMAIN  --install-dir PATH  --dry-run  --help
دامنه هنگام نصب پرسیده می‌شود، یا می‌توان آن را با --domain داد. دامنه باید به IP همان سرور اشاره کند. این دستور AmneziaWG را فعال نمی‌کند.
HELP
}
while (($#)); do
  case "$1" in
    --domain|--install-dir)
      (($# >= 2)) || die "برای $1 مقدار لازم است"
      if [[ "$1" == --domain ]]; then domain="${2,,}"; else install_dir="$2"; fi
      shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) die "گزینهٔ ناشناخته: $1" ;;
  esac
done

[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || die 'سرور Linux amd64 لازم است.'
if [[ -z "$domain" && -r /dev/tty ]]; then
  read -r -p 'دامنهٔ پنل (مثلاً vpn.example.com): ' domain < /dev/tty
  domain="${domain,,}"
fi
[[ "$domain" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?\.[a-z]{2,63}$ && "$domain" != *..* ]] || die 'دامنه معتبر نیست؛ با --domain وارد کن.'
[[ "$install_dir" == /* && "$install_dir" != / && "$install_dir" != *'/../'* && "$install_dir" != *'/./'* ]] || die 'مسیر نصب باید مطلق و بدون .. باشد.'

if ((dry_run)); then
  note "پیش‌نمایش: نصب/ارتقا در $install_dir برای $domain"
  echo 'پورت‌ها: TCP 80,443,10443-10450 و UDP 10450-10452 در فایروال فعال میزبان.'
  echo 'Security Group شرکت میزبان (از جمله AWS) نیاز به دسترسی جداگانه دارد.'
  exit 0
fi
((EUID == 0)) || die 'این دستور باید با sudo اجرا شود.'

install_docker() {
  if command -v docker >/dev/null && docker compose version >/dev/null 2>&1; then return; fi
  [[ -r /etc/os-release ]] || die 'توزیع لینوکس شناسایی نشد.'
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-}:${VERSION_CODENAME:-}" in
    ubuntu:jammy|ubuntu:noble|debian:bookworm|debian:trixie) ;;
    *) die 'نصب خودکار Docker فقط روی Ubuntu 22.04/24.04 و Debian 12/13 پشتیبانی می‌شود. Docker و Compose را دستی نصب کن.' ;;
  esac
  note 'نصب Docker از مخزن رسمی Docker…'
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y ca-certificates curl git
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/$ID/gpg" -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  cat > /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/$ID
Suites: $VERSION_CODENAME
Components: stable
Architectures: amd64
Signed-By: /etc/apt/keyrings/docker.asc
EOF
  apt-get update
  if ! command -v docker >/dev/null; then
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  else
    apt-get install -y docker-compose-plugin
  fi
  if command -v systemctl >/dev/null; then systemctl enable --now docker; fi
}

install_docker
if ! command -v git >/dev/null; then
  command -v apt-get >/dev/null || die 'git را نصب کن و دوباره اجرا کن.'
  apt-get update && apt-get install -y git
fi
docker info >/dev/null || die 'Docker daemon در دسترس نیست.'
docker compose version >/dev/null || die 'افزونهٔ Docker Compose در دسترس نیست.'

# Reuse the checkout that owns the existing Compose project. Never point an
# existing named volume at a second, unrelated directory by accident.
container_id=$(docker ps -aq --filter "label=com.docker.compose.project=$project" | sed -n '1p')
if [[ -n "$container_id" ]]; then
  current_dir=$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.project.working_dir" }}' "$container_id")
  if [[ -n "$current_dir" && "$current_dir" != '<no value>' ]]; then
    if [[ "$install_dir" != /opt/ariaatashin && "$install_dir" != "$current_dir" ]]; then
      die "نصب موجود در $current_dir است؛ مسیر دیگری را انتخاب نکن."
    fi
    install_dir="$current_dir"
  fi
fi

if [[ ! -e "$install_dir" && -z "$container_id" ]] && docker volume inspect "${project}_atia-data" >/dev/null 2>&1; then
  die 'Volume دادهٔ نصب قبلی وجود دارد ولی پوشهٔ نصب پیدا نشد؛ ابتدا .env و مسیر Compose قبلی را پیدا کن تا ورود مدیر حفظ شود.'
fi

if [[ -e "$install_dir" ]]; then
  [[ -d "$install_dir/.git" ]] || die "$install_dir وجود دارد ولی checkout گیت نیست؛ نصب موجود را دستی بررسی کن."
  origin=$(git -C "$install_dir" remote get-url origin)
  case "$origin" in
    "$repo"|https://github.com/ariaashnaider-arch/aria4.223|git@github.com:ariaashnaider-arch/aria4.223.git) ;;
    *) die "مخزن موجود متفاوت است: $origin" ;;
  esac
  [[ $(git -C "$install_dir" branch --show-current) == main ]] || die 'برای ارتقا، checkout باید روی شاخهٔ main باشد.'
  git -C "$install_dir" diff --quiet && git -C "$install_dir" diff --cached --quiet || die 'فایل‌های پروژه محلی تغییر کرده‌اند؛ قبل از ارتقا آن‌ها را بررسی کن.'
  note "ارتقای نسخهٔ موجود در $install_dir…"
  git -C "$install_dir" pull --ff-only origin main
else
  [[ -z "$container_id" ]] || die 'پنل قبلاً اجرا شده ولی پوشهٔ نصب آن مشخص نیست؛ برای حفظ داده‌ها نصب خودکار متوقف شد.'
  mkdir -p "$(dirname "$install_dir")"
  note "دریافت پروژه در $install_dir…"
  git clone --depth 1 --branch main "$repo" "$install_dir"
fi

cd "$install_dir"
[[ -f compose.vps.yaml && -f Caddyfile ]] || die 'فایل‌های نصب VPS در مخزن پیدا نشدند.'
new_password=''
if [[ -f .env ]]; then
  existing_domain=$(sed -n 's/^ARIA_DOMAIN=//p' .env | tail -n 1)
  [[ -z "$existing_domain" || "$existing_domain" == "$domain" ]] || die "دامنهٔ نصب موجود $existing_domain است؛ برای حفظ گواهی و کاربران، همان دامنه را وارد کن."
  note '.env موجود حفظ شد؛ رمز و دادهٔ کاربران تغییر نمی‌کند.'
else
  command -v openssl >/dev/null || { apt-get update; apt-get install -y openssl; }
  new_password=$(openssl rand -hex 24)
  printf 'ARIA_DOMAIN=%s\nARIA_MODE=vps\nARIA_ADMIN_USER=admin\nARIA_ADMIN_PASSWORD=%s\n' "$domain" "$new_password" > .env
  chmod 0600 .env
fi

docker compose -p "$project" -f compose.vps.yaml config --quiet
note 'ساخت و راه‌اندازی پنل و Caddy…'
docker compose -p "$project" -f compose.vps.yaml up -d --build panel caddy

if command -v ufw >/dev/null && ufw status | head -n 1 | grep -q '^Status: active'; then
  ufw allow 80/tcp
  ufw allow 443/tcp
  ufw allow 10443:10450/tcp
  ufw allow 10450:10452/udp
  note 'قوانین UFW برای پورت‌های پیش‌فرض پنل ثبت شد.'
elif command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
  for rule in 80/tcp 443/tcp 10443-10450/tcp 10450-10452/udp; do firewall-cmd --permanent --add-port="$rule"; done
  firewall-cmd --reload
  note 'قوانین firewalld برای پورت‌های پیش‌فرض پنل ثبت شد.'
else
  note 'UFW/firewalld فعال پیدا نشد؛ قوانین nftables/iptables سفارشی را بررسی کن.'
fi

for _ in {1..30}; do
  if curl -fsS --max-time 2 http://127.0.0.1:8080/health | grep -q '"ready":true'; then break; fi
  sleep 2
done
if ! curl -fsS --max-time 3 http://127.0.0.1:8080/health | grep -q '"ready":true'; then
  docker compose -p "$project" -f compose.vps.yaml logs --tail=40 panel >&2
  die 'پنل هنوز آماده نیست؛ لاگ‌های بالا را بررسی کن.'
fi
note "پنل محلی آماده است: https://$domain"
if [[ -n "$new_password" ]]; then
  printf 'نام ورود: admin\nرمز اولیه: %s\n' "$new_password"
  echo 'رمز را خصوصی نگه دار؛ بعداً از تنظیمات پنل تغییرش بده.'
fi
echo 'در AWS Security Group یا فایروال شرکت VPS هم TCP 80,443,10443-10450 و UDP 10450-10452 را باز کن.'
echo 'پورت 585/UDP و سرویس AmneziaWG در این مرحله فعال نمی‌شوند.'
