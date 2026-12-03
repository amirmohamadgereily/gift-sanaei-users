<div dir="rtl">

# هدیه به کاربران 3xui

با این ابزار می‌توانی به همه کاربران مجاز یک پنل [Sanaei 3x-ui](https://github.com/MHSanaei/3x-ui) نسخه v3 **روز** و/یا **حجم ترافیک (GiB)** هدیه بدهی، آن هم یک‌جا و با کمترین ریسک. ابزار فقط از API رسمی پنل (`POST /panel/api/clients/bulkAdjust`) استفاده می‌کند و دیتابیس را دستی ویرایش نمی‌کند.

## امکانات

- اضافه کردن روز، حجم، یا هر دو. مقدارهای نامحدود (`expiryTime = 0` و `totalGB = 0`) هرگز به مقدار محدود تبدیل نمی‌شوند.
- **Dry run**: پیش‌نمایش بدون بکاپ و بدون هیچ تغییری.
- پشتیبانی از پنل‌های **SQLite** و **PostgreSQL** (از روی پردازش در حال اجرای `x-ui` تشخیص داده می‌شود).
- قبل از هر تغییر یک بکاپ تأییدشده از دیتابیس گرفته می‌شود و برای ادامه باید عبارت تأیید (`GIFT-<days>-<gib>`) را تایپ کنی.
- بعد از اعمال، تک‌تک کاربران تغییرکرده دوباره از API خوانده و بررسی می‌شوند.
- یک فایل pending بعد از crash یا timeout جلوی هدیه دادن تکراری و ناخواسته را می‌گیرد؛ هدیه دوم فقط با `--force` ممکن است.
- اگر پنل یک build پشتیبانی‌شده نباشد (schema یا API نخواند)، اسکریپت قبل از هر تغییر متوقف می‌شود.
- نصب، آپدیت و حذف با یک دستور.

## پیش‌نیازها

- لینوکس با systemd و اجرا با کاربر **root**.
- پنل 3x-ui نسخه **v3.x** که API آن مسیرهای `/panel/api/clients/bulkAdjust` و `/panel/api/openapi.json` را دارد (اسکریپت این را چک می‌کند و در غیر این صورت با پیام «No changes made» متوقف می‌شود).
- یک **API token با دسترسی ادمین** (پنل ← Settings ← Security ← API Token). متن توکن فقط یک‌بار، هنگام ساخت، نمایش داده می‌شود.
- ابزارهای `curl`، `jq`، `python3`، `flock` و `sha256sum`. برای پنل PostgreSQL همچنین `psql`، `pg_dump` و `pg_restore` (با `apt install postgresql-client`).

## نصب

با کاربر root:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/YOUR_GITHUB_USERNAME/gift-sanaei-users/main/install.sh)
```

با کاربر عادی که sudo دارد:

```bash
curl -fsSL https://raw.githubusercontent.com/YOUR_GITHUB_USERNAME/gift-sanaei-users/main/install.sh | sudo bash
```

این دستور، فرمان `/usr/local/bin/gift-sanaei-users` را نصب می‌کند. قبل از اجرای هر اسکریپتی با دسترسی root، فایل `install.sh` را بخوان.

- **آپدیت:** همین دستور نصب را دوباره اجرا کن، یا بعد از آدرس اسکریپت کلمه `update` را اضافه کن.
- **نصب یک نسخه مشخص:** `GIFT_REF=v1.0.0 bash <(curl -fsSL .../install.sh)`
- **استفاده از mirror:** `GIFT_BASE_URL=https://your-mirror/path bash <(curl -fsSL .../install.sh)` (mirror باید فایل `gift_expiration.sh` را در همان مسیر سرو کند).

## استفاده

```bash
sudo gift-sanaei-users                     # منوی تعاملی (پیش‌نمایش / اعمال)
sudo gift-sanaei-users 7 --dry-run         # پیش‌نمایش: افزودن ۷ روز
sudo gift-sanaei-users 7                   # افزودن ۷ روز (تأیید می‌خواهد)
sudo gift-sanaei-users --gb 5 --dry-run    # پیش‌نمایش: افزودن ۵ گیگ به حجم‌های محدود
sudo gift-sanaei-users --days 10 --gb 5    # افزودن هر دو
sudo gift-sanaei-users 30 --force          # هدیه دوم، عمداً، بعد از یک هدیه موفق
```

| گزینه | معنی |
| --- | --- |
| `DAYS` / `--days N` | تعداد روز (۱ تا ۳۶۵۰). اگر `--gb` داده نشود پیش‌فرض ۱۰ است. |
| `--gb N` | تعداد GiB برای حجم‌های محدود (۱ تا ۱۰۰۰۰۰). |
| `--dry-run` | فقط پیش‌نمایش؛ بدون بکاپ و بدون تغییر. |
| `--menu` | منوی تعاملی. |
| `--force` | اجازه هدیه جدید بعد از یک هدیه موفق قبلی. روی عملیات نیمه‌تمام (pending) اثری ندارد. |
| `--uninstall` | حذف دستور نصب‌شده (state، log و بکاپ‌ها می‌مانند). |
| `--purge` | همراه `--uninstall`: state و log را هم پاک می‌کند (با تأیید تایپی؛ بکاپ‌ها تأیید جداگانه می‌خواهند). |
| `-h`, `--help` | راهنما. |

همیشه اول `--dry-run` بزن.

### اتصال به پنل

اسکریپت این‌ها را می‌پرسد:

1. **آدرس پنل** شامل web base path و بدون `/panel/api`، مثلاً `https://panel.example.com:2053/yourBasePath`. هر آدرس `http://` یا `https://` قبول است؛ اگر scheme ننویسی، `https://` فرض می‌شود.
2. **API token ادمین.** توکن هنگام تایپ دیده می‌شود، پس مطمئن شو کسی صفحه را نمی‌بیند.

نکته‌ها:

- آدرس `http://` به یک سرور غیرمحلی، توکن را بدون رمزنگاری می‌فرستد. اسکریپت هشدار می‌دهد ولی ادامه می‌دهد.
- برای پنل با گواهی self-signed اسکریپت را با `GIFT_INSECURE_TLS=1 gift-sanaei-users ...` اجرا کن.
- API token دسترسی کامل ادمین دارد. وقتی کارت تمام شد آن را از پنل حذف کن.

## مدل ایمنی

1. build پنل، schema دیتابیس و API (`openapi.json`، `bulkAdjust` و `clients/list`) بررسی می‌شوند. هر ناسازگاری قبل از تغییر، اجرا را متوقف می‌کند.
2. تعداد کاربران کاندید از API باید با تعداد آن‌ها در دیتابیس برابر باشد.
3. بکاپ ساخته و تأیید می‌شود (`pg_dump` با فرمت custom، یا `backup()` در SQLite همراه با `integrity_check`) و SHA-256 آن در log ثبت می‌شود.
4. قبل از ارسال درخواست bulk، فایل `pending.txt` نوشته می‌شود و فقط بعد از تأیید همه کاربران پاک می‌شود.
5. اگر بعد از ارسال درخواست خطایی رخ دهد، فایل pending می‌ماند. قبل از اجرای دوباره پنل و بکاپ را بررسی کن.

## حذف

```bash
sudo gift-sanaei-users --uninstall           # فقط حذف دستور
sudo gift-sanaei-users --uninstall --purge   # state و log را هم پاک می‌کند (تأیید می‌خواهد)
```

یا با installer: `bash <(curl -fsSL .../install.sh) uninstall`.
بکاپ‌های دیتابیس در `/var/backups/x-ui-gifts` می‌مانند، مگر اینکه هنگام purge عبارت `DELETE-BACKUPS` را تایپ کنی.

## فایل‌ها

| مسیر | کاربرد |
| --- | --- |
| `/usr/local/bin/gift-sanaei-users` | دستور نصب‌شده. |
| `/var/lib/gift-expiration/` | فایل‌های `last-success.txt` و `pending.txt`. |
| `/var/backups/x-ui-gifts/` | بکاپ‌های دیتابیس که قبل از هر هدیه گرفته می‌شوند. |
| `/var/log/gift-expiration.log` | لاگ اجرا (فقط root). |

## عیب‌یابی

- **`Unexpected PostgreSQL schema`**: پنل یک build نسخه v3 با جدول‌های `clients`، `client_inbounds` و `client_traffics` نیست. نسخه پشتیبانی‌شده را استفاده کن.
- **`Panel API refused the request ... HTTP 404`**: معمولاً توکن اشتباه یا باطل‌شده است، یا web base path درست نیست. یک توکن جدید بساز و base path را از آدرس پنل کپی کن.
- **`does not serve /panel/api/openapi.json`**: پنل برای این اسکریپت قدیمی است.
- **دانلود هنگام نصب شکست می‌خورد**: repo باید Public باشد و سرور باید به `raw.githubusercontent.com` دسترسی داشته باشد (اگر مسدود است از `GIFT_BASE_URL` با یک mirror استفاده کن).

## سلب مسئولیت

این ابزار اشتراک کاربران را به‌صورت گروهی تغییر می‌دهد. اول با `--dry-run` تست کن، بکاپ‌ها را نگه دار و با مسئولیت خودت استفاده کن.

</div>
