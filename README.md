# s-ui 一键域名证书安装器

这是对官方安装命令的封装和增强：

```bash
bash <(curl -Ls https://raw.githubusercontent.com/alireza0/s-ui/master/install.sh)
```

它会自动完成：

- 安装或更新 s-ui
- 检查域名 A/AAAA 是否解析到当前服务器
- 使用 acme.sh 申请 Let's Encrypt 证书
- 配置面板端口、路径、域名和证书
- 可选配置订阅服务使用同一域名和证书
- 设置管理员账号密码
- 备份 s-ui 数据库后再写入配置
- 为证书续期配置 `systemctl restart s-ui` reload hook

## 快速使用

在干净 VPS 上执行：

```bash
sudo -i
curl -fsSL -o install-s-ui-domain.sh https://your-script-url.example/install-s-ui-domain.sh
bash install-s-ui-domain.sh --domain panel.example.com --email admin@example.com
```

如果脚本文件已经上传到服务器：

```bash
sudo -i
bash install-s-ui-domain.sh --domain panel.example.com --email admin@example.com
```

默认结果：

- 面板：`https://你的域名/app/`
- 面板端口：`443`
- 订阅端口：`2096`
- 订阅路径：`/sub/`
- 证书目录：`/root/cert/你的域名/`

## 常用参数

```bash
bash install-s-ui-domain.sh \
  --domain panel.example.com \
  --email admin@example.com \
  --panel-port 443 \
  --panel-path /app/ \
  --sub-port 2096 \
  --sub-path /sub/ \
  --username admin \
  --password 'change-this-password'
```

安装指定 s-ui 版本：

```bash
bash install-s-ui-domain.sh --domain panel.example.com --version 1.0.0
```

跳过证书，仅配置 HTTP：

```bash
bash install-s-ui-domain.sh --domain panel.example.com --skip-cert
```

域名解析还没生效但你确认无误：

```bash
bash install-s-ui-domain.sh --domain panel.example.com --skip-dns-check
```

强制重新签发证书：

```bash
bash install-s-ui-domain.sh --domain panel.example.com --force-cert
```

## 运行前检查

1. 域名已添加 A 或 AAAA 记录，指向服务器公网 IP。
2. 服务器安全组和系统防火墙放行 `80/tcp`、面板端口、订阅端口。
3. `80/tcp` 在申请证书时可被 acme.sh 临时占用。
4. 建议使用 Debian、Ubuntu、CentOS、Rocky、AlmaLinux、Fedora、Arch、openSUSE 等常见发行版。

## 重要说明

- 脚本需要 root 权限。
- 脚本使用官方 GitHub release 包安装 s-ui，避免官方交互式安装向导阻塞自动化流程。
- 官方 `sui setting` 当前只支持端口和路径；域名及证书路径由本脚本直接写入 SQLite `settings` 表。
- 写库前会备份 `/usr/local/s-ui/db/s-ui.db`，备份文件形如 `s-ui.db.before-oneclick.20260705-120000`。
- 如果未提供 `--username` 和 `--password`，首次安装会生成随机管理员账号密码，并在安装结束时输出。

## 故障排查

查看 s-ui 状态：

```bash
systemctl status s-ui --no-pager -l
```

查看日志：

```bash
journalctl -u s-ui -e --no-pager
```

查看当前面板地址：

```bash
/usr/local/s-ui/sui uri
```

查看当前设置：

```bash
/usr/local/s-ui/sui setting -show
```

查看 acme.sh 证书：

```bash
~/.acme.sh/acme.sh --list
```
