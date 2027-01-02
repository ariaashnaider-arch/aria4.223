# MasterDNS مستقل کنار پنل فعلی

این روش یک سرویس DNS tunnel جدا در Docker Compose با نام پروژهٔ `aria-masterdns` می‌سازد. روی EC2 فعلی، پورت ۵۳ را فقط به IPv4 محلی همان ماشین وصل می‌کند. فایل‌ها زیر `/opt/aria-masterdns` هستند و هیچ دستور `down`، `prune`، توقف سرویس DNS میزبان یا دستکاری کانتینرهای `ariaatashin` اجرا نمی‌شود.

## پیش‌نیازها

- Ubuntu/Linux amd64، دسترسی SSH و `sudo`، Docker و Docker Compose، `python3`، `ip` و `curl`.
- فضای آزاد Docker دست‌کم ۵۱۲ مگابایت؛ برنامه در صورت اشغال پورت ۵۳ روی IP انتخابی متوقف می‌شود.
- یک زیردامنهٔ اختصاصی برای تونل؛ نمونهٔ این نصب `v.ariaatashin.ir` است. رکوردهای فعلی پنل را تغییر ندهید.
- IP عمومی پایدار ترجیحاً Elastic IP؛ IP عمومی عادی EC2 ممکن است پس از stop/start عوض شود.

## نصب روی خود سرور

پس از این‌که در Termux با کلید وارد Ubuntu شدید و اعلان `ubuntu@...:~$` را دیدید:

```bash
curl -fLSs https://raw.githubusercontent.com/ariaashnaider-arch/aria4.223/main/install-masterdns-standalone.sh -o /tmp/install-masterdns-standalone.sh
sudo bash /tmp/install-masterdns-standalone.sh
```

برای دامنهٔ دیگری: `sudo bash /tmp/install-masterdns-standalone.sh --domain v.example.com`. برای انتخاب IP محلی: `--bind-ip 172.31.x.x`. نصب مجدد با همان مقادیر کلید موجود را حفظ می‌کند. اجرا روی تلفن به‌جای سرور عمداً رد می‌شود.

اسکریپت تصویر رسمی `ghcr.io/masterking32/masterdnsvpn:v2026.11.18.210322-7198b45` را دریافت می‌کند، نمونهٔ تنظیمات درون تصویر را برای `SOCKS5` و `AES-256-GCM` با روش ۵ تنظیم می‌کند، کلید را در `/opt/aria-masterdns/data` نگه می‌دارد و لینک خصوصی WhiteDNS را در `profile-link.txt` می‌سازد. لینک را در GitHub یا گروه عمومی نگذارید؛ هر کسی آن را داشته باشد می‌تواند از سرویس شما استفاده کند.

## DNS و AWS (باید در حساب‌های مربوط تنظیم شوند)

در مدیریت DNS دامنهٔ `ariaatashin.ir` این دو رکورد را بسازید:

| نوع | Name | Value | توضیح |
| --- | --- | --- | --- |
| A | `ns` | IPv4 عمومی فعلی EC2 | DNS only؛ اگر Cloudflare است Proxy خاموش باشد |
| NS | `v` | `ns.ariaatashin.ir` | تفویض زیردامنهٔ تونل |

`v` را به‌عنوان رکورد A یا CNAME تعریف نکنید. اگر دامنه یا زیردامنهٔ دیگری را در نصب انتخاب کردید، Name و Value را به همان نسبت تغییر دهید. بعضی ارائه‌دهنده‌های DNS مدیریت NS زیردامنه را در پنل پشتیبانی نمی‌کنند؛ در آن حالت باید DNS دامنه در ارائه‌دهنده‌ای باشد که تفویض را پشتیبانی کند.

در کنسول AWS به `EC2 → Instances → Aria82 → Security → Security groups → Edit inbound rules` بروید و برای Security Group همین ماشین، دو ورودی `Custom UDP`, port `53` و `Custom TCP`, port `53` اضافه کنید. مبدأ باید resolverهایی را پوشش دهد که WhiteDNS واقعاً به آن‌ها درخواست می‌فرستد؛ برای فهرست عمومی پراکنده معمولاً `0.0.0.0/0` لازم است. این کار یک سرویس اینترنتی عمومی روی ۵۳ باز می‌کند؛ کلید را خصوصی نگه دارید و مصرف/هزینهٔ EC2 را زیر نظر بگیرید. این اسکریپت بدون دسترسی AWS به‌جای شما Security Group را تغییر نمی‌دهد.

## اتصال با WhiteDNS اندروید

نسخهٔ رسمی را از [انتشارهای WhiteDNS Android](https://github.com/WhiteDNS/WhiteDNS-Android/releases) دریافت کنید. روی سرور، بعد از نصب موفق:

```bash
sudo cat /opt/aria-masterdns/data/profile-link.txt
```

لینک `masterdns://...` را خصوصی به گوشی خود منتقل کنید؛ در `Profiles` برنامه Import کنید و پروفایل تازه را انتخاب کنید. Encryption باید روش `5 / AES-256-GCM` باشد. ابتدا `Proxy Mode` و سپس در صورت نیاز `Full VPN` را امتحان کنید. با resolverهای پیش‌فرض شروع کنید؛ اگر مسیر کار نکرد، تنظیم Parallel و Network Tuning را آزمایش کنید و هر بار Logs را بررسی کنید.

## بررسی و رفع اشکال

```bash
cd /opt/aria-masterdns
sudo docker compose -p aria-masterdns ps
sudo docker compose -p aria-masterdns logs --tail=80
```

بعد از انتشار رکوردها، با `dig NS v.ariaatashin.ir` و `dig A ns.ariaatashin.ir` تفویض را بررسی کنید. اگر در WhiteDNS هیچ resolver معتبری پیدا نشد، ابتدا NS/A، IP عمومی، قانون‌های ۵۳ و تطابق کلید/Encryption را بررسی کنید. تعداد کم resolver فعال به‌تنهایی اثبات مسدود شدن دامنه نیست. نشان `Verified` برای یک پروفایل موجود، کارکرد این سرور تازه را ثابت نمی‌کند؛ با دیتای همراه اول و پروفایل تازه، باز شدن چند سایت را جداگانه تست کنید. هنگام قطع کامل مسیر DNS برون‌مرزی، DNS tunnel هم الزاماً کار نخواهد کرد.

برای توقف فقط همین سرویس: `cd /opt/aria-masterdns && sudo docker compose -p aria-masterdns stop`. برای ادامه: همان دستور با `start`؛ پنل اصلی جدا می‌ماند.
