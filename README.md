# OwnLiveCard —— 卡密门（方案 B）

给 `OwnLive_v8_base.dylib` 套一层你自己的卡密校验，**不改插件本体**。

## 目录

```
ownlive-card/
├── Tweak.xm                       卡密门源码（已验证关键字/偏移）
├── Makefile
├── control
├── issue.py                       发卡脚本
├── server/
│   ├── server.js                  卡密服务器（Express + SQLite）
│   ├── package.json
│   ├── priv.jwk                   签名私钥（只放服务器！）
│   └── pub_b64.txt                公钥（已内置进 Tweak.xm）
└── .github/workflows/build.yml    自动编译
```

## 三步上线

### 1. 改一行配置

打开 `Tweak.xm`，把第 16 行改成你的服务器：

```objc
static NSString *const kAPI = @"https://your-domain.com";
```

（公钥 `kPubB64` 已经填好，不用动；换密钥才需要重跑 `gen_keys.py`。）

### 2. 让 GitHub 编译

1. github.com 新建仓库（Private 也行）
2. `Add file → Upload files`，把 `ownlive-card` 里的**所有文件**（含 `.github` 文件夹）拖进去
3. 提交后点 `Actions` → 左侧 `Build` → 右侧 `Run workflow`
4. 等 3~5 分钟，进运行记录 → 底部 `Artifacts` → 下载 `OwnLiveCard.zip`
5. 解压得到 `OwnLiveCard.dylib`

### 3. 部署服务端

```bash
cd server
npm install
node server.js          # 默认 8443，建议前面挂 nginx + HTTPS
```

证书用 Let's Encrypt，**必须 HTTPS**（iOS ATS）。

## 发卡

```bash
python issue.py day   10     # 10 张 1 天体验
python issue.py week  20     # 20 张 7 天
python issue.py month 50     # 50 张 30 天
python issue.py perm  5      # 5 张永久
```

卡密格式：

| 类型 | 示例 | 时长 |
|---|---|---|
| 体验 | `OL-D-7K2Q-F3A1` | 1 天（一机一张） |
| 周卡 | `OL-W-...` | 7 天 |
| 月卡 | `OL-M-...` | 30 天 |
| 长期 | `OL-P-...` | 永久 |

## 注入

TrollFools 里**同时**注入两个 dylib，顺序无所谓：

1. `OwnLive_v8_base.dylib`（插件本体，**不要用 v7**）
2. `OwnLiveCard.dylib`（卡密门）

重启 App，第一次点悬浮球会弹卡密框。

## 行为

| 场景 | 结果 |
|---|---|
| 未激活 / 到期 | `RuntimeOK` 返回 0，弹卡密框，面板打不开 |
| 激活成功 | 缓存 license + 签名，30 秒校验一次（本地） |
| 断网 | 体验卡宽限 2h / 周卡 1d / 月卡 3d / 长期 7d |
| 服务器挂了 | 同上，宽限期内照常使用 |
| 换卡 | 覆盖式：新卡从激活时刻重新计时 |
| 体验卡 | 同一设备只能领一张 |

## 安全说明

- 客户端**只有公钥**，改包也签不出有效 license；
- 私钥 `server/priv.jwk` 绝不能进仓库、不能进客户端；
- 想换密钥：删掉 `priv.jwk`，重跑 `gen_keys.py`，把新 `pub_b64.txt` 填进 `kPubB64`，重新编译。

## 已知限制

- 底板必须是 `OwnLive_v8_base.dylib`（未打授权补丁）：`v7` 里 `_OLActivateRuntimeOK` 已被改成 8 字节，inline hook 会踩到相邻函数。\n- `0x318A8` 是**当前版本**的偏移，插件换版本需要重新定位（符号 `_OLActivateRuntimeOK` 还在的话可以改用 `dlsym`）。
- 如果 hook 失败（版本不匹配），代码会退化成“不拦截”，不会把用户锁死。

