# ==============================================================================
# CastFlow - Liquidsoap v2.2.5 廣播排程與混音核心腳本
# ==============================================================================

# 1. 系統日誌與控制介面設定
settings.log.level.set(3)
settings.log.file.set(false)
settings.log.stdout.set(true)

# 開啟 Telnet 控制介面 (供後端 Node.js API 查詢元資料、剩餘時間、控制切歌等)
settings.server.telnet.set(true)
settings.server.telnet.port.set(1234)
settings.server.telnet.bind_addr.set("0.0.0.0")

# 2. 環境變數讀取
music_dir    = environment.get(default="/music", "MUSIC_DIR")
icecast_host = environment.get(default="icecast", "ICECAST_HOST")
icecast_port = int_of_string(default=8000, environment.get(default="8000", "ICECAST_PORT"))
# ★ 變數名必須是 ICECAST_SOURCE_PASSWORD，不能是 ICECAST_PASSWORD。
# libretime/icecast 的 entrypoint 只認 ICECAST_SOURCE_PASSWORD / ICECAST_RELAY_PASSWORD /
# ICECAST_ADMIN_PASSWORD 等變數，ICECAST_PASSWORD 會被無聲丟棄（那是舊的 moul/icecast 才有的）。
# 兩邊名字不一致時 Icecast 用的是 source-password、liquidsoap 送的是另一個值 → 推流 401。
# 症狀很難查：HLS 是檔案輸出不經過 Icecast，網頁播放器照常有聲音，
# 只有 /stream（ESP32 / VLC 那條硬體路）是啞的。
icecast_pass = environment.get(default="hackme", "ICECAST_SOURCE_PASSWORD")
icecast_mount= environment.get(default="stream", "ICECAST_MOUNT")
hls_dir      = environment.get(default="/output/hls", "HLS_DIR")

# 3. 動態待播佇列 (優先播放源)
# 【單一事實來源原則 Single Source of Truth】：
# 所有業務排程 (權重輪播、整點插播、閉店前倒數、間隔插播) 皆由 SQLite 資料庫
# 與後端 Node.js AutoDJ 智慧排程器統一決策，並透過 Telnet 推送至此佇列。
dynamic_queue = request.queue(id="dynamic_queue")

# 3.1 插播佇列 (定時插播 fixed_time / hourly、手動觸發)
# 必須與 dynamic_queue 分開：dynamic_queue 平常會預先排好 3 首，插播若推到它的尾端，
# 要等前面 2~3 首播完才會輪到 (21:30 的插播實際 21:40 才出來)。
# 放在 fallback 的最前面，當前曲目一結束就優先播這裡。
priority_queue = request.queue(id="priority_queue")

# 4. 保底安全音訊源 (Safety Fallback)
# 當 Node.js 伺服器冷啟動、重啟或佇列短暫為空時自動接管，防止電台斷流空轉。
fallback_stream = playlist(id="fallback_stream", reload_mode="watch", mode="randomize", "#{music_dir}/fallback_stream")

# 混合排程：優先播放動態佇列，若隊列為空自動無縫切換至保底音源
mixed_stream = fallback(track_sensitive=true, [priority_queue, dynamic_queue, fallback_stream])

# 5. 平滑淡入淡出轉場 (crossfade with smooth envelope & anti-clipping)
faded_stream = crossfade(
  duration=3.0,
  fade_in=1.5,
  fade_out=2.5,
  mixed_stream
)

# 即時音量正規化：把各曲目拉到相近的平均音量 (target 單位為 dB)
# gain_max 限制最大放大倍率，避免過度放大造成失真；只放在 limiter 之前，由 limiter 擋峰值
normalized_stream = normalize(target=-14., gain_max=12., faded_stream)

# 透過廣播級 Limiter 限制器防止淡入淡出時雙軌疊加音量超過 0dBFS 導致數位爆音
limited_radio = limit(threshold=-1.0, attack=20.0, release=150.0, normalized_stream)

# 確保輸出安全（若暫無音樂自動補靜音，防止廣播程序崩潰）
final_radio = mksafe(limited_radio)

# 目前播出曲目的元資料 (filename / title / artist / rid ...)
# 2.4 起 request.on_air 指令已移除，改在最終輸出前記下每個曲目開頭的元資料，
# 由後端以 radio.now_playing 讀取 (格式同 request.metadata：每行 key="value")。
now_playing = ref([])
final_radio.on_metadata(fun (m) -> now_playing := m)

# 6. 自訂註冊 Telnet 指令 (提供後端管理面板查詢與調用)
server.register(namespace="radio", description="取得廣播伺服器運作狀態", "status", fun (_) -> "ALIVE")
# 跳過「目前播出中」的曲目，不論它來自哪一條佇列或保底歌單。
# (dynamic_queue.skip 只對 dynamic_queue 自己有效，播的是插播或保底曲目時會失效)
server.register(namespace="radio", description="平滑淡出切換至下一首曲目 (無爆音)", "skip", fun (_) -> begin
  mixed_stream.skip()
  "OK: Skipped current track"
end)
# 插播佇列的第一首是否已解析完成、可以立即播出。
# 立即插播 (immediate_fade) 要等它 true 才跳歌，否則跳歌當下 fallback 會先接到下一個來源。
server.register(namespace="radio", description="插播佇列是否已可播出", "priority_ready", fun (_) ->
  string_of(priority_queue.is_ready())
)
# 只輸出白名單欄位：串流元資料還含內嵌封面圖 (apic，可達數 MB 的二進位)，
# 整段回傳會拖垮 Telnet 用戶端。
now_playing_keys = ["filename", "initial_uri", "title", "artist", "album", "rid", "status", "source"]
def format_meta_line(p) =
  v = string.replace(pattern="\"", fun (_) -> "'", snd(p))
  fst(p) ^ "=\"" ^ v ^ "\""
end
server.register(namespace="radio", description="目前播出曲目的元資料 (不含封面圖)", "now_playing", fun (_) ->
  string.concat(separator="\n", list.map(format_meta_line, list.filter(fun (p) -> list.mem(fst(p), now_playing_keys), now_playing())))
)
server.register(namespace="radio", description="強制重新載入保底歌單資料夾", "reload_all", fun (_) -> begin
  fallback_stream.reload()
  "OK: Fallback stream reloaded"
end)

# 7. 雙軌輸出 (Dual Output)
# 7.1 Icecast MP3 串流 (供 ESP32 硬體或傳統廣播接收器使用)
output.icecast(
  %mp3(bitrate=256),
  id="icecast_mp3",
  host=icecast_host,
  port=icecast_port,
  password=icecast_pass,
  mount=icecast_mount,
  name="CastFlow Live Stream",
  description="Cloud-Native CastFlow MP3 Stream for Hardware and Web",
  genre="Various",
  url="https://github.com/fly530/CastFlow",
  final_radio
)

# 7.2 Web HLS 串流 (產生 m3u8 與切片，供前端現代瀏覽器播放)
output.file.hls(
  id="hls_web",
  playlist="live.m3u8",
  segment_duration=4.0,
  segments=8,
  segments_overhead=6,
  temp_dir=hls_dir,
  hls_dir,
  [("live", %ffmpeg(format="mpegts", %audio(codec="aac", b="256k")))],
  final_radio
)
