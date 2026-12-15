# CastFlow 📻

[English](README.md) | **繁體中文**

> **CastFlow** 是一個現代化、雲原生（Cloud-Native）、且具備雙前端 Web 介面的自動化廣播電台與排程串流平台。  
> 專為獨立音樂人、電台站長、開發者與自架愛好者（Homelab）打造，支援硬體播放器（ESP32 / VLC）與現代瀏覽器（Web HLS）雙軌音訊串流輸出，具備直覺的視覺化排程、打亂、整點插播與廣播級智慧淡入淡出（Crossfade）。

---

## 系統架構 (Architecture)

```mermaid
flowchart TD
    subgraph Storage [持久化儲存與共享記憶體]
        MusicVol[("/music (曲庫檔案與 A~G 歌單)")]
        DataVol[("/data (radio.db 資料庫與系統紀錄)")]
        HLSTmpfs[("記憶體磁碟 (tmpfs / emptyDir)\n(/output/hls 即時切片)")]
    end

    subgraph StreamingCore [廣播與串流核心]
        LS["Liquidsoap v2.2.5\n(混音、平滑轉場、雙軌推流)"]
        Icecast["Icecast 2.4 (Alpine)\n(MP3 廣播串流分發)"]
    end

    subgraph Backend [後端排程與控制層]
        Server["CastFlow Server (Node.js 26)\n(AutoDJ 排程決策、REST API & WebSocket)"]
        SQLite[("內嵌 SQLite (WAL 模式)\n/data/radio.db")]
    end

    subgraph GatewayLayer [統一存取閘道]
        Gateway["CastFlow Gateway (Nginx)\n(單一入口 Port: 80)"]
    end

    subgraph Clients [終端應用與聽眾]
        Listener["聽眾播放器 (React + HLS.js)\nhttp://localhost/"]
        Admin["管理者後台 (React + Tailwind + JWT)\nhttp://localhost/admin/"]
        Hardware["ESP32 / 硬體播放器 / VLC\nhttp://localhost/stream"]
    end

    MusicVol --> LS
    LS -->|MP3 推流| Icecast
    LS -->|極速記憶體寫入| HLSTmpfs
    HLSTmpfs -->|"零代理直接讀取 /hls/"| Gateway

    Server <-->|"Telnet 控制 (Port: 1234)"| LS
    Server <-->|JSON 統計| Icecast
    Server -->|曲庫管理與上傳| MusicVol
    Server <-->|"排程 / 歷史 / 鑑權持久化"| SQLite
    DataVol --> SQLite

    Gateway <-->|"反向代理 /api/ & /ws"| Server
    Gateway -->|"反向代理 /stream"| Icecast
    Gateway -->|"提供前端靜態 SPA /"| Listener
    Gateway -->|"提供管理後台 SPA /admin/"| Admin
    Icecast -->|原生串流| Hardware
```

---

## 核心特色

* ☁️ **雲原生微服務與彈性部署**：
  * **Docker Compose**：單機一鍵秒級啟動，適合個人自架或邊緣伺服器。
  * **Komodo + Traefik**：由 GHCR 預建映像以拉取式部署，搭配 Traefik 反向代理（見下方說明）。
* 📻 **雙軌串流輸出**：
  * **Icecast MP3 串流 (`/stream`)**：支援 ESP32 / Arduino 等物聯網硬體播放器、傳統播放器（VLC、foobar2000）。
  * **Web HLS 串流 (`/hls`)**：採用 HLS.js，為現代 Web 瀏覽器提供低延遲且穩定的切片播放。
* ⚡ **WebSocket 毫秒級即時同步 (`/ws`)**：曲目切換、當前播放進度、在線聽眾數毫秒級主動推送至前台與管理面板，無須瀏覽器高頻輪詢。
* 🗄️ **輕量內嵌 SQLite 資料庫**：免除外部資料庫龐大負擔，在 `/data/radio.db` 啟用 WAL 模式，自動記錄曲目歷史（Play History）、自訂排程規則與管理員鑑權資訊（與音樂目錄分離，確保備份還原不混淆）。
* 🔐 **安全防護與權限隔離**：
  * 首次開機於容器啟動日誌中自動產生安全隨機管理密碼（格式如 `cf_xxxxxx`）。
  * 公開聽眾端點（串流、即時狀態、播放歷史、專輯封面）免登入即可存取。
  * 管理操作（切歌、歌單重載、MP3 上傳、排程配置、全站備份還原）全面受 JWT 簽名防護。
* 🎛️ **強大靈活的 AutoDJ 排程引擎**：
  * 支援全天連續輪播（可設定時段或全天、權重比例輪播）。
  * 支援整點/定分固定插播（例如每小時 00 分或 30 分插播專屬歌單，跨午夜時段支援）。
  * 支援平滑淡入淡出（Crossfade）與動態佇列（Dynamic Queue）優先插播。
* 🖥️ **精美現代化雙 Web 介面**：
  * **聽眾播放器**：黑膠唱片旋轉擬真動畫、即時專輯封面、即將播放佇列、鍵盤快捷鍵操控（空白鍵暫停、F 全螢幕）。
  * **管理控制台**：直覺歌單拖曳上傳、即時音訊監聽切換、視覺化排程增刪改查、即時日誌與全站資料備份/還原。

---

## 排程規則配置 (Scheduling Rules)

系統預設將曲目分為 A ~ G 歌單資料夾，並可於管理後台自由建立自訂排程：

| 歌單目錄 | 預設角色任務 | 排程邏輯說明 |
| :--- | :--- | :--- |
| **`/music/A`** | 日常主力歌單 | 日常時段佔 **75% 權重**，與 B 歌單 3:1 比例輪替 |
| **`/music/B`** | 日常插播歌單 | 日常時段佔 **25% 權重**，每 3 首 A 插播 1 首 B |
| **`/music/C`** | 整點專屬插播 | 每小時初等待當前曲目播完（`wait_track_end`）插播 1 首 C |
| **`/music/D`** | 21:30 定時插播 | 21:30 漸弱切換播放單曲 |
| **`/music/E`** | 21:40 定時插播 | 21:40 漸弱切換播放單曲 |
| **`/music/F`** | 21:50 定時插播 | 21:50 漸弱切換播放單曲 |
| **`/music/G`** | 夜間時段輪播 | 22:00 ~ 23:00 與 A 歌單以 **1:1 權重輪替** |

* 通用規則：歌單曲目預設以隨機打亂（Shuffle）模式載入，切歌時皆經過平滑淡入淡出轉場保護。
* 每條排程都可設定生效開始與結束日期（包含起訖日）；兩者留空時永久生效，也可只填其中一端。日期依 `server` 容器的本地時區判斷，並與星期、時段等條件同時套用。已排入待播佇列的歌曲會繼續播完。

---

## 本地快速啟動 (Docker Compose)

### 1. 複製專案
```bash
git clone https://github.com/fly530/CastFlow.git
cd CastFlow
```

### 2. 建立 .env（★ 必要，缺少時 compose 會直接拒絕啟動）

金鑰現場生成，不必手動想密碼：

```bash
cat > .env <<EOF
JWT_SECRET=$(openssl rand -hex 32)
ICECAST_SOURCE_PASSWORD=$(openssl rand -hex 16)
ICECAST_ADMIN_PASSWORD=$(openssl rand -hex 16)
EOF
```

> 不要直接 `cp .env.example .env` 就上 —— 那裡面是佔位字串，伺服器會辨識出
> 來並拒絕啟動。範本的用途是說明有哪些變數，不是拿來直接用的。
>
> `JWT_SECRET` 是管理員憑證的簽章金鑰，用可預測的值等於沒有驗證。
> `ICECAST_SOURCE_PASSWORD` 同時是 Liquidsoap 推流用的密碼，兩邊共用同一把。

### 3. 啟動所有微服務
```bash
docker compose up -d
```

### 4. 獲取初次管理員隨機密碼
在伺服器首次開機時，系統會自動在 SQLite 建立安全管理員密碼：
```bash
docker logs castflow-server | grep -E "Password|admin"
```

### 5. 服務訪問端點 (統一由 Gateway Port 80 守門)
* **聽眾播放器 (Web Player)**：[http://localhost](http://localhost) (標準 Port 80)
* **管理控制台 (Admin Console)**：[http://localhost/admin/](http://localhost/admin/)
* **後端 API / WebSocket 伺服器**：`http://localhost/api` / `ws://localhost/ws` (內部容器轉發，外界免開 3001)
* **Icecast MP3 直播串流**：`http://localhost/stream` (ESP32 / VLC / 傳統硬體播放)
* **Web HLS 切片串流**：`http://localhost/hls/live.m3u8`

---

## Komodo + Traefik 部署（拉取式）

映像由 GitHub Actions 建好推到 GHCR（`castflow-server` / `castflow-gateway`），主機只負責拉取。
請使用 [`compose.komodo.yaml`](./compose.komodo.yaml)（不發布 port、加入外部網路 `proxy-net` 給 Traefik、資料放主機目錄 `CASTFLOW_DATA_DIR`，需先建好並 `chown -R 1000:1000`）。

1. 以本 repo 建立 Komodo Stack，**File Paths** 填 `compose.komodo.yaml`。
2. Stack 的 **Environment** 填 `JWT_SECRET`、`ICECAST_SOURCE_PASSWORD`、`ICECAST_ADMIN_PASSWORD`、`CASTFLOW_HOST`、`CASTFLOW_DATA_DIR`（範本見 `.env.example`）。
   選填 `TRUST_PROXY`：伺服器相信哪些代理的 `X-Forwarded-For`（登入限流與日誌靠它取得聽眾 IP）。
   留空 = 只信任私有網段，gateway 與 Traefik 都涵蓋在內；前面還有一層公網代理（例如 Cloudflare）時，填它的網段或跳數，例如 `2`。
3. GHCR 套件若是私有，Stack 的 Image Registry 設 `ghcr.io`（PAT 只需 `read:packages`）。
4. 開 **Poll for Updates** + **Auto Update**。
5. 要回滾：在 Stack 的 Environment 加 `CASTFLOW_SERVER_TAG=sha-<短碼>`（gateway 用 `CASTFLOW_GATEWAY_TAG`）再按 Deploy；
   固定期間 Auto Update 不會更新它，刪掉那行再 Deploy 就回到 `latest`。GHCR 只保留最近 20 份映像（`ghcr-cleanup.yml` 每週清一次）。

---

## 排程的執行依賴

排程判斷全部在後端 Node.js 的 AutoDJ 排程器（每 5 秒一次），透過 Telnet 推送至
Liquidsoap：一般輪播進 `dynamic_queue`（預排約 3 首），整點／定時插播進 `priority_queue`，
當前曲目一結束就優先播出。`radio.liq` 本身只負責播放佇列與轉場，不含任何時段邏輯。
更新 `radio.liq` 後要重啟 liquidsoap 容器（`docker compose restart liquidsoap`），
在那之前插播會退回排在 `dynamic_queue` 尾端。
這確保後台改排程立即生效、不需重載 Liquidsoap。

代價是 **`server` 容器停止時排程會失效**：廣播不會中斷（`dynamic_queue` 為空時自動
fallback 到 `/music/fallback_stream` 資料夾隨機播放；這個資料夾不屬於任何歌單，請放 20–30 首歌，
否則會靜音），但會安靜地退化成只播這個資料夾，沒有任何外顯錯誤。
建議將 `server` 的 `/health` 納入監控告警。

---

## 後端 REST API 與 WebSocket 摘要

| Method / Protocol | Endpoint | 鑑權要求 | 說明 |
| :--- | :--- | :--- | :--- |
| `WS` | `/ws` | 公開 | 即時廣播狀態主動推播（曲目變更、進度、聽眾更新） |
| `GET` | `/health` | 公開 | 伺服器健康狀態與 Telnet 連線狀態 |
| `GET` | `/api/status` | 公開 | 整合性廣播狀態（當前曲目、進度、聽眾數、歌單統計） |
| `GET` | `/api/history` | 公開 | 查詢最近播放曲目歷史紀錄 (SQLite) |
| `GET` | `/api/current/cover`| 公開 | 取得當前播放曲目的專輯封面圖片 |
| `POST`| `/api/auth/login` | 公開 | 管理員帳號密碼登入並取得 JWT Token（同一 IP 15 分鐘內最多 10 次，超過回 `429`） |
| `GET` | `/api/auth/me` | JWT 驗證 | 取得當前登入管理員身分資訊 |
| `POST`| `/api/auth/change-password` | JWT 驗證 | 修改當前管理員密碼；回傳新 token，之前簽發的 token 全部失效 |
| `POST`| `/api/control/skip` | JWT 驗證 | 遠端觸發跳至下一首 |
| `POST`| `/api/control/reload` | JWT 驗證 | 強制熱重載所有歌單資料夾 |
| `POST`| `/api/control/telnet` | JWT 驗證 | 發送原生 Liquidsoap Telnet 指令 |
| `GET` | `/api/playlists` | 公開 | 獲取歌單摘要與曲目計數 |
| `GET` | `/api/playlists/:id/tracks` | 公開 | 取得指定歌單曲目與 ID3 Metadata |
| `POST`| `/api/playlists/:id/upload` | JWT 驗證 | 上傳 MP3 檔案/ZIP/資料夾至指定歌單 |
| `DELETE`| `/api/playlists/:id/tracks/:filename` | JWT 驗證 | 刪除指定歌單中的曲目 |
| `GET` | `/api/schedules` | 公開 | 獲取當前所有智慧排程規則清單 |
| `POST`| `/api/schedules` | JWT 驗證 | 新增智慧排程規則（連續輪播/整點定分插播） |
| `PUT` | `/api/schedules/:id` | JWT 驗證 | 更新指定排程規則 |
| `DELETE`| `/api/schedules/:id` | JWT 驗證 | 刪除指定排程規則 |
| `POST`| `/api/schedules/:id/trigger` | JWT 驗證 | 立即播出該規則的歌單（走插播佇列） |
| `GET` | `/api/backups` | JWT 驗證 | 列出備份檔 |
| `POST`| `/api/backups` | JWT 驗證 | 建立歌單與排程設定備份檔 (JSON) |
| `POST`| `/api/backups/full-zip` | JWT 驗證 | 建立全站備份檔 (ZIP，含所有 MP3 與設定檔) |
| `POST`| `/api/backups/:filename/download-link` | JWT 驗證 | 取得短效下載網址（2 分鐘內有效、只限該檔案），讓瀏覽器直接下載 |
| `GET` | `/api/backups/:filename/download` | JWT 驗證，或 download-link 給的 `?token=` | 下載備份檔 |
| `POST`| `/api/backups/:filename/restore` | JWT 驗證 | 從已存的備份還原（JSON，或 ZIP 內附的設定檔） |
| `POST`| `/api/backups/restore-data` | JWT 驗證 | 上傳 JSON 備份內容還原（上限 20 MB） |
| `POST`| `/api/logs/playback` | 公開 | 聽眾端回報播放診斷（只送 WARN/ERROR，每 IP 每分鐘 30 筆；`playback.log` 超過 5 MB 輪替） |
| `GET` / `DELETE` | `/api/logs/playback` | JWT 驗證 | 查詢／清空播放診斷日誌（含聽眾 IP） |

---

## 開源協議、技術鳴謝與免責宣告 (License & Disclaimers)

* **授權協議**：本專案自研程式碼均依據 [MIT License](LICENSE) 授權開源。
* **第三方開源軟體宣告**：上游開源組件（Liquidsoap、Icecast、Nginx、React、HLS.js、SQLite 等）之完整清單與容器架構隔離說明請參閱 [ACKNOWLEDGEMENTS.zh-TW.md](ACKNOWLEDGEMENTS.zh-TW.md)。
* **法律與版權免責**：關於音訊內容合法性、公開播送版權許可證與軟體無擔保責任條款，請詳閱 [DISCLAIMER.zh-TW.md](DISCLAIMER.zh-TW.md)。
