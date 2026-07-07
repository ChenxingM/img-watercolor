# img-watercolor — フローマップに沿ったストローク描画による絵画調レンダリング

> 中文: [README.md](README.md)

写真から**フローマップ**を生成し、その流れに沿ってブラシを走らせる。
**暗い色から明るい色へ**という油彩の塗り重ね順で、**描き込み密度に応じて**
ハード / スタンダード / ソフトの 3 系統のブラシを使い分け、
**低解像度キャンバス**に描いてから滑らかに拡大する——
油彩のラフスケッチ風の絵に仕上げるツール。

アルゴリズムの詳細は **[doc/algorithm.ja.md](doc/algorithm.ja.md)**
（中文版: [doc/algorithm.zh.md](doc/algorithm.zh.md)）を参照。

## クイックスタート

```bash
pip install -r requirements.txt
python scripts/fetch_samples.py        # input/ にサンプル画像を生成（手持ちの写真でも可）

python gui.py                          # GUI（ダークテーマ・英語表記）
python gui.py input/cat.png            # 起動時に画像を読み込む

python run.py input/cat.png            # コマンドライン
python run.py input/*.png --resolution 200 --pixels 80   # よりラフで抽象的な仕上がり
python run.py input/cat.png --process-gif                # 一筆ごとの描画過程アニメーション
```

GUI は画像のドラッグ＆ドロップ、全パラメータのスライダー操作、
バックグラウンドスレッドでのレンダリング（中間画像が出来しだい表示、
描画の進行をリアルタイムプレビュー）、**Show Process** による一筆ごとの
リプレイ、**Save Image** での保存、**Save Full Res** による元画像解像度での
再描画保存（バックグラウンド処理・進捗表示付き）に対応。

結果は `output/<画像名>/` に出力される：

| ファイル | 内容 |
|---|---|
| `1_original.png` | 元画像 |
| `2_quantized.png` | 減色画像（ストロークの色の取得元） |
| `3_posterize_edges.png` | ポスタライズ境界線 |
| `4_gray_blur.png` | グレースケール + ガウスぼかし |
| `5_normal_map.png` | 法線マップ（青紫） |
| `6_flow_map.png` | フローマップ（オリーブ色、ストロークの方向場） |
| `7_strokes_debug.png` | ストロークのデバッグビュー（赤=ハード / 緑=スタンダード / 青=ソフト） |
| `8_painting.png` | 完成画 |
| `density.png` | 密度マップ（ブラシ割り当ての根拠） |
| `palette_swatch.png` / `color_wheel.png` | パレットスウォッチ / カラーホイール散布図 |
| `overview.png` | 全ステージの一覧画像 |
| `process.gif` | 一筆ごとの描画リプレイ（`--process-gif`） |

## コマンドラインオプション

| オプション | 既定値 | 説明 |
|---|---|---|
| `--pixels` | 96 | 色取得・単純化の解像度（長辺 px）。小さいほど大づかみに |
| `--resolution` | 360 | **描画キャンバス**の長辺 px。小さいほど抽象的に |
| `--palette` | 36 | 減色数 |
| `--color-wheel` | rgb | 量子化の色空間（rgb / lab） |
| `--posterize-blur` | 2 | 減色前のガウシアン σ |
| `--normal-blur` | 8 | 勾配計算前のガウシアン σ |
| `--brush-size` | 15 | 基準ブラシ半径（キャンバス px） |
| `--brush-length` | 3.0 | ストローク長の上限（半径に対する倍率）。実際の長さは色面の境界でも打ち切られる |
| `--hard-brush` | triangle | 輪郭・高密度領域用（triangle/charcoal/…） |
| `--standard-brush` | flat | 中密度領域用 |
| `--soft-brush` | soft | 広い面・低コントラスト領域用（soft/oil/pastel） |
| `--strokes` | 1.0 | ストローク密度の倍率 |
| `--wet` | 0.18 | ウェットブレンディング：筆を置く前にキャンバスの色と混ぜる比率 |
| `--out-long` | 1080 | 出力画像の長辺（キャンバスからバイキュービック補間で拡大） |
| `--full-res` | オフ | ストロークを**元画像の解像度**で再描画して出力（`--out-long` より優先。時間は掛かるがぼやけない） |

**質感を決める 3 つの要素**（詳細は [doc/algorithm.ja.md](doc/algorithm.ja.md) 第三節）：
低解像度キャンバスからの拡大（大きな画像に直接描かない）、
ソフトエッジのブラシテクスチャ（二値マスクを使わない）、
ウェットブレンディング + 入り抜き。より抽象的にしたければ
`--resolution` を 200 まで下げる。

**手持ちの Photoshop ブラシを使う**：ブラシ先端をグレースケール PNG
（白 = 着色部）として書き出し、パスを渡すだけ：
`python run.py input/cat.png --hard-brush my_brush.png`

## iOS アプリ（流彩 Flowbrush）

`ios/` にこのパイプラインのネイティブ iOS 移植（SwiftUI、iOS 27+、Xcode 27）があります：

- `ios/PainterlyCore/` — プラットフォーム非依存の Swift エンジンパッケージ。
  Python 版とセマンティクスを揃え、OpenCV 等価プリミティブは 15 個の
  フィクスチャ数値テストで固定。macOS CLI `painterly-cli` 付きで、
  `run.py` と同じ中間画像を出力して両実装を比較できます。
- `ios/Flowbrush/` — SwiftUI アプリ：写真を選ぶと一筆ずつ描かれていく
  様子が見られ、ハーフシートのパラメータ調整は即時再描画、パイプライン
  ステージビューア、描画プロセス再生、フル解像度での保存/共有に対応。
  UI は中/英/日の 3 言語。
- `ios/FlowbrushUITests/` — エンドツーエンド UI テスト（iPhone Air
  シミュレータでの全フロー + スクリーンショット）。

```bash
cd ios/PainterlyCore && swift test          # エンジンの数値比較テスト
swift run -c release painterly-cli ../../input/cat.png   # macOS でレンダリング
# Xcode で ios/Flowbrush.xcodeproj を開いて実機/シミュレータで実行
```

## コード構成

```
painterly/
  palette.py   # k-means による減色、ポスタライズ境界線、パレット可視化
  flowmap.py   # ガウスぼかし → Sobel → 法線マップ / 構造テンソルによるフローマップ
  density.py   # 密度マップ（勾配 + 境界線）→ ブラシサイズ・3 系統の割り当て
  brushes.py   # プロシージャルなブラシテクスチャ + カスタム PNG の読み込み
  strokes.py   # フローに沿ったトレース、暗→明ソート、ウェットブレンディング、入り抜き、デバッグビュー
  pipeline.py  # パイプライン統括 + 中間画像の書き出し + GUI 用フック
run.py         # コマンドラインエントリポイント
gui.py         # PySide6 GUI
```

## パラメータの目安

- ラフで抽象的に：`--resolution 200 --pixels 80 --palette 36 --brush-size 15`
- ディテールを残す：`--resolution 480 --pixels 160 --palette 64 --strokes 1.3`
- 乾いたタッチ（混色を抑える）：`--wet 0.05`
- 木炭・パステル調：`--hard-brush charcoal --soft-brush pastel`
