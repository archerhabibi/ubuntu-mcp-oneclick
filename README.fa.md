<div dir="rtl">

<p align="center"><img src="docs/banner.svg" alt="Ubuntu MCP OneClick" width="100%"></p>

<p align="center"><a href="README.md">English</a> | <b>فارسی</b></p>

# Ubuntu MCP OneClick

یک سرور MCP **فقط‌خواندنی** و محافظت‌شده با توکن، تا دستیار هوش مصنوعی بتواند وضعیت سرور Ubuntu (پردازنده، حافظه، دیسک، سرویس‌ها و لاگ وب) را ببیند، بدون اینکه چیزی را تغییر دهد.

## نصب

<div dir="ltr">

```bash
curl -fsSL https://raw.githubusercontent.com/archerhabibi/ubuntu-mcp-oneclick/main/install.sh \
  | sudo bash -s -- --native --domain mcp.example.com --email you@example.com
```

</div>

پیش‌نیاز: رکورد DNS دامنه به سرور اشاره کند و پورت‌های ۸۰ و ۴۴۳ باز باشند. اگر پروکسی یا Cloudflare Tunnel دارید، `--no-nginx` را اضافه کنید.

| گزینه | کاربرد |
|---|---|
| `--native` | اجرا با systemd؛ دسترسی به journal و سرویس‌ها |
| `--docker` | اجرا در کانتینر ایزوله |
| `--port` | پورت محلی؛ اگر ۸۰۰۰ اشغال باشد پورت آزاد بعدی انتخاب می‌شود |
| `--no-tls` | فقط Nginx روی پورت ۸۰ |
| `--no-nginx` | بدون دست‌زدن به Nginx |

## اتصال کلاینت

- آدرس: `https://YOUR_DOMAIN/mcp`
- هدر: `Authorization: Bearer <token>`

بعضی کلاینت‌های وب فقط OAuth را می‌پذیرند؛ این پروژه OAuth ندارد.

## نگهداری

<div dir="ltr">

```bash
cd /opt/ubuntu-mcp-oneclick
sudo bash install.sh --status
sudo bash install.sh --update
sudo bash install.sh --rotate-token
sudo bash install.sh --show-token
sudo bash install.sh --uninstall
```

</div>

## امنیت

هیچ ابزاری برای اجرای فرمان، نوشتن فایل یا کنترل سرویس وجود ندارد. توکن فقط در فایلی با دسترسی root نگه‌داری می‌شود. متن لاگ‌ها ورودی نامطمئن است و ممکن است اطلاعات حساس داشته باشد. فهرست کامل ابزارها در [README انگلیسی](README.md) است.

مجوز: [MIT](LICENSE)

</div>
