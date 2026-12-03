# LineVoIPRecorder

跨平台 **LINE VoIP 通話雙軌錄音與離線逐字稿工具**（支援 **macOS 14.2+** 與 **Windows 10/11**）。  
全程使用作業系統原生音訊擷取 API，**免安裝虛擬音效卡（不需 BlackHole / VB-Cable）**，支援將通話自動錄製為「**左聲道（我）／右聲道（對方）**」雙軌立體聲檔案，並於本機離線轉換成雙人對話逐字稿（Markdown / SRT）。

---

## 介面截圖（macOS）

| 主控制介面（通話錄音與即時音量監測） | 雙人逐字稿檢視器（左/右聲道自動區分語者） |
| :---: | :---: |
| ![Main Window](docs/screenshots/macos-main.png) | ![Transcript Sheet](docs/screenshots/macos-transcript.png) |

---

## 跨平台技術架構

```mermaid
flowchart TD
    subgraph Capture["雙軌原生音訊擷取（免虛擬音效卡）"]
        MRemote["macOS: Core Audio Process Tap<br/>(AudioHardwareCreateProcessTap)"]
        MLocal["macOS: 本地麥克風<br/>(AVAudioEngine)"]
        WRemote["Windows: WASAPI Process Loopback<br/>(ActivateAudioInterfaceAsync)"]
        WLocal["Windows: 本地麥克風<br/>(WASAPI Capture)"]
    end

    subgraph Pipeline["即時音訊處理管線（無鎖同步）"]
        Resample["48 kHz 下混與線性重取樣<br/>(相容藍牙耳機 16/24 kHz HFP)"]
        Ring["Lock-Free SPSC Ring Buffer<br/>(零記憶體配置即時寫入)"]
        Mixer["20ms 雙軌對齊與輸出<br/>L=我 / R=對方 或 柔化限幅單聲道"]
        FileOut["錄音檔輸出<br/>(.m4a AAC / .wav 16-bit PCM)"]
    end

    subgraph STT["本機離線語音轉文字與匯出"]
        Split["立體聲拆軌與靜音偵測<br/>(AudioChannelSplitter)"]
        MacSTT["macOS 26+: Apple SpeechAnalyzer<br/>+ SpeechTranscriber"]
        WinSTT["Windows: Whisper.net<br/>(whisper.cpp GGML 模型)"]
        Merge["跨語者時間軸合併<br/>(.transcript.json / .md / .srt)"]
    end

    MRemote --> Resample
    MLocal --> Resample
    WRemote --> Resample
    WLocal --> Resample
    Resample --> Ring --> Mixer --> FileOut
    FileOut --> Split
    Split --> MacSTT --> Merge
    Split --> WinSTT --> Merge
```

### 平台功能對照

| 模組 | macOS 實作（Swift / SwiftUI） | Windows 實作（C# .NET 8 / WPF） |
| :--- | :--- | :--- |
| **遠端 LINE 音訊擷取** | Core Audio Process Tap（鎖定 `jp.naver.line.mac`、`LineCall`、`LINE.AudioService`、`LINE.MediaService`） | WASAPI Process Loopback（`PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE` 鎖定 `LINE.exe` 進程樹） |
| **本地麥克風擷取** | `AVAudioEngine` | `NAudio` WASAPI Capture |
| **通話自動偵測** | 輪詢 Core Audio `isRunningInput` / `Output`（具防抖狀態機） | 輪詢 `IAudioSessionManager2` 麥克風／喇叭 Session 狀態（具防抖狀態機） |
| **即時緩衝與混音** | C11 `<stdatomic.h>` SPSC Ring Buffer (`CAudioRingBuffer`) | `Volatile` SPSC `LockFreeRingBuffer` |
| **輸出格式** | `.m4a` (AAC 128kbps) / `.wav` (16-bit PCM, 48 kHz) | `.m4a` (Media Foundation AAC) / `.wav` (16-bit PCM, 48 kHz) |
| **離線語音轉文字** | Apple 原生 `SpeechAnalyzer` + `SpeechTranscriber`（macOS 26+） | `Whisper.net`（封裝 `whisper.cpp`，自動按需下載 GGML 模型） |
| **逐字稿匯出** | `.md`（Markdown）、`.srt` 字幕、剪貼簿複製 | `.md`（Markdown）、`.srt` 字幕、剪貼簿複製 |

---

## 專案目錄結構

```text
.
├── Package.swift                 # macOS Swift Package 定義
├── Sources/
│   ├── CAudioRingBuffer/         # C11 無鎖 SPSC Ring Buffer
│   ├── VoipRecorderCore/         # macOS 核心音訊擷取、重取樣、混音、SpeechTranscriber
│   └── VoipRecorderApp/          # macOS SwiftUI 主視窗與 Menu Bar App
├── Tests/VoipRecorderCoreTests/  # macOS Swift Testing 單元測試
├── scripts/build_app.sh          # macOS .app 打包與簽章腳本
├── windows/                      # Windows (.NET 8 + WPF) 解決方案（建置於 windows-latest）
│   ├── LineVoIPRecorder.sln
│   ├── src/VoipRecorder.Core/    # 跨平台核心邏輯（Ring Buffer、重取樣、混音、逐字稿）
│   ├── src/VoipRecorder.Windows/ # WPF 介面、WASAPI Process Loopback、Whisper.net
│   └── tests/VoipRecorder.Core.Tests/
├── .github/workflows/build.yml   # GitHub Actions 雙平台 CI/CD
└── docs/screenshots/             # 介面截圖
```

---

## macOS 建置與使用

### 系統需求
- macOS 14.2 以上（Core Audio Process Taps）
- 離線語音轉文字需 macOS 26.0 以上（Apple 原生 `SpeechTranscriber`）
- Swift 6+ / Command Line Tools（無需安裝完整 Xcode 即可編譯）

### 指令

```bash
# 編譯與執行單元測試（純 Command Line Tools 環境需加上 --disable-xctest）
swift build
swift test --disable-xctest --enable-swift-testing

# 打包並簽章成 dist/LineVoIPRecorder.app
chmod +x scripts/build_app.sh
./scripts/build_app.sh

# 執行環境自我檢查（Core Audio 進程與 SpeechTranscriber 模型狀態）
./dist/LineVoIPRecorder.app/Contents/MacOS/LineVoIPRecorder --check-env

# 啟動 App
open ./dist/LineVoIPRecorder.app
```

### macOS 權限與簽章說明
首次錄音或轉錄時，macOS 會提示授權：
1. **麥克風**：`系統設定 > 隱私權與安全性 > 麥克風`
2. **系統音訊錄製**：`系統設定 > 隱私權與安全性 > 螢幕與系統音訊錄製`（僅存取系統音訊，不存取螢幕畫面）
3. **語音辨識**：`系統設定 > 隱私權與安全性 > 語音辨識`

若使用預設臨時簽章（`codesign --sign -`），每次重新打包後 macOS 可能會再次詢問權限。可在「鑰匙圈存取」建立本機自簽 Code Signing 憑證（例如命名為 `LineVoIP Dev`）以保留權限：

```bash
SIGN_IDENTITY="LineVoIP Dev" ./scripts/build_app.sh
```

---

## Windows 建置與使用

### 系統需求
- Windows 10 2004（Build 19041）或 Windows 11（支援 WASAPI Process Loopback）
- [.NET 8 SDK](https://dotnet.microsoft.com/)（僅開發編譯需要；發佈單一 `.exe` 後終端使用者免裝 .NET）

### 指令

```powershell
# 執行核心單元測試（於 macOS / Windows 皆可執行）
dotnet test windows/tests/VoipRecorder.Core.Tests/VoipRecorder.Core.Tests.csproj

# 建置與發佈單檔獨立執行檔（於 Windows 執行）
dotnet publish windows/src/VoipRecorder.Windows/VoipRecorder.Windows.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -o windows/dist/win-x64
```
