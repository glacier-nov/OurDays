# ourdays.cn 部署记录

官网静态站(`docs/site/` 下的 `index.html` / `privacy.html` / `support.html`)的线上部署与 HTTPS 配置说明。

## 线上环境

| 项 | 值 |
|---|---|
| 服务器 | `111.231.31.145`(腾讯云,大陆节点;SSH 别名 `tencent`) |
| 系统 | OpenCloudOS 9.6 |
| Web 服务 | 系统包 nginx 1.26.3(`/usr/sbin/nginx`,配置 `/etc/nginx/nginx.conf`) |
| 网站根目录 | `/usr/share/nginx/html`(注:**不是**宝塔的 `/www/wwwroot`;宝塔虽装但未接管 nginx) |
| 域名解析 | DNSPod(腾讯云);`@` 与 `www` 均 A 记录 → `111.231.31.145` |
| ICP 备案 | 沪ICP备2026030016号-2(网站备案,状态正常) |

## HTTPS / 证书

| 项 | 值 |
|---|---|
| 证书来源 | Let's Encrypt,由服务器上的 certbot 2.8.0(系统包)签发,2026-12-25 起**自动续期** |
| 覆盖域名 (SAN) | `ourdays.cn`, `www.ourdays.cn` |
| 证书位置 | `/etc/letsencrypt/live/ourdays.cn/fullchain.pem`、`privkey.pem`(certbot 管理,不要手动覆盖) |
| 续期任务 | `certbot-renew.timer`,每天检查两次,到期前 30 天换新 |
| 续期后重载 | `/etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh`(先 `nginx -t`,通过才 reload) |
| 域名验证 | HTTP-01,验证目录 `/var/www/acme`,由 `/etc/nginx/acme-challenge.inc` 提供 |
| nginx 站点配置 | `/etc/nginx/conf.d/ourdays.conf`(本目录 `ourdays.conf` 为其副本) |
| 改动前的配置备份 | 服务器 `/root/nginx-conf-backup-20261225/`、`/etc/nginx/nginx.conf.bak-2026-07-15-1357` |

同一台服务器上的 `siliconhiker.com` 用同一套机制,证书各一张,互不影响。

## 更新网站内容

```bash
# 在本机 docs/site/ 下改好 html 后:
scp docs/site/index.html docs/site/privacy.html docs/site/support.html \
    tencent:/usr/share/nginx/html/
scp docs/site/assets/*.webp docs/site/assets/*.jpg \
    tencent:/usr/share/nginx/html/assets/
# 静态文件无需 reload，nginx 直接读新文件

# 或者只开一条 SSH 连接把整站打包传过去（避免下面的 SSH 限流）：
COPYFILE_DISABLE=1 tar czf - -C docs/site index.html privacy.html support.html assets \
  | ssh tencent 'tar xzf - -C /usr/share/nginx/html'
# COPYFILE_DISABLE=1 让 macOS 的 tar 不夹带 ._xxx AppleDouble 文件（2026-10-22 第一次传时漏了，服务器上多了 9 个 163 B 的 ._ 文件，无害）
# 2026-10-22 起截图为 assets/*.webp（dayview / comments / pairing / profile）；旧 PNG 已删除
```

> ⚠️ **SSH 限流**:短时间频繁 ssh/scp(尤其大文件)会触发服务器 SSH 防爆破,报
> `Connection closed by ... port 22`。规避:连接间隔 ≥100s、每轮单连接;传大图优先
> 「让服务器自己 `curl` 从公网源拉取」而非本机 scp 推。

## 证书续期(自动,平时不用管)

查看状态:

```bash
ssh tencent 'certbot certificates; systemctl list-timers certbot-renew.timer --no-pager'
```

演练一次续期(走 Let's Encrypt 测试环境,不动线上证书):

```bash
ssh tencent 'certbot renew --dry-run'
```

证书剩不到 20 天还没换新,说明续期出了问题,先看日志:

```bash
ssh tencent 'journalctl -u certbot-renew --no-pager | tail -50'
```

> Let's Encrypt 不发到期邮件。siliconhikerWeb 的 `publish.sh` 每次发布都会检查这张证书,剩不到 20 天会打 `⚠`。

**不要**再把腾讯云下载的证书传到 `/etc/nginx/ssl/ourdays.cn/`:nginx 已经不读那里了。
那里留着的旧 TrustAsia 证书 2027-03-15 到期,只在到期前作备用。

在新服务器上重建时,除了 `ourdays.conf` 还需要:

1. `dnf install certbot`,建目录 `/var/www/acme`。
2. `/etc/nginx/acme-challenge.inc`(被 `ourdays.conf` 的 80 端口 server 引用):
   ```nginx
   location ^~ /.well-known/acme-challenge/ {
       root /var/www/acme;
       default_type text/plain;
       try_files $uri =404;
   }
   ```
3. 证书签下来之前 443 那段会让 `nginx -t` 失败,先只放 80 端口的 server,签完再加:
   ```bash
   certbot certonly --webroot -w /var/www/acme --cert-name ourdays.cn \
     -d ourdays.cn -d www.ourdays.cn --key-type ecdsa
   ```
4. 重载脚本 `/etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh`(`chmod 755`):
   ```sh
   #!/bin/sh
   nginx -t -q && systemctl reload nginx
   ```
5. `systemctl enable --now certbot-renew.timer`(装好后默认没启用)。
