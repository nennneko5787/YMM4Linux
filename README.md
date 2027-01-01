# YMM4 on Linux（Wine 互換ランタイム）

ゆっくりMovieMaker4（YMM4）本体には手を入れず、Linux 上で GUI 表示・プレビュー・FFmpeg 出力まで動かすための環境です。

Docker は使いません。Wine は [`giang17/wine`](https://github.com/giang17/wine) の Direct2D/DirectComposition 対応フォーク（Wine 11.0 ベース、リリース `build-11.0-1428-g72a2955fc3`）を展開し、YMM4 が必要とする Direct2D 機能だけを追加した `d2d1.dll` などを使います。

このリポジトリには **YMM4 本体や Wine ランタイムのバイナリは含めていません**（非公式プロジェクトです）。初回セットアップ時に公式配布物をダウンロードし、生成物は `.gitignore` で除外しています。

## すぐに動かす

```bash
git clone https://github.com/nennneko5787/YMM4Linux.git
cd YMM4Linux
./setup
./ymm4
```

`./setup` が次を自動で行います（`./ymm4` を直接実行しても、足りないものがあれば同じセットアップが走ります）:

1. `giang17/wine` のプリビルド Wine ランタイムをダウンロード・展開（`runtime/wine-d2d1/`）
2. パッチ済み `d2d1.dll` / `dwrite.dll` / `wined3d.dll` / `win32u.dll` を配置
   - `dist/ymm4linux-wine-overlay.tar.xz`、GitHub Releases の最新アセット、または `YMM4_PATCHED_WINE_ARCHIVE` があればそれを使用
   - 無ければ固定リリースのソースから自動ビルド（初回のみ数分、`~/.cache/ymm4linux/` にキャッシュ）
3. 公式 YMM4 Lite ZIP（`https://files.manjubox.net/YukkuriMovieMaker_v4_Lite.zip`）を展開（`YMM4-official/`）
4. FFmpeg 出力プラグインの初期設定を `user/setting/` に作成（アプリ本体は無改造）
5. Wine prefix（`prefix/`）を作成し、WPF ハードウェア描画設定・フォント置換・Linux FFmpeg ブリッジを構成

初回はダウンロードと展開で数百 MB〜数 GB の空き容量を使います（目安: 4GB 以上）。2 回目以降はキャッシュと既存ファイルを再利用します。

### 必要なもの

- x86_64 Linux、X11 または XWayland（`DISPLAY` が使えること）
- Python 3、`tar`、`xz`、`curl` または `wget`、`unzip`（無い場合は Python の zipfile を使用）
- エンコードする場合は Linux ネイティブの `ffmpeg`（VAAPI を使う場合はドライバと `/dev/dri/renderD*`）
- Wine をソースからビルドする場合のみ: `make`、`gcc`/`cc`/`clang`、`flex`、`bison`、`m4`、`patch`（`llvm-mingw` は自動ダウンロード）
  - Debian/Ubuntu: `sudo apt install build-essential flex bison m4 patch xz-utils curl`
  - Arch/CachyOS: `sudo pacman -S base-devel flex bison m4 patch xz curl`
  - Fedora: `sudo dnf install gcc make flex bison m4 patch xz curl`

GitHub Releases にパッチ済み Wine オーバーレイがアップロードされていれば、ソースビルド用ツールは不要です（次節参照）。

### 任意の YMM4 フォルダを使う

```bash
./ymm4 /path/to/YukkuriMovieMaker_v4.58
./ymm4 "/path/to/YukkuriMovieMaker.exe"
./ymm4 /path/to/app_dir --encode input.ymmp --output out.mp4
```

既存フォルダの FFmpeg 出力プラグインを切り替えたい場合:

```bash
./set-ffmpeg-writer /path/to/app_dir
```

初回起動後、または `--if-missing` を付けると未設定時のみ初期設定を作成します。

### 環境変数

- `YMM4_DIR`: 引数なしで起動したときに使う YMM4 フォルダ
- `YMM4_PREFIX`: Wine prefix（既定: このフォルダの `prefix/`）
- `YMM4_WINE_DIR`: Wine ランタイムの場所（既定: `runtime/wine-d2d1/`）
- `YMM4_WINEDEBUG`: Wine のデバッグ出力（既定: `-all`）
- `YMM4_NO_FFMPEG_SHIM=1`: ユーザー FFmpeg ブリッジの配置・設定を行わない
- `YMM4_NO_AUTO_BOOTSTRAP=1`: `./ymm4` から自動セットアップを呼ばない
- `YMM4_CACHE_DIR`: ダウンロード・ビルドキャッシュ（既定: `~/.cache/ymm4linux`）
- `YMM4_ZIP_URL`: YMM4 Lite ZIP の取得先を上書き
- `YMM4_PATCHED_WINE_ARCHIVE`: 使用する Wine オーバーレイ tarball を明示
- `YMM4_USE_PREBUILT=0`: GitHub Releases のプリビルドオーバーレイを使わずソースビルド
- `YMM4_GITHUB_REPO`: `owner/repo` を明示してプリビルドオーバーレイを探す
- `YMM4_JOBS`: Wine ビルドの並列数（既定: `nproc`）
- `YMM4_LLVM_MINGW_DIR` / `YMM4_LLVM_MINGW_BIN`: 既存の llvm-mingw を使う
- `YMM4_VAAPI_QP`: VAAPI の CQP 値を固定（例: `20`）
- `YMM4_VAAPI_DEVICE`: 使用する `/dev/dri/renderD*` を指定
- `YMM4_LINUX_X264_PRESET`: ソフトウェアフォールバックの x264 preset（既定: `veryfast`）
- `YMM4_LINUX_FFMPEG_BIN`: 使用する Linux ネイティブ ffmpeg（既定: PATH の `ffmpeg`）
- `YMM4_LINUX_FFMPEG_LOG`: ブリッジが受け取った引数などを記録するログファイル
- `YMM4_FONT_FAMILY`: Windows 日本語フォント（Meiryo 等）の置換先（既定: `fc-match :lang=ja` の結果、無ければ `Noto Sans CJK JP`）

## 仕組み

- 実行ファイル: `runtime/wine-d2d1/`（`giang17/wine` のプリビルド Wine 11.0 ベース、`COMMIT` に `72a2955fc3f6ebabddff460865d9e4168bea94e1`）
- 追加パッチ: `patches/0004-wine-d2d1-fork-yymm4.patch`
  - `ID2D1CommandList` の記録・再生・バウンズ計算（YMM4 の TimelineSource / TextSource が多用）
  - エフェクト出力の `GetImageLocalBounds` / `DrawImage` 対応。`AffineTransform2D` / `Transform3D` の変換後バウンズ、`Crop` の矩形クリップ、空のコマンドリスト判定を含み、プレビューの選択枠・ドラッグ判定が描画位置と一致します
  - `AffineTransform2D`、`Transform3D`（2D アフィン部分の射影）、`Crop`、`Flood`、`Opacity`、`ColorMatrix`（不透明度）、`Composite`、`CrossFade` の描画
  - `GaussianBlur` / `ConvolveMatrix` / `Shadow` / `AlphaMask` の非ビットマップ入力対応（一時キャンバス経由）
  - `Shadow`（入力アルファのシルエット化・指定色化・ガウスぼかし）と `AlphaMask`（マスクのアルファを乗算）を GPU シェーダで実装（CPU フォールバックも保持）。YMM4 の「影」エフェクト（`Shadow` → `AlphaMask` → `GaussianBlur` → `AffineTransform2D` → `Opacity` → `Composite`）が描画されます
  - プレビュー高速化: グリフ実行のラスタライズ結果をキャッシュして毎フレームの FreeType 再ラスタライズとテクスチャ更新を省略、エフェクト用の一時 1920x1080 ターゲットをプールして毎フレームの生成破棄を削減、空のコントローラーレイヤーに対する `Shadow` エフェクトの全画面ぼかしをスキップ
  - `Transform3D` / `Premultiply` / `LinearTransfer` / `Tile` / `CrossFade` / `AlphaMask` / 色系組み込みエフェクトの登録（未実装エフェクトは入力パススルー）
  - `BlendImage` を描画パスにフォールバック
- 追加パッチ: `patches/0007-wine-d2d1-image-world-bounds.patch`
  - `ID2D1DeviceContext::GetImageWorldBounds` を、`GetImageLocalBounds` の結果に現在のワールド変換を適用した軸平行バウンズとして実装します。YMM4 の `GradientEffect` などが使用し、未実装（`E_NOTIMPL`）のままだとプレビュー／エンコード時に「アイテムの更新に失敗しました」となります
- 追加パッチ: `patches/0008-wine-d2d1-effects-support.patch`
  - カスタム HLSL エフェクト（`ID2D1EffectImpl` / `ID2D1DrawTransform`）を実行できるようにしました。`ID2D1DrawInfo::SetInputDescription`、ピクセルシェーダ定数バッファ、`MapInputRectsToOutputRect` による入出力バウンズ、コマンドリスト／他エフェクト出力を入力に取るネスト実行、`TEXCOORDn.zw` のテクセルサイズ（等方なピクセルオフセット用に正方形の入力テクスチャへ解決）に対応し、`OutlineEffect`（`OutlineLite` / `FeatherAlpha` チェーンの縁取り）が描画されます
  - `ID2D1EffectContext::CreateVertexBuffer` / `ID2D1VertexBuffer::Map` / `Unmap`、`ID2D1DrawInfo::SetVertexProcessing` と入力レイアウト・頂点バッファ・カスタム頂点シェーダ描画を実装し、`MeshDeformation` のメッシュ変形が動作します
  - Composite エフェクトの入力順（入力0=Destination、入力1=Source）と `SourceOver` / `DestinationOver` / `DestinationOut` / `SourceOut` / `Plus` / `SourceCopy` を実装し、`GetImageLocalBounds` が Composite / Crop / Flood を正しく扱えるようにしました。これにより複数の OutlineEffect を重ねた縁取りも描画されます
  - AlphaMask の入力解決をエフェクトローカルにそろえ、`GradientEffect` が文字の形どおりに描画されるようにしました
- 追加パッチ: `patches/0009-wine-d2d1-filters.patch`
  - YMM4 の組み込みフィルタ系 Direct2D エフェクトを GPU シェーダで実装しました: `Tint` / `Sepia` / `Invert` / `Exposure` / `GammaTransfer` / `LinearTransfer` / `Posterize` / `Sharpen` / `HighlightsAndShadows`（近似）/ `ChromaKey` / `DirectionalBlur` / `Morphology`（Dilate/Erode と出力領域の拡縮）/ `Tile`（無限領域と可視範囲クリップ）/ `Blend`（全 26 モード）/ `ColorMatrix`（5x4 色行列・AlphaMode・ClampOutput）/ `Composite` の `SourceIn` 等の追加モード。`CrossFade` の入力順（Weight=1 で入力0）も修正しました
  - カスタムエフェクトを最大 8 入力（`NoiseBlend` の 5 入力）に拡張し、`ID2D1DrawInfo::SetInputDescription` の point/linear フィルタ指定、`SetInputCount` 後のグラフ再初期化、定数バッファのパディング修正、`InnerShadowCustomEffect` など無限定出力バウンズを可視領域へクリップする処理に対応しました
  - `BlendImage` をコマンドリストの記録・再生を含めて実装し、背景スナップショットとブレンドシェーダで乗算・スクリーン等のブレンドモードを描画できるようにしました
- 追加パッチ: `patches/0010-wine-d2d1-drawimage-composite.patch`
  - `DrawImage` に直接渡されるコンポジットモード（`DestinationOver` / `SourceIn` / `DestinationIn` / `SourceOut` / `DestinationOut` / `SourceAtop` / `DestinationAtop` / `XOR` / `Plus` / `MaskInvert`）を、背景スナップショット・一時ソース画像・コンポジットシェーダで実装しました
  - これによりアイテム／レイヤーのブレンド `Add` / `DestinationOver` / `DestinationOut` / `SourceAtop` / `XOR` / `MaskInvert`、`FillBackgroundEffect` の「背景のみ」（`DestinationOut`）、`FillBackgroundEffect` / `FillForegroundEffect` / `GradientEffect` のコンポジット系ブレンドが描画されます
- 追加パッチ: `patches/0011-wine-wined3d-persistent-child-frame.patch`
  - プレビュー用の `FLIP_SEQUENTIAL` 子ウィンドウスワップチェーンで、最後に描画したフレームをフル解像度の DIB に保持し、子ウィンドウをサブクラス化して `WM_PAINT` / `WM_SHOWWINDOW` / `WM_WINDOWPOSCHANGED` / `WM_SIZE` 時に現在のクライアント領域へ再描画します
  - WPF が子ウィンドウをレイアウト・表示する前に最初のフレームが `Present` され、その後の描画でプレビューが白紙になっても、シークバーを動かさずに最初のフレームが表示されるようにします
- 追加パッチ: `patches/0006-wine-wined3d-present-paths.patch`
  - WPF のハードウェア描画（D3D9）は `WS_CLIPCHILDREN` 付きトップレベルウィンドウとして作成されますが、Wine の子 HWND は親ウィンドウのサーフェスを共有するため、GL present で画面全体を上書きすると WinFormsHost のプレビュー子ウィンドウが消えて白くなります。`WS_CLIPCHILDREN` なトップレベルウィンドウは GDI present（子ウィンドウ領域をクリップするウィンドウ DC 経由の描画）を使うようにし、ハードウェア WPF でもプレビューが見えるようにします
  - YMM4 のプレビューは通常の子 HWND 上に `FLIP_SEQUENTIAL` スワップチェーンを作りますが、DirectComposition 用の一時 DIB 経由の合成パスを通っていました。DComp ターゲットではない通常ウィンドウでは、読み戻したバックバッファの DC からウィンドウ DC へ直接 `StretchBlt` するよう短絡し、毎フレームの余分な全画面コピーを削減します
- 追加パッチ: `patches/0005-wine-dwrite-fontset-properties.patch`
  - Linux にインストールされたフォント（fontconfig / `~/.local/share/fonts` を含む）を Wine の External Fonts 経由で DirectWrite にそのまま列挙させます
  - YMM4 は `IDWriteFactory6::GetSystemFontSet()` の各フェイスから family / face / weight / stretch / style プロパティを読みますが、Wine の `IDWriteFontSet` は一部しか実装していなかったため、YMM4 のフォント一覧が空になっていました。不足していたプロパティを `opentype_get_font_familyname` / `opentype_get_font_facename` / `opentype_get_font_properties` から供給します
  - これにより YMM4 のフォント選択に Linux のシステムフォントや `M PLUS 1 Code` などが表示され、そのまま描画に使えます
- 追加パッチ: `patches/0012-wine-fontconfig-runtime-reload.patch`
  - fontconfig の設定・フォントディレクトリの変更（フォントの追加・削除、`~/.local/share/fonts` への配置、fontconfig 設定の変更）を軽量なフィンガープリントで検出し、変更時だけ GDI のフォント一覧を再スキャンして External Fonts / `CurrentVersion\Fonts` レジストリを更新します
  - `win32u` に追加した `NtGdiRefreshFonts()` を DirectWrite の `GetSystemFontSet()` から呼び出すことで、YMM4 起動中に「フォント一覧の更新」ボタンを押したときも Linux 側の最新フォントが直接反映されます（`fc-cache` を別途実行していなくてもディレクトリ変更から再スキャンされます）
  - 更新後はレジストリの更新時刻が変わるため、DirectWrite のシステムフォントセット／コレクションも再構築されます
- `patches/reference/` に YMM4M プロジェクト（MIT）の参考パッチを同梱しています。`0004` のコマンドリスト再生・互換方針はこれを giang17/wine の d2d1 実装向けに移植したものです
- `scripts/bootstrap.sh`: 初回セットアップ（Wine ランタイム取得、パッチ済み DLL 配置またはソースビルド、YMM4 取得、設定初期化）
- `scripts/build-wine.sh`: 固定ソースから Wine の 4 DLL と Unix ライブラリをビルドし、ランタイムへ配置または GitHub Releases 用オーバーレイを作成
- `scripts/setup.sh`: prefix 作成、WPF ハードウェアレンダリング設定、パッチ済み `d2d1.dll` / `dwrite.dll` / `wined3d.dll` / `win32u.dll` の配置、Linux の日本語フォントへの置換設定。フォントは同梱コピーせず、Linux の fontconfig にあるものをそのまま使います（旧セットアップが prefix にコピーした `NotoSansCJKjp-Regular.otf` は削除します）
- 初回起動時に prefix やパッチ済み DLL が無い場合は `scripts/ymm4` が自動で `scripts/bootstrap.sh` / `scripts/setup.sh` を呼びます。`prefix/`・`runtime/wine-d2d1/`・`YMM4-official/` はリポジトリに含めず、各環境で再生成されます

### ハマりどころ（回避済み）

- `wineboot --init` 中に wine-mono のインストーラダイアログで止まるため、**prefix 作成時だけ** `mscoree,mshtml=d` にしています。
- 実行時は `mscoree` を無効にしてはいけません。.NET Core の IL 専用アセンブリ（`System.Runtime.dll` など）が `mscoree.dll not found` で読めなくなります。
- WPF はハードウェアレンダリングで動作します（`HKCU\Software\Microsoft\Avalon.Graphics\DisableHWAcceleration=0`）。D3D9/wined3d で描画し、`WS_CLIPCHILDREN` ウィンドウは GDI present 経由で子 HWND のプレビューをクリップ保持します（`0006` パッチ）。ソフトウェア WPF に戻したい場合のみ同キーを `1` にしてください。
- DXVK は使いません（この Wine フォークの Direct2D/DXGI と競合するため）。Wine 標準の wined3d + llvmpipe/GPU で動きます。
- Wayland ネイティブではなく X11/XWayland（`DISPLAY`）を使います。
- フォントは Linux の fontconfig をそのまま利用します。Linux 側でフォントを追加・削除した場合、`~/.local/share/fonts` など fontconfig の対象ディレクトリに置くだけで検出されます（`fc-cache` は必須ではありません）。YMM4 のフォント選択ダイアログの更新ボタンを押すと、アプリを起動したままでも再スキャンされて一覧に反映されます。日本語の Windows フォント名（Meiryo / Yu Gothic 等）は `fc-match :lang=ja` のフォントへ置換されます。

## 高速エンコード（FFmpeg ハードウェアエンコーダ／Linux ブリッジ）

MediaFoundation は使えませんが、YMM4 の **FFmpeg 出力プラグインのハードウェアエンコード機能** を Linux ネイティブの FFmpeg に橋渡しすることで、MediaFoundation 相当のハードウェアエンコードを使えます。YMM4 本体のファイルは変更しません。

- YMM4 はユーザー FFmpeg 置き場 `<YMM4>/user/resources/ffmpeg/ffmpeg.exe` を最優先で使う仕様です。ここに小さな Windows PE シム（`runtime/ffmpeg-shim/ffmpeg.exe`）と、その YMM4 同梱 FFmpeg DLL をコピーします（`scripts/install-ffmpeg-shim.sh`、`./ymm4` 起動時に自動配置）。
- シムは YMM4 から渡された引数・標準入出力をローカルホスト経由で `runtime/linux-ffmpeg.py` に中継し、Linux の `ffmpeg` を実行します（`./ymm4` が起動時に `runtime/linux-ffmpeg.py --serve` を自動起動し、YMM4 終了時に停止します）。YMM4 のプローブ（`h264_nvenc` / `h264_qsv` / `h264_amf`）を次のように変換します。
  - NVIDIA GPU: そのまま `h264_nvenc` / `av1_nvenc`
  - Intel GPU: `h264_qsv` / `av1_qsv` → VAAPI（`h264_vaapi` / `av1_vaapi`、`/dev/dri/renderD*`）
  - AMD GPU: `h264_amf` / `av1_amf` → VAAPI
  - 利用可能なハードウェアが無い場合: `libx264`（`YMM4_LINUX_X264_PRESET`、既定 `veryfast`）へフォールバック
- Intel GPU の VAAPI はシステムの iHD ドライバ（`/usr/lib/dri/iHD_drv_video.so`、Arch/CachyOS では `intel-media-driver`）と `/dev/dri/renderD*` を使用します。`YMM4_VAAPI_DEVICE` でデバイスを指定できます。
- YMM4 は既定で CBR（`-b:v`）や `-global_quality` を渡しますが、Intel iHD の H.264 VAAPI は CQP のみ対応のことがあるため、ビットレート・解像度・FPS から QP を算出して `-rc_mode CQP -qp N` に変換します（例: 1920x1080/60fps 10Mbps → qp=24）。`YMM4_VAAPI_QP` で上書きできます。
- 別の YMM4 フォルダでも、`./ymm4 /path/to/YMM4_DIR` で起動すればシムが自動配置されます。FFmpeg 出力設定の「ハードウェアエンコーダーを使用」は有効のままにしてください。既存フォルダの出力プラグイン切替は `./set-ffmpeg-writer /path/to/YMM4_DIR` が行い、FFmpeg 設定ファイルがあれば `IsHardwareEncoderEnabled` も `true` にします。
- シムの再ビルド: `x86_64-w64-mingw32-clang -O2 -Wall -Wextra -o runtime/ffmpeg-shim/ffmpeg.exe runtime/ffmpeg-shim/ffmpeg-shim.c -lshell32 -lws2_32`（llvm-mingw でビルド確認済み。ビルド済み `ffmpeg.exe` もリポジトリに含めています）。

動作確認済み（Intel HD Graphics 520 / Ubuntu 26.04、公式 YMM4 Lite 4.58）:

- 640x360/30fps 1 秒: プローブが `h264_qsv` を選択 → 実際は `h264_vaapi`（iHD、CQP qp=18）で H.264 High / yuv420p 30 フレーム + AAC を出力。日本語テキストと背景の描画も確認。
- 1920x1080/60fps 2 秒（120 フレーム）: `h264_qsv` → `h264_vaapi` CQP qp=24 で出力成功。H.264 High / yuv420p 120 フレーム + AAC。
- 品質モード（VideoQuality=55）: `-global_quality 23` → `-rc_mode CQP -qp 23` で出力成功。
- 日本語・空白を含む出力パスでも成功。
- ハードウェアエンコーダ無効時: `-c:v h264` → `libx264 -preset veryfast -pix_fmt yuv420p` に変換され H.264 High / yuv420p で出力成功。
- 参考ベンチマーク（Linux ホスト ffmpeg、1080p60 5 秒・300 フレーム、testsrc2）: VAAPI 3.34 秒（CPU 10.7 秒）／libx264 veryfast 5.75 秒（CPU 20.8 秒）。VAAPI は約 1.7 倍高速で CPU 時間も約半分でした。
- 注意: この低スペック環境では YMM4 本体の Wine/WPF・Direct2D 描画とフレーム読み出しが重く、実際の YMM4 書き出し全体では描画時間が支配的になる場合があります（簡易 1080p60 120 フレームでは HW/SW とも約 13 秒）。エンコード処理自体はハードウェアにオフロードされます。

## 既知の制限（重要）

- **Direct2D エフェクトの一部は近似または未対応です**。組み込みフィルタ（`Tint` / `Sepia` / `Invert` / `Exposure` / `GammaTransfer` / `LinearTransfer` / `Posterize` / `Sharpen` / `HighlightsAndShadows` / `ChromaKey` / `DirectionalBlur` / `Morphology` / `Tile` / `Blend` / `ColorMatrix` / `Composite` の追加モード）と、YMM4 同梱のカスタムエフェクト（単一 DrawTransform のピクセル／頂点シェーダ、最大 8 入力、入力フィルタ指定）は動作確認済みです。`HighlightsAndShadows` のトーンカーブや `Transform3D` の 3D 傾き・遠近感は近似です。汎用の複数ノードカスタムグラフ、コンピュートシェーダ、`CreateResourceTexture` を使うエフェクトは未対応です（YMM4 同梱のカスタムエフェクトでは使われていません）。
- `Transform3D` は 4x4 行列のうち 2D アフィン部分（X/Y/Z 回転、拡縮、移動、反転）のみ反映します。3D 的な傾き・遠近感は近似です。
- ブレンド／コンポジットは `Blend` エフェクト、`BlendImage`（乗算・スクリーン等）、`DrawImage` のコンポジットモード（`Add` / `DestinationOver` / `DestinationOut` / `SourceAtop` / `XOR` / `MaskInvert` など）に対応しました。`BoundedSourceCopy` は未対応です（YMM4 では未使用）。
- プレビューの選択枠（コントローラー）に掛かる `Shadow` は、プレビュー高速化のため描画を省略しています（選択枠自体とアイテムの影は描画されます）。
- MediaFoundation 出力プラグインは Wine の Sink Writer／H.264 エンコーダ MFT が未実装のため使えません。代わりに YMM4 同梱の **FFmpeg 出力** を使ってください。`./setup` は新しい YMM4 フォルダの `user/setting/` に FFmpeg 出力プラグインの初期設定を作成します（1920x1080/60fps 既定、ハードウェアエンコーダ有効）。別の YMM4 フォルダでは `./set-ffmpeg-writer /path/to/YMM4_DIR` で切り替えられます。CLI の `--encode` も保存済みの出力プラグイン設定に従いますが、`./ymm4 --encode` は入力 `.ymmp` の解像度・FPS・Hz・長さを FFmpeg 出力設定へ自動同期するので、プロジェクトごとに解像度が異なってもそのまま書き出せます。
- ハードウェアエンコードは Intel GPU の VAAPI（H.264）のみ実機確認済みです。NVIDIA NVENC・AMD AMF/VAAPI・AV1 ハードウェアエンコードは環境が無いため未検証です。Intel HD 520 は AV1 エンコード非対応です。
- 音声再生・動画取り込みは未検証です。

## 動作確認済み（公式 YMM4 Lite 4.58.0.0 / Ubuntu 26.04）

- `./ymm4 --help`（終了コード 0）
- GUI 起動、プロジェクト読込、ハードウェア WPF 描画、プレビュー表示（子 HWND の WinFormsHost プレビュー含む）
- 起動直後・プロジェクトを開いた直後のプレビュー表示（シークバーを動かさずに最初のフレームを表示）
- テキスト・背景図形のレイヤー合成、日本語（Linux の Noto Sans CJK JP TTC）描画
- Linux インストール済みフォントの利用（fontconfig の M PLUS 1 Code・Noto Sans CJK JP / Noto Serif CJK JP などで描画確認。YMM4 のフォント一覧にも表示）
- アイテムの X/Y/Zoom/Rotation/Opacity 変換
- `GaussianBlurEffect`
- `Shadow`（影）エフェクト（色・オフセット・ぼかし・不透明度指定でテキストの影を確認）
- 組み込みフィルタ: `Tint` / `Sepia` / `Invert` / `Exposure` / `GammaTransfer` / `LinearTransfer` / `Posterize` / `Sharpen` / `HighlightsAndShadows` / `ChromaKey` / `ChromaKey2` / `DirectionalBlur` / `Morphology`（Dilate/Erode）/ `Tiling` / `Texture` / `BackgroundImage` / `RoundCorner` / `ColorMatrix` / `Blend`（Multiply/Screen 等）/ `Composite`（複数入力 Plus 等）
- カスタムエフェクト: `Outline` / `OutlineLite` / `MeshDeformation` / `ArcBend` / `RadialBlur` / `PolarTransform` / `Noise` / `NoiseReduction` / `NoiseDisplacementMap` / `NoiseColorShift` / `HalfTone` 系 / `Monocolorization` / `ChromaticAberration` / `DiffusionLight` / `DisplacementMap` / `Mosaic` / `RandomDuplicator` / `CircularDuplicator` / `Crash` / `InnerShadow` / `Mask` / `CropByAngle` / `RandomLine` / `Transition` / `HlslPixelShaderCodeEffect`
- アイテムのブレンドモード（`Multiply` / `Screen` / `Add` / `DestinationOver` / `DestinationOut` / `SourceAtop` / `XOR` / `MaskInvert` を確認）と背景塗りつぶしの「背景のみ」
- FFmpeg 出力プラグインによる H.264/AAC MP4 出力（`--encode`、640x360/30fps・1920x1080/60fps で確認）
- FFmpeg ハードウェアエンコード（Intel QSV プローブ → VAAPI h264_vaapi）および `libx264` ソフトウェアフォールバック

## パッチを再ビルドしたい場合

通常は次だけで済みます（ソース取得・llvm-mingw 取得・パッチ適用・ビルド・ランタイム配置を自動化）:

```bash
./scripts/build-wine.sh
./scripts/setup.sh
```

GitHub Releases 用のオーバーレイを作る場合:

```bash
./scripts/build-wine.sh --no-install --package \
  --output dist/ymm4linux-wine-overlay.tar.xz
```

手動でビルドする場合、パッチは `patches/0004-wine-d2d1-fork-yymm4.patch`（d2d1）、`patches/0005-wine-dwrite-fontset-properties.patch`（dwrite）、`patches/0006-wine-wined3d-present-paths.patch`（wined3d）、`patches/0007-wine-d2d1-image-world-bounds.patch`（d2d1、`0004` の後）、`patches/0008-wine-d2d1-effects-support.patch`（d2d1、`0004` の後）、`patches/0009-wine-d2d1-filters.patch`（d2d1、`0008` の後）、`patches/0010-wine-d2d1-drawimage-composite.patch`（d2d1、`0009` の後）、`patches/0011-wine-wined3d-persistent-child-frame.patch`（wined3d、`0006` の後）、`patches/0012-wine-fontconfig-runtime-reload.patch`（win32u / dwrite、`0011` の後）です。これらは `giang17/wine` の `d2d1-dcomp-11.0` ブランチ（リリース `build-11.0-1428-g72a2955fc3`、コミット `72a2955fc3f6ebabddff460865d9e4168bea94e1`）に対する差分です。

```bash
git clone -b d2d1-dcomp-11.0 https://github.com/giang17/wine.git
cd wine
git checkout 72a2955fc3f6ebabddff460865d9e4168bea94e1
git apply /path/to/YMM4Linux/patches/0004-wine-d2d1-fork-yymm4.patch
git apply /path/to/YMM4Linux/patches/0007-wine-d2d1-image-world-bounds.patch
git apply /path/to/YMM4Linux/patches/0008-wine-d2d1-effects-support.patch
git apply /path/to/YMM4Linux/patches/0009-wine-d2d1-filters.patch
git apply /path/to/YMM4Linux/patches/0010-wine-d2d1-drawimage-composite.patch
git apply /path/to/YMM4Linux/patches/0005-wine-dwrite-fontset-properties.patch
git apply /path/to/YMM4Linux/patches/0006-wine-wined3d-present-paths.patch
git apply /path/to/YMM4Linux/patches/0011-wine-wined3d-persistent-child-frame.patch
git apply /path/to/YMM4Linux/patches/0012-wine-fontconfig-runtime-reload.patch
./configure --enable-archs=x86_64
make -j$(nproc) dlls/d2d1/x86_64-windows/d2d1.dll \
                dlls/dwrite/x86_64-windows/dwrite.dll dlls/dwrite/dwrite.so \
                dlls/wined3d/x86_64-windows/wined3d.dll \
                dlls/win32u/x86_64-windows/win32u.dll dlls/win32u/win32u.so
```

MinGW-w64 クロスコンパイラ（llvm-mingw の `x86_64-w64-mingw32-*` を PATH に通す）と、`flex` / `bison` / `m4` が必要です。生成物は次の場所に配置します。

- `dlls/d2d1/x86_64-windows/d2d1.dll` → `runtime/wine-d2d1/lib/wine/x86_64-windows/d2d1.dll` と `prefix/drive_c/windows/system32/d2d1.dll`
- `dlls/dwrite/x86_64-windows/dwrite.dll` → `runtime/wine-d2d1/lib/wine/x86_64-windows/dwrite.dll` と `prefix/drive_c/windows/system32/dwrite.dll`
- `dlls/dwrite/dwrite.so` → `runtime/wine-d2d1/lib/wine/x86_64-unix/dwrite.so`
- `dlls/wined3d/x86_64-windows/wined3d.dll` → `runtime/wine-d2d1/lib/wine/x86_64-windows/wined3d.dll` と `prefix/drive_c/windows/system32/wined3d.dll`
- `dlls/win32u/x86_64-windows/win32u.dll` → `runtime/wine-d2d1/lib/wine/x86_64-windows/win32u.dll` と `prefix/drive_c/windows/system32/win32u.dll`
- `dlls/win32u/win32u.so` → `runtime/wine-d2d1/lib/wine/x86_64-unix/win32u.so`
- `printf '0012\n' > runtime/wine-d2d1/.ymm4-patch-revision`

配置後に `./scripts/setup.sh` を実行すると prefix 側も同期されます。

## GitHub で公開する場合

このリポジトリはソースのみで公開できるようにしてあり、以下は `.gitignore` 済みです:

- `YMM4-official/`（公式 YMM4、各自ダウンロード）
- `runtime/wine-d2d1/`（Wine ランタイムとビルド済み DLL）
- `prefix/`（Wine prefix）
- `dist/`・`.cache/`（ビルド生成物・キャッシュ）

そのまま `git init` → commit → GitHub へ push できます。初回セットアップを高速化したい場合は、タグ（例: `v1.0.0`）を push すると `.github/workflows/wine-overlay.yml` がパッチ済み DLL をビルドし、GitHub Releases に `ymm4linux-wine-overlay.tar.xz` を添付します。リポジトリの clone 元が GitHub なら、`./setup` は `origin` から `owner/repo` を自動判定して最新リリースのオーバーレイをダウンロードします（使えない場合はソースからビルド）。手動で添付する場合は `./scripts/build-wine.sh --no-install --package --output dist/ymm4linux-wine-overlay.tar.xz` を実行して `dist/ymm4linux-wine-overlay.tar.xz` を Releases にアップロードしてください。

ライセンス:

- スクリプト・`runtime/linux-ffmpeg.py`・`runtime/ffmpeg-shim/` など: MIT（`LICENSE`）
- Wine 向けパッチ（`patches/0004`〜`0011`）: Wine 本体と同じ LGPL-2.1-or-later の派生著作物として扱ってください
- `patches/reference/`: YMM4M プロジェクトの MIT ライセンス（`patches/reference/LICENSE.YMM4M`）
- YMM4 本体・Wine ランタイムのバイナリはこのリポジトリに含まれません。YMM4 の利用条件は公式配布元に従ってください
