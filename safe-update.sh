#!/usr/bin/env bash
# Update the existing VPS Compose checkout. Never create a new installation.
set -euo pipefail
umask 077

project=ariaatashin
repo=https://github.com/ariaashnaider-arch/aria4.223.git
die() { printf 'خطا: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

[[ ${EUID} == 0 ]] || die 'این دستور باید با sudo روی خود سرور اجرا شود.'
[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || die 'فقط Linux x86_64 پشتیبانی می‌شود.'
for c in docker git curl tar flock df du awk python3; do command -v "$c" >/dev/null || die "ابزار $c نصب نیست."; done
docker compose version >/dev/null || die 'افزونهٔ Docker Compose نصب نیست.'
docker info >/dev/null || die 'Docker در دسترس نیست.'
exec 9>/var/lock/ariaatashin-safe-update.lock
flock -n 9 || die 'آپدیت دیگری در حال اجراست.'

running_ids=$(docker ps --format '{{.ID}}') || die 'فهرست کانتینرهای روشن از Docker دریافت نشد.'
panels=()
while IFS= read -r id; do
  [[ -n "$id" ]] || continue
  compose_labels=$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.project" }}:{{ index .Config.Labels "com.docker.compose.service" }}' "$id") || die "برچسب کانتینر $id خوانده نشد."
  [[ "$compose_labels" == "$project:panel" ]] && panels+=("$id")
done <<< "$running_ids"
[[ ${#panels[@]} == 1 ]] || die "به‌جای یک پنل روشن از پروژهٔ $project، ${#panels[@]} مورد پیدا شد؛ برای حفظ داده آپدیت متوقف شد."
panel_id=${panels[0]}
install_dir=$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.project.working_dir" }}' "$panel_id")
config_files=$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.project.config_files" }}' "$panel_id")
[[ -d "$install_dir/.git" && -f "$install_dir/.env" && -f "$install_dir/compose.vps.yaml" ]] || die 'پوشه، .env یا فایل Compose نصب موجود پیدا نشد.'
[[ $config_files == *compose.vps.yaml* ]] || die 'این نصب با compose.vps.yaml اجرا نشده؛ فایل‌های Compose آن را دستی بررسی کن.'
origin=$(git -C "$install_dir" remote get-url origin)
case "$origin" in
  "$repo"|https://github.com/ariaashnaider-arch/aria4.223|git@github.com:ariaashnaider-arch/aria4.223.git) ;;
  *) die "مخزن نصب موجود شناخته‌شده نیست: $origin" ;;
esac
[[ $(git -C "$install_dir" branch --show-current) == main ]] || die 'پوشهٔ سرور روی شاخهٔ main نیست.'
git -C "$install_dir" diff --quiet && git -C "$install_dir" diff --cached --quiet || die 'تغییر محلی ثبت‌نشده وجود دارد؛ برای جلوگیری از بازنویسی، متوقف شد.'
data_mount=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Type}}:{{.Name}}{{end}}{{end}}' "$panel_id")
[[ $data_mount == volume:* ]] || die 'پوشهٔ دادهٔ /data یک Docker volume نیست؛ آپدیت خودکار امن نیست.'
data_volume=${data_mount#volume:}
[[ -n $data_volume ]] || die 'نام Volume داده پیدا نشد.'

cd "$install_dir"
old_commit=$(git rev-parse HEAD)
say 'دریافت نسخهٔ شاخهٔ اصلی…'
git fetch origin main
new_commit=$(git rev-parse FETCH_HEAD)
[[ $old_commit != "$new_commit" ]] || { say 'نسخهٔ شاخهٔ اصلی همین حالا نصب است؛ هیچ سرویسی ری‌استارت نشد.'; exit 0; }
git merge-base --is-ancestor "$old_commit" "$new_commit" || die 'تاریخچهٔ سرور با main یکسان نیست؛ برای جلوگیری از بازنویسی متوقف شد.'

mapfile -t changed < <(git diff --name-only "$old_commit" "$new_commit")
need_panel=0
need_caddy=0
caddyfile_changed=0
for file in "${changed[@]}"; do
  case "$file" in
    compose.vps.yaml|compose.yaml|Dockerfile|go.mod|go.sum|*.go|web/*|internal/*|cmd/*|scripts/*|relays/*) need_panel=1 ;;
  esac
  case "$file" in Caddyfile) need_caddy=1; caddyfile_changed=1 ;; compose.vps.yaml) need_caddy=1 ;; esac
done

if (( !need_panel && !need_caddy )); then
  git merge --ff-only "$new_commit"
  say 'فقط فایل‌های راهنما/اسکریپت تغییر کرده‌اند؛ پنل و اتصال‌ها ری‌استارت نشدند.'
  exit 0
fi

# Reserve room for the backup and new build. Never fill the live disk.
if (( need_panel )); then reserve_kib=3145728; else reserve_kib=262144; fi
free_kib=$(df -Pk "$(docker info -f '{{.DockerRootDir}}')" | awk 'NR==2 {print $4}')
[[ $free_kib =~ ^[0-9]+$ && $free_kib -ge $reserve_kib ]] || die 'فضای آزاد Docker برای آپدیت کافی نیست. ابتدا دیسک را افزایش بده؛ پنل فعلی دست‌نخورده است.'

mountpoint=$(docker volume inspect -f '{{.Mountpoint}}' "$data_volume")
[[ -d "$mountpoint" ]] || die 'مسیر Volume داده پیدا نشد.'
backup_root=/var/backups/ariaatashin
mkdir -p "$backup_root"
backup_kib=$(du -sk "$mountpoint" | awk '{print $1}')
backup_free_kib=$(df -Pk "$backup_root" | awk 'NR==2 {print $4}')
[[ $backup_kib =~ ^[0-9]+$ && $backup_free_kib =~ ^[0-9]+$ && $backup_free_kib -ge $((backup_kib + reserve_kib)) ]] || die 'فضای کافی برای بکاپ و آپدیت وجود ندارد؛ پنل فعلی دست‌نخورده است.'

backup_dir=$(mktemp -d "$backup_root/update-XXXXXXXX")
chmod 0700 "$backup_dir"
cp -p .env "$backup_dir/env"
# The live archive is a safety copy; the running volume stays authoritative.
tar -C "$mountpoint" -czf "$backup_dir/data.tar.gz" . || die 'بکاپ داده کامل نشد؛ پنل فعلی تغییر نکرده است.'
tar -tzf "$backup_dir/data.tar.gz" >/dev/null || die 'بکاپ داده خواندنی نیست؛ پنل فعلی تغییر نکرده است.'
say "بکاپ خصوصی در $backup_dir ذخیره شد."
free_after_backup=$(df -Pk "$(docker info -f '{{.DockerRootDir}}')" | awk 'NR==2 {print $4}')
[[ $free_after_backup =~ ^[0-9]+$ && $free_after_backup -ge $reserve_kib ]] || die 'بعد از بکاپ فضای کافی برای ساخت نسخهٔ جدید نماند؛ پنل فعلی دست‌نخورده است.'

say 'به‌روزرسانی فایل‌های پروژه…'
git merge --ff-only "$new_commit"
if ! docker compose -p "$project" -f compose.vps.yaml config --quiet ||
   ! docker compose -p "$project" -f compose.vps.yaml config --volumes | grep -qx atia-data; then
  git reset --hard "$old_commit"
  die 'پیکربندی یا Volume داده در نسخهٔ جدید معتبر نیست؛ پنل قبلی روشن ماند.'
fi
new_data_volume=$(docker compose -p "$project" -f compose.vps.yaml config --format json | python3 -c '
import json,sys
try:
    c=json.load(sys.stdin)
    source=next(v["source"] for v in c["services"]["panel"]["volumes"] if v["target"]=="/data" and v["type"]=="volume")
    print(c["volumes"][source]["name"])
except (KeyError, StopIteration, TypeError):
    sys.exit(1)
') || { git reset --hard "$old_commit"; die 'نتوانستم Volume دادهٔ نسخهٔ جدید را تأیید کنم.'; }
[[ $new_data_volume == "$data_volume" ]] || {
  git reset --hard "$old_commit"
  die 'نسخهٔ جدید به Volume دیگری اشاره می‌کند؛ برای جلوگیری از گم‌شدن کاربران آپدیت متوقف شد.'
}

if (( need_panel )); then
  old_image=$(docker inspect -f '{{.Image}}' "$panel_id")
  rollback_tag="ariaatashin-rollback:${old_commit:0:12}"
  docker image tag "$old_image" "$rollback_tag"
  say 'ساخت نسخهٔ جدید در حالی که پنل فعلی روشن است…'
  if ! docker compose -p "$project" -f compose.vps.yaml build panel; then
    git reset --hard "$old_commit"
    die 'ساخت نسخهٔ جدید شکست خورد؛ پنل فعلی همچنان اجراست.'
  fi
  say 'جایگزینی پنل؛ اتصال‌های جاری ممکن است موقتاً قطع و دوباره وصل شوند…'
  if ! docker compose -p "$project" -f compose.vps.yaml up -d --no-deps --no-build panel; then
    git reset --hard "$old_commit"
    docker image tag "$rollback_tag" "${project}-panel:latest"
    docker compose -p "$project" -f compose.vps.yaml up -d --no-deps --no-build --force-recreate panel || true
    die "جایگزینی انجام نشد. بکاپ در $backup_dir است؛ وضعیت پنل را بررسی کن."
  fi
  ready=0
  for _ in {1..60}; do
    if curl -fsS --max-time 2 http://127.0.0.1:8080/health | grep -q '"ready":true'; then ready=1; break; fi
    sleep 2
  done
  if (( !ready )); then
    say 'نسخهٔ جدید آماده نشد؛ تلاش برای بازگرداندن تصویر قبلی…' >&2
    git reset --hard "$old_commit"
    docker image tag "$rollback_tag" "${project}-panel:latest"
    docker compose -p "$project" -f compose.vps.yaml up -d --no-deps --no-build --force-recreate panel || true
    die "سلامت پنل تأیید نشد. بکاپ در $backup_dir است؛ وضعیت و لاگ‌ها را بررسی کن."
  fi
fi
if (( need_caddy )); then
  docker compose -p "$project" -f compose.vps.yaml up -d --no-deps caddy
  if (( caddyfile_changed )); then
    docker compose -p "$project" -f compose.vps.yaml exec -T caddy caddy reload --config /etc/caddy/Caddyfile
  fi
fi
say "آپدیت انجام شد. داده‌ها در Volume $data_volume باقی ماندند؛ بکاپ: $backup_dir"
