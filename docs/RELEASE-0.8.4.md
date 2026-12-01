# Koda 0.8.4 · Lyrics Reliability & Immersive Refinement

0.8.4 延續 PR #19 的 0.8.3 播放完整性。低信心歌詞保留在待確認版本。晚到的反證會顯示警告，手動選擇會保留。以新查詢詞找到的資料仍要與正在播放的歌曲核對。翻譯沿用 Apple 原生裝置翻譯與已保存的手動資料。

純文字歌詞有獨立閱讀區。所有原文使用一致字級，中央三列較清楚，長句仍可換行。滑動、吸附和閱讀焦點與播放時間分開。隱藏沉浸式控制列會釋出主要區域，可保留 2pt 被動進度線。音譜模式支援歌詞在上、音譜背景及全畫面，舊有自訂配置保留。

低頻分析保留三個 FFT 視窗。診斷分開顯示帶有 bin 證據、插值和低於解析度的頻段。20–80Hz 的顯示補償採平坦設定，減少顯示映射本身增加的斜率。分離的實測低頻峰值供比對。「不再聯繫」截圖的實際成因仍需要相同錄音與裝置上的 PCM 診斷。

首頁與設定共用雲端播放清單診斷。同步失敗時保留最後完整目錄，按帳號保存最近 20 次嘗試以及最近成功、部分載入和失敗摘要。分享內容只含分類、計數、時間、HTTP 狀態、元件類型及分頁有效性。服務指定的限流適用於自動與手動重新整理。真實帳號的既有警告需以新版診斷再確認。

## 規格與驗收依據

以下列出程式位置及驗收範圍。測試執行結果、交付版號與單一 IPA 以本版 PR 的驗收紀錄為準。

| 編號 | 程式位置與驗收依據 |
| --- | --- |
| L01 | `LyricsCandidate`、`LyricsVersionsView` 各自顯示身分、正文與同步證據。 |
| L02 | `LyricsQuery`、`LyricsMatch` 保留錄音限定詞及 MV 時長風險。 |
| L03 | `LyricsCandidateAssessment` 保留混合語言比對及 Unicode 區段。 |
| L04 | `LyricsVersionSelection` 排除明確衝突，對照推薦及時間測試。 |
| L05 | `LyricsCandidateEvaluator` 保留順序、覆蓋、否定、伴唱與重複段落測試。 |
| L06 | `LyricsCandidateEvaluator` 區分上游鏡像及多個 anchor 分歧。 |
| L07 | `EvaluationIdentity` 加入 metadata 與匹配證據，評估名額按來源分層。 |
| L08 | `LyricTimingQuality` 保留合法逐字、逐行能力與無效時間檢查。 |
| L09 | `LyricsVersionSelection` 先核對內容及錄音，再比較同步品質。 |
| L10 | `LyricsPanel` 與來源頁區分無歌詞及候選待確認。 |
| L11 | `LyricsVersions` 使用暫定、穩定與手動狀態，測試晚到分歧及手選保護。 |
| L12 | `LyricsVersionStore` 保留帳號及版本身分、手選、偏移與譯文。 |
| S01 | `LyricsClient` 以既有來源格式及離線 HTTP fixtures 驗證解析。服務現況須另查。 |
| S02 | `LyricsClient` 使用四工並行、來源預算、整體期限及 HTTP 請求時限。 |
| S03 | `LyricsSourceResult` 記錄排隊、部分成功、DNS、HTTP 與期限。 |
| S04 | `LyricsRequestGate` 共用同一請求及來源冷卻。 |
| S05 | `LyricsClient` 共用正式 metadata，有限備用查詢。 |
| S06 | `LyricsVersionStore` 保護成功候選、真實負快取及既有純音標記。 |
| S07 | `LyricsVersionsView` 顯示目前、可信、待確認與可展開的來源區。 |
| S08 | `LyricsVersionsView` 可複製候選、時間、來源狀態及請求證據。 |
| S09 | `LyricsTranslationCoordinator` 延用候選對應與既有 Apple 翻譯。需真機驗證語言包及外部可用性。 |
| T01 | `ImmersivePlainLyrics` 供四種沉浸樣式使用。 |
| T02 | 純文字自有原生捲動，與同步歌詞手動捲動偏好分離。 |
| T03 | `ImmersiveLyricDisplay` 移除純文字等亮度的固定顯示。 |
| T04 | `ImmersiveProfile` 預設 5 個邏輯列。 |
| T05 | 中央列 100%，相鄰列的設定目標為 85%。 |
| T06 | 外側列依捲動距離淡化。 |
| T07 | 全部原文維持同字級，長句換行，譯文可用各自偏好。 |
| T08 | `visualEffect` 依歌詞可見區中心調整透明度，排除捲動內容邊界間距造成的偏移。 |
| T09 | 系統捲動目標行為吸附至最接近中央的列。 |
| T10 | 原生邊界回彈可設定，納入 Reduce Motion。 |
| T11 | `ScrollView` 保留系統慣性與長內容瀏覽。 |
| T12 | 使用原生捲動與既有 120 FPS 音譜架構。最高實機更新率仍待量測。 |
| T13 | 沉浸設定新增純文字閱讀子頁。 |
| T14 | 純文字閱讀禁止 Seek。Simulator 用 1、2、5、20、100 列及單擊、雙擊、長按驗證計數。 |
| T15 | 播放歌曲與候選變動重設定位，其他顯示更新沿用閱讀列。 |
| T16 | 既有鎖定遮罩接管觸控，正常閱讀手勢獨立。 |
| V01 | `AudioVisualizationOverhaulTests` 使用合成訊號量測，未取得原回報歌曲的裝置 PCM。 |
| V02 | `Spectrum` 明示有 bin 證據、插值及低於解析度的頻段。 |
| V03 | 保留不同 FFT 視窗及頻帶交界，回歸含掃頻及瞬態。 |
| V04 | `energyHeight` 低頻平坦補償，保留 dB 動態映射與時間係數。 |
| V05 | `AudioVisualizationDisplay` 保留 32–256 密度和自動計算。 |
| V06 | `ImmersiveSpectrumView` 提高預設色彩對比，加入高度漸層和高對比。 |
| V07 | 六種音譜沿用實際 PCM 管線並有 Simulator 回歸。 |
| V08 | 保留 CADisplayLink、緩衝區及降級，裝置 120Hz 與耗電待量測。 |
| V09 | 視覺化診斷增加最強實測低頻與低於解析度的頻段計數。 |
| U01 | `ImmersiveListeningView` 隱藏控制列時釋出高度，有幾何驗收。 |
| U02 | 沿用安全區、方向管理及橫向回歸。 |
| U03 | 音譜新增三種清楚布局及舊自訂配置。 |
| U04 | 純文字預留獨立空間，非背景音譜與歌詞分列。 |
| U05 | 既有歌曲資訊字級與背景可用，音譜顏色增加層次。 |
| U06 | 既有 44pt 按鈕與觸控鎖定有回歸。 |
| U07 | `ImmersiveSettingsView` 使用情境頁與各樣式持久化。 |
| U08 | 遵守純音標記，待確認候選有獨立狀態。 |
| P0-55 | `HomeView` 使用同一上層 Sheet 路由，UI 測試點擊診斷並確認畫面。 |
| P0-56 | `SettingsView`、首頁標頭沿用同一診斷資料。 |
| P0-57 | `CloudPlaylistJournal` 原子寫入有界帳號歷史，首分頁錯誤也記錄。 |
| P0-58 | 核對 Sheet 掛載、失敗資料清除、已知分頁與冷卻。真實帳號問題待驗。 |
| P0-59 | `AccountPages` 辨識 reload 分頁、已知系統控制。未知元件維持部分結果。 |
| P0-60 | 目錄診斷與同步使用現有帳號鎖與資料路徑，保留播放工作階段的完整回歸。 |
| P0-61 | `KodaComponentSmokeTests` 實際點擊首頁、重新整理、複製、關閉及設定入口。 |
| P0-62 | `CloudCatalogIntegritySheet` 顯示分頁、可重試時間、歷史與進度，並可複製。 |

## 測試證據與實機限制

- KodaCore 測試涵蓋已知分頁格式、第一頁與後續分頁失敗、診斷持久化及帳號隔離。播放回歸涵蓋 529、600、1000 首測試歌單的三輪排列、快照備份與恢復，以及 AutoMix／Crossfade 輪次交界。測試紀錄可由本版 PR 查閱。 [PR #20](https://github.com/Kongdean2374/iKoda/pull/20)
- 在合成訊號中，48 kHz 的低頻 8192 點 FFT 將 60 Hz 峰值定位在 58.6 Hz，44.1 kHz 則是 59.2 Hz。固定原始振幅的 20、40、60、80 Hz 經新版視覺映射後得到一致柱高。此驗證適用於映射本身，實際錄音仍會呈現由 PCM 決定的頻率差異。
- 測試報告及畫面附件會區分模擬器操作、合成 PCM 和實機驗收。使用者帳號的 YouTube Music 回應、原回報歌曲的 PCM、Apple 裝置翻譯語言包、外部音訊路由、實體 ProMotion 幀率和長時間耗電均需要相應裝置或實際服務資料。
