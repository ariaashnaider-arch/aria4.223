#!/usr/bin/env bash
# Standalone MasterDnsVPN for the existing AWS VPS. Does not touch ariaatashin.
set -euo pipefail
umask 077

image='ghcr.io/masterking32/masterdnsvpn:v2026.11.18.210322-7198b45'
install_dir='/opt/aria-masterdns'
domain='v.ariaatashin.ir'
bind_ip=''
die() { printf 'خطا: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }
usage() {
  cat <<'HELP'
Usage: sudo bash install-masterdns-standalone.sh [--domain v.example.com] [--bind-ip PRIVATE_IP]
This installs a separate Docker Compose project, binds DNS to the chosen local
IPv4, and leaves the existing panel, Caddy, SSH and system DNS unchanged.
HELP
}
while (($#)); do
  case "$1" in
    --domain|--bind-ip)
      (($# >= 2)) || die "$1 به مقدار نیاز دارد."
      if [[ $1 == --domain ]]; then domain="${2,,}"; else bind_ip="$2"; fi
      shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) die "گزینهٔ ناشناخته: $1" ;;
  esac
done

[[ ${EUID} == 0 ]] || die 'دستور را با sudo روی خود سرور اجرا کن.'
[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || die 'این بسته برای Linux amd64 آماده شده است.'
for c in docker python3 ip curl df awk mktemp flock grep sed; do command -v "$c" >/dev/null || die "ابزار $c نصب نیست."; done
docker info >/dev/null || die 'Docker فعال نیست.'
docker compose version >/dev/null || die 'افزونهٔ Docker Compose نصب نیست.'
exec 9>/var/lock/aria-masterdns-install.lock
flock -n 9 || die 'نصب دیگری در حال اجراست.'

python3 - "$domain" <<'PY' || die 'دامنه معتبر نیست.'
import re,sys
d=sys.argv[1]
if not (len(d)<=253 and d==d.lower() and '.' in d and all(re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', x) for x in d.split('.'))):
    raise SystemExit(1)
PY
if [[ -z $bind_ip ]]; then
  bind_ip=$(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1);exit}}')
fi
python3 - "$bind_ip" <<'PY' || die 'IPv4 خصوصیِ سرور پیدا نشد؛ با --bind-ip مشخص کن.'
import ipaddress,sys
a=ipaddress.ip_address(sys.argv[1])
if a.version!=4 or a.is_loopback: raise SystemExit(1)
PY
ip -j -4 addr show | python3 -c 'import json,sys; address=sys.argv[1]; sys.exit(0 if any(a.get("local")==address for iface in json.load(sys.stdin) for a in iface.get("addr_info",[])) else 1)' "$bind_ip" || die "IP $bind_ip روی این سرور نیست."

if [[ -e $install_dir && ! -f $install_dir/.aria-masterdns-managed ]]; then
  die "$install_dir قبلاً وجود دارد و متعلق به این نصب‌کننده نیست؛ بازنویسی نکردم."
fi
if [[ -f $install_dir/.env ]]; then
  saved_domain=$(sed -n 's/^MASTERDNS_DOMAIN=//p' "$install_dir/.env")
  saved_bind=$(sed -n 's/^MASTERDNS_BIND_IP=//p' "$install_dir/.env")
  [[ $saved_domain == "$domain" && $saved_bind == "$bind_ip" ]] || die 'تنظیمات نصب قبلی متفاوت است؛ چیزی را بازنویسی نکردم.'
fi
while IFS= read -r existing; do
  [[ -n $existing ]] || continue
  workdir=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$existing")
  [[ $workdir == "$install_dir" ]] || die 'پروژهٔ Docker با نام aria-masterdns از قبل در مسیر دیگری وجود دارد؛ تغییری ندادم.'
done < <(docker ps -a --filter 'label=com.docker.compose.project=aria-masterdns' --format '{{.ID}}')

root_dir=$(docker info -f '{{.DockerRootDir}}')
free_kib=$(df -Pk "$root_dir" | awk 'NR==2 {print $4}')
[[ $free_kib =~ ^[0-9]+$ && $free_kib -ge 524288 ]] || die 'کمتر از ۵۱۲ مگابایت فضای آزاد Docker وجود دارد؛ نصب متوقف شد.'

active=$(docker ps --filter 'label=com.docker.compose.project=aria-masterdns' --filter 'label=com.docker.compose.service=masterdns' --format '{{.ID}}')
if [[ -z $active ]]; then
  # Never stop systemd-resolved or another service to take over port 53.
  python3 - "$bind_ip" <<'PY' || die "پورت ۵۳ روی $bind_ip اشغال است؛ سرویس‌های موجود را تغییر ندادم."
import socket,sys
for kind in (socket.SOCK_DGRAM,socket.SOCK_STREAM):
    s=socket.socket(socket.AF_INET,kind)
    try: s.bind((sys.argv[1],53))
    finally: s.close()
PY
fi

mkdir -p "$install_dir/data"
chmod 0700 "$install_dir" "$install_dir/data"
touch "$install_dir/.aria-masterdns-managed"
chmod 0600 "$install_dir/.aria-masterdns-managed"
say 'دریافت image رسمی و مستقل MasterDnsVPN…'
docker pull "$image"

if [[ ! -f $install_dir/data/server_config.toml ]]; then
  tmp_container=$(docker create "$image")
  trap 'docker rm -f "$tmp_container" >/dev/null 2>&1 || true' EXIT
  docker cp "$tmp_container:/usr/share/masterdnsvpn/server_config.toml.simple" "$install_dir/data/server_config.toml.tmp"
  docker rm "$tmp_container" >/dev/null
  tmp_container=''
  python3 - "$install_dir/data/server_config.toml.tmp" "$install_dir/data/server_config.toml" "$domain" <<'PY'
import json,re,sys
src,dst,domain=sys.argv[1:]
s=open(src,encoding='utf-8').read()
for pattern,replacement in ((r'(?m)^DOMAIN\s*=.*$', 'DOMAIN = '+json.dumps([domain])),
                            (r'(?m)^DATA_ENCRYPTION_METHOD\s*=.*$', 'DATA_ENCRYPTION_METHOD = 5')):
    s,count=re.subn(pattern,replacement,s)
    if count!=1: raise SystemExit('Upstream configuration format changed; refusing to install')
with open(dst,'x',encoding='utf-8') as f: f.write(s)
PY
  rm -f "$install_dir/data/server_config.toml.tmp"
  chmod 0600 "$install_dir/data/server_config.toml"
fi
python3 - "$install_dir/data/server_config.toml" "$domain" <<'PY' || die 'تنظیمات MasterDNS موجود با دامنه و AES-256-GCM سازگار نیست؛ آن را بازنویسی نکردم.'
import re,sys
s=open(sys.argv[1],encoding='utf-8').read()
domain=sys.argv[2]
def value(name):
    m=re.search(r'(?m)^'+name+r'\s*=\s*(.+)$',s)
    return m.group(1).strip() if m else None
if not (value('DOMAIN') in ('["'+domain+'"]', '["'+domain+'",]') and
        value('DATA_ENCRYPTION_METHOD') == '5' and value('UDP_PORT') == '53' and
        value('PROTOCOL_TYPE') == '"SOCKS5"'):
    raise SystemExit(1)
PY

if [[ ! -f $install_dir/.env ]]; then
  printf 'MASTERDNS_DOMAIN=%s\nMASTERDNS_BIND_IP=%s\n' "$domain" "$bind_ip" > "$install_dir/.env"
  chmod 0600 "$install_dir/.env"
fi
if [[ ! -f $install_dir/compose.yaml ]]; then
  cat > "$install_dir/compose.yaml" <<EOF
services:
  masterdns:
    image: $image
    restart: unless-stopped
    security_opt: [no-new-privileges:true]
    environment:
      DOMAIN: \${MASTERDNS_DOMAIN:?}
    ports:
      - "\${MASTERDNS_BIND_IP:?}:53:53/udp"
      - "\${MASTERDNS_BIND_IP:?}:53:53/tcp"
    volumes:
      - ./data:/data
EOF
  chmod 0600 "$install_dir/compose.yaml"
fi

cd "$install_dir"
docker compose -p aria-masterdns config --quiet
docker compose -p aria-masterdns up -d --no-build
container=$(docker compose -p aria-masterdns ps -q masterdns)
[[ -n $container && $(docker inspect -f '{{.State.Running}}' "$container") == true ]] || die 'سرویس بالا نیامد؛ docker compose -p aria-masterdns logs --tail=80 را بررسی کن.'
key_file="$install_dir/data/encrypt_key.txt"
[[ -s $key_file ]] || die 'سرویس روشن است ولی فایل کلید هنوز ساخته نشده؛ لاگ را بررسی کن.'
chmod 0600 "$key_file"
python3 - "$domain" "$key_file" "$install_dir/data/profile-link.txt" <<'PY'
import base64,json,os,sys
domain,key_path,out=sys.argv[1:]
key=open(key_path,encoding='utf-8').read().strip()
if len(key)!=32: raise SystemExit('Unexpected MasterDNS key length')
profile={'schema':'whitedns.profile','version':1,'profile':{'name':'AWS MasterDNS','server':{'domain':domain,'encryption_key':key,'encryption_method':5}}}
link='masterdns://'+base64.urlsafe_b64encode(json.dumps(profile,separators=(',',':')).encode()).decode().rstrip('=')
fd=os.open(out,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600)
with os.fdopen(fd,'w') as f: f.write(link+'\n')
PY
chmod 0600 "$install_dir/data/profile-link.txt"

if command -v ufw >/dev/null && ufw status | grep -q '^Status: active'; then
  ufw allow 53/udp >/dev/null
  ufw allow 53/tcp >/dev/null
  say 'پورت ۵۳ در UFW فعال میزبان مجاز شد.'
elif command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port=53/udp >/dev/null
  firewall-cmd --permanent --add-port=53/tcp >/dev/null
  firewall-cmd --reload >/dev/null
  say 'پورت ۵۳ در firewalld فعال میزبان مجاز شد.'
fi

token=$(curl --noproxy '*' -fsS --connect-timeout 2 --max-time 3 -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token 2>/dev/null || true)
public_ip=''
if [[ -n $token ]]; then
  public_ip=$(curl --noproxy '*' -fsS --connect-timeout 2 --max-time 3 -H "X-aws-ec2-metadata-token: $token" http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null || true)
fi
say 'MasterDNS مستقل روشن است؛ پنل اصلی و Caddy تغییر نکردند.'
zone=${domain#*.}
say "DNS لازم: A ns.$zone -> ${public_ip:-PUBLIC_IP_سرور} (DNS only)"
say "DNS لازم: NS $domain -> ns.$zone"
say 'در AWS Security Group، ورودی UDP/53 و TCP/53 برای resolverهای عمومی باید مجاز شود.'
say "لینک خصوصی WhiteDNS: $install_dir/data/profile-link.txt"
say "برای نمایش روی خود سرور: sudo cat $install_dir/data/profile-link.txt"
say 'این لینک و فایل کلید را در چت یا گیت‌هاب منتشر نکن. بعد از DNS و AWS، روی دیتای همراه اول تست کن.'
