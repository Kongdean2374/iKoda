# ChaiMusic 1.0.0 — Audio Engine Pro

音效中心新增 Audio Engine Pro。新引擎預設為原音，保留原有 EQ、音量、裝置音效、AutoMix 和 Crossfade。可從原音切換至輕量、平衡、高品質或極致模式，並在同一首歌、同一播放位置比較原音與增強。新引擎完全在本機運作。設定沿用既有音效偏好與裝置 Profile，舊資料解碼後會保留既有 EQ 並以原音啟動。

本版以 PR #21 的 0.9.1 Build 21201 為基礎，保留背景播放 CPU 修正、工作階段與雲端目錄診斷。App 與 Widget 使用 1.0.0，維持相同的識別碼、App Group、權限與未簽署 IPA 流程。

## 訊號流程

AVFoundation 解碼 → 既有 `MTAudioProcessingTap` → 原始 PCM 頻帶與包絡分析 → 動態 EQ、適量低頻、瞬態、可選聲場與帶限諧波 → 已有靜態 EQ 與裝置音效 → AutoMix／Crossfade → 單曲訊號保護、音譜取樣及原本的跨播放器混音預算。

各 AVPlayerItem 的 Tap 獨立保存濾波器與量測狀態。新增處理直接寫回可播放的 Float32 PCM。單聲道保留原有聲道數，立體聲支援交錯與非交錯格式。切歌、Seek 和路由變更會重設狀態。Tap 在相容音訊到達時工作，並在暫停、卸載或純原音狀態減少工作。平台只能取得各曲 Tap 資料，因此無法量測最終混音的 true peak 或硬體輸出。

高頻細節在確有相容 AAC 來源和 PCM 訊號證據時，產生一小部分帶限諧波。預設避開高位元率 AAC，並抑制相位風險、靜音與資料不足的情況。它改變聽感，無法復原已遺失的母帶資料。訊號路徑無額外固定緩衝。濾波器仍有與頻率相關的相位反應，硬體緩衝及外部路由延遲取決於系統。

## 模式與執行限制

| 模式 | 實際處理 | 分析目標 | 取樣倍率 |
| --- | --- | --- | --- |
| 原音 | 新引擎旁路 | 停止 | 1× |
| 輕量增強 | 自適應低頻、RMS 匹配、取樣峰值保護 | 12 Hz | 1× |
| 平衡音質 | 輕量模式，加上動態 EQ、瞬態和可選聲場 | 20 Hz | 1× |
| 高品質音質 | 平衡模式，加上來源及訊號門控的帶限諧波 | 28 Hz | 1× |
| 極致音質 | 高品質模式，加上諧波路徑的前後級額外帶限濾波 | 40 Hz | 1× |

分析在取得足夠 PCM 的區塊邊界更新，所以實際頻率取決於區塊長度。AirPlay 或外部播放走旁路，其他路由依實際 Tap 格式回報支援狀態。背景、低耗電、緩衝、嚴重熱狀態可降至輕量模式，記憶體壓力或極端熱狀態會旁路。區塊處理連續三次超出其播放時間的 25% 時，下調至少 15 秒，系統資源恢復後另有滯後。診斷會區分設定與實際執行狀態。

## 32 項驗收追蹤

「已驗證」以 Core 或模擬器測試為準。所有硬體相關的音質及資源影響仍按實際路由驗收。

| 項目 | 狀態與驗證位置 |
| --- | --- |
| 01 音源格式 | 已驗證。保留 `StreamResolver` 原始相容音軌策略，診斷分開呈現來源、解碼、Tap 與輸出格式。 |
| 02 原生核心 | 已驗證。`AudioEnhancement.swift` 由播放與客觀測試共用。 |
| 03 實際輸出 | 已驗證。`playbackTapWritesToTheActualAudioBufferAndResetsCleanly` 比較 Tap 前後的 PCM。`PlayerLocalPlaybackTests` 透過 AVFoundation 播放 WAV 並讀取同一個 Tap 的診斷。 |
| 04 即時安全 | 部分。增強採固定大小狀態及非阻塞快照，EQ 設計由 prepare 或專用工作佇列完成。仍需實機分配與 CPU 紀錄。 |
| 05 原音與乾濕 | 已驗證。`bypassAndZeroAreExactForDecodedPCMAndDifferentBlocks` 驗證全新或完成轉場的旁路樣本。 |
| 06 自適應分析 | 部分。採濾波頻帶、頻寬證據、動態、相關性與 AAC 資訊。未建立完整頻譜或噪聲底估計。 |
| 07 諧波細節 | 部分。帶限殘差受 AAC 資訊、頻帶和相關性限制。AAC 音源測試與實機盲聽分別驗收。 |
| 08 動態 EQ | 部分。已驗證整體模式與取樣峰值。內容驅動的低頻、中頻與中高頻處理共用雙聲道增益。 |
| 09 低頻 | 已驗證。動態低頻與既有 Bass Boost 共用增益預算。 |
| 10 瞬態 | 部分。已驗證合成脈衝與掃頻輸出的取樣峰值。快慢包絡和取樣峰值限制；待專用鼓聲、穩態與實機聽感覆核。 |
| 11 聲道與相位 | 已驗證。`planarAndInterleavedKeepTheSameChannelOrderAndPhase` 比較聲道順序及反相訊號。 |
| 12 聲場 | 已驗證。原音寬度為預設，側訊號高通及有界增益。 |
| 13 耳機校正 | 既有裝置 Profile 與手動 EQ 可用。本版未附無法驗證的 Barracuda 校正曲線或匯入格式。 |
| 14 增益安全 | 部分。已驗證局部峰值及有限增益。每 Tap 取樣峰值、有限增益、既有靜態 EQ 裕量及雙播放器預算；最終混音及 true peak 無法量測。 |
| 15 五種模式 | 已驗證。各模式模組和速率如上表。 |
| 16 RMS A/B | 已驗證。`stereoAACRoundTripUsesRealDecodedSamples` 比較 PCM RMS，播放測試核對 A/B 保持 occurrence 與 AVPlayerItem。 |
| 17 Profile | 已驗證。`oldProfilesKeepTheirEQAndNewProfilesRoundTripWithTheEngine` 以及音效中心操作與重啟測試。 |
| 18 路由與格式 | 部分。相容 Tap 通過後才顯示實際處理，iPhone、藍牙及 USB DAC 仍需驗收。 |
| 19 過渡與同步 | 部分。新引擎共用原媒體時鐘並先於 EQ 與過渡，須完成既有 AutoMix／Crossfade 及實際路由回歸。 |
| 20 生命週期 | 部分。已驗證 Tap 重設、切換 A/B 不換播放項目及模擬器背景播放。每 Tap 獨立，Seek、路由和音訊中斷有重設世代，背景採輕量或旁路。 |
| 21 降級 | 已驗證。`threeSlowBlocksLowerTheBudgetAndPreserveBoundedStatistics` 注入耗時，背景測試檢查持續輸出。真實熱狀態待實機。 |
| 22 音效中心與診斷 | 已驗證。`testAudioEnginePersistsModeAndCopiesDiagnostics` 實際操作選單、A/B、滑桿、複製、關閉與重啟。 |
| 23 既有功能 | 待完整 CI。特別檢查 526 首智慧隨機接近輪尾時的背景播放與歌詞觀察次數。 |
| 24 過取樣 | 部分。採原取樣率的帶限備援。未取得 2× 或 4× 所需的乾濕延遲、混疊及實機效能證據。 |
| 25 頻域修復 | 部分。未提供 STFT 修復，因尚未驗證可重現的正向音質結果及時間對齊。 |
| 26 模式對應 | 已驗證。診斷顯示活動模組與降級原因，分析速率取自實際處理。 |
| 27 音質預設 | 部分。已驗證預設可保存與回到原音，個別預設的實機聽感待驗。六套偏好可調整並回到原音。 |
| 28 模型界線 | 完成。音訊處理完全本機，維持原生 DSP 與 GPL-3.0 架構，保留原授權。 |
| 29 客觀音訊測試 | 已驗證 Core 所列案例。Float PCM、聲道與峰值、兩種 AAC 位元率、旁路、自然高頻不足及真實 Tap 整合。 |
| 30 效能與長播 | 部分。`elapsedCallbackBudgetForEveryMode` 測量各模式的核心 DSP 區塊。背景測試用 48 kHz 測試音，讓系統設定持續在前景 615 秒。iPhone 長時間耗電、藍牙與熱量仍待實機。 |
| 31 UI 及完整回歸 | 待 CI。沿用小、大尺寸與橫向 UI、Core、iOS Release、Catalyst 工作。 |
| 32 IPA 與文件 | 已驗證 1.0.0 iOS Release 封裝流程。正式指定的 IPA、對應 Git 提交及驗證結果以 PR #22 為準。 |

## 測試證據

- 0.9.1 的 Core、iOS、Catalyst、小尺寸、大尺寸及橫向 UI 已完成。此輪回歸使用當前 1.0.0 的基礎提交。 [0.9.1 完整 CI](https://github.com/Kongdean2374/iKoda/actions/runs/47453930941)
- 1.0.0 的 iPhone 17e 專項通過音效設定、A/B、診斷複製、重設與重啟，也通過 526 首智慧隨機近輪尾的 615 秒背景測試。測試在背景期間持續確認程序存活，回到 App 時驗證同一個程序、同一首歌、音訊時鐘前進至少 600 秒，新增 Tap 處理逾 1,000 個區塊。 [背景測試及畫面](https://github.com/Kongdean2374/iKoda/actions/runs/47457908114/artifacts/15906847892)
- Core 以 48 kHz 立體聲合成音訊產生 64 和 192 kbps 目標位元率的 AAC 檔案。讀回解碼樣本後，增強與解碼 PCM 的 RMS 差分別為 +0.020 dB 和 +0.022 dB。這是對照音量與取樣峰值的量測，聽感及硬體輸出待實機。 [AAC 測試日誌](https://github.com/Kongdean2374/iKoda/actions/runs/47457908114/artifacts/15906651442)
- 含 PCM 寫回與資源降級測試的 Core 共記錄 961 項，18 項外部服務測試略過，無失敗。44.1／48 kHz、0.4 FS 的 3,020 Hz 測試音，在相容條件下分別量到約 0.01109／0.01105 FS 的二次諧波。[Core 及 iOS Release 日誌](https://github.com/Kongdean2374/iKoda/actions/runs/47481697051/artifacts/15916827711)
- Core Debug CI 的單一區塊為 256 幀、48 kHz 立體聲，約 5.33 ms。各模式量測 1,875 個區塊。原音、輕量、平衡、高品質、極致的 P99 直方圖上界為 4、1,024、1,024、4,096、1,024 µs。共享 Runner 的高品質模式出現 47 個區塊超過 25% 時間預算，實際 Tap 另有連續超時保護。本組結果包含主機排程影響，且量測範圍為增強 DSP，無法用來推算 iPhone 峰值、溫度或耗電。 [量測日誌](https://github.com/Kongdean2374/iKoda/actions/runs/47481697051/artifacts/15916827711)
- 逐提交的 Core、iOS、Catalyst 與模擬器結果，以及最後指定 IPA 的版本、建置編號及 SHA-256，記錄於同一個 stacked PR。 [PR #22](https://github.com/Kongdean2374/iKoda/pull/22)

## iPhone 17 Pro 驗收

1. 保持同一首歌及裝置音量，進入音效中心，以平衡或高品質模式播放，待 RMS 匹配準備完成後切換原音與增強。分別聽低頻、人聲邊緣、齒音及左右聲道平衡，在同一位置檢查音譜和歌詞。
2. 依序在喇叭、藍牙耳機、USB DAC 及 AirPlay 查看音效診斷的來源、Tap、輸出格式和實際模式。AirPlay 應維持播放並顯示旁路原因。
3. 開啟模式後切到其他 App 或鎖屏，連播至少 10–15 分鐘。切回時核對音樂未中斷或重啟、播放時間持續前進、佇列與輪次不變。可在系統已處於低耗電或高熱狀態時查看降級狀態，無需刻意加熱裝置。
4. 在 AutoMix、Crossfade、切歌與 Seek 前後重複比較，觀察是否有爆音、失衡或停頓。需要比對時可複製音效診斷，內容不包含串流網址或帳號憑證。

ChaiMusic 採 GPL-3.0。既有授權、著作權及第三方標示隨原始碼和 App 保留。
