# daily-catchup

ユーザーからURLやファイルが与えられます。与えられたURLやファイルの内容について、日本語で素早く把握するためのものです。依頼は主に次の 2 種類です。

- **日本語訳**: 日本語以外のコンテンツの場合、元の内容を省かずに日本語にする
- **解説動画**: 内容を要約し、スライドとナレーションで説明する動画にする

読み手は原文を読まずに成果物だけで内容を把握します。そのため、読みやすさよりも先に「原文の内容が正しく伝わっていること」を優先してください。

## 環境

- 必要なツールは [scripts/setup.sh](scripts/setup.sh) が導入します。コマンドや Python モジュールが見つからないときは `bash scripts/setup.sh` を実行してください (何度実行しても安全で、最後に導入状況の一覧が出ます)。
- API キーは環境変数 `X_BEARER_TOKEN` / `GEMINI_API_KEY` / `OPENAI_API_KEY` に、成果物の置き場所 (Cloudflare R2) の設定は `R2_` で始まる環境変数に入っています。値を出力やファイル、コミットに含めないでください。
- API を呼ぶ前に、下の表の該当ドキュメントを読んでください。モデル名やパラメータは頻繁に変わるので、記憶ではなく `docs/` の記述に合わせます。

| やりたいこと | ドキュメント |
| --- | --- |
| X の投稿を ID で取得 | [docs/x_api_post.md](docs/x_api_post.md) |
| X の投稿に含まれる項目 (著者・メディア・引用など) | [docs/x_api_data_dictionary.md](docs/x_api_data_dictionary.md) |
| 特定アカウントの投稿一覧 | [docs/x_api_timelines.md](docs/x_api_timelines.md) |
| X の投稿の検索 | [docs/x_api_search.md](docs/x_api_search.md) |
| X API の全体像 | [docs/x_api.md](docs/x_api.md) |
| 動画 (YouTube の URL を含む) を Gemini に読ませる | [docs/gemini_video_understanding.md](docs/gemini_video_understanding.md) |
| PDF を Gemini に読ませる | [docs/gemini_document_processing.md](docs/gemini_document_processing.md) |
| 画像を Gemini に読ませる | [docs/gemini_image_understanding.md](docs/gemini_image_understanding.md) |
| ナレーション音声の生成 (TTS) | [docs/gemini_tts.md](docs/gemini_tts.md) |
| スライド用の画像の生成 | [docs/gemini_image_generation.md](docs/gemini_image_generation.md) |
| 音声の文字起こし | [docs/openai_transcribe.md](docs/openai_transcribe.md) |

## 情報源の取得

原文を取得できなかった場合は、記憶や推測で内容を補わず、何を試してどう失敗したかを報告してください。取得できていない内容をもとにした訳や動画は、読み手が誤りに気づけないためです。

**YouTube**

1. まず字幕を取ります (`youtube-transcript-api`、または `yt-dlp --skip-download --write-subs --write-auto-subs`)。
2. クラウド環境の IP は YouTube に拒否されることがあります。その場合は YouTube の URL を Gemini に直接渡します ([docs/gemini_video_understanding.md](docs/gemini_video_understanding.md) の "Pass YouTube URLs")。
3. スライドやデモなど画面の内容が重要な動画は、字幕が取れていても Gemini の動画理解を併用します。

**論文**

- PDF を取得し (arXiv なら `https://arxiv.org/pdf/<ID>`)、`pymupdf` か `pdftotext` で本文を、`pymupdf` か `pdftoppm` で図を取り出します。
- 数式や表が崩れて読み取れない箇所は、PDF を Gemini に渡して確認します。

**Web 記事**

- `trafilatura` で本文を抽出します。
- JavaScript で描画されるページなど本文が取れない場合は、`playwright` でページを開いて HTML を取得してから抽出します。

**X の投稿**

- URL 末尾の数字が投稿 ID です。X API で取得し、著者・投稿日時・メディア・引用元の投稿も `tweet.fields` と `expansions` で一緒に取ります。
- 長文の投稿は `text` が途中で切れていることがあります。全文は `note_tweet` フィールドにあります (取れない場合はデータ辞書を確認してください)。
- 認証は Bearer Token (アプリ認証) だけです。ホームタイムラインのようにユーザー認証が必要なエンドポイントは使えません。

## 日本語訳

- 省略も要約もしません。見出し・箇条書き・表・コードなど、原文の構成を保ちます。
- 文体は「です・ます」調にします。
- 専門用語は定訳があればそれを使い、初出で原語を括弧書きします。定訳がない用語は原語のままにします。
- 数値・固有名詞・コード・引用は変えません。
- 意味が取り切れなかった箇所や聞き取れなかった箇所は、それらしく訳さずに「訳注」として明示します。
- 冒頭に出典 (タイトル、著者、URL、公開日、取得日) を書きます。

## 解説動画

依頼に指定がなければ、3〜5 分・1920×1080 の、スライドにナレーションを付けた動画にします。

1. **要点をまとめる** (`summary.html`): 何が新しいのか、なぜ重要なのか、根拠は何か。
2. **台本を書く** (`script.html`): スライドごとに、見出し・画面に出す内容・ナレーション原稿を書きます。1 枚につき伝えることは 1 つにし、ナレーションは画面の文字の読み上げではなく補足説明にします。
3. **スライドを作る**: HTML で 1920×1080 のスライドを書き、`playwright` で PNG にします。フォントは導入済みの `Noto Sans CJK JP` を指定します。論文の図や投稿の画像は、作り直さず元のものを出典付きで使います。
4. **ナレーションを作る**: Gemini の TTS で、スライドごとに 1 つの音声ファイルを作ります。
5. **合成する**: `ffmpeg` でスライドごとに「画像 + 音声」の動画を作り、最後に連結します。どの端末でも再生できるよう H.264 / AAC / `yuv420p` の mp4 にします。
6. **確認する**: `ffprobe` で長さと音声トラックの有無を確かめます。さらに数枚のフレームを画像に書き出して実際に見て、文字化け・文字のはみ出し・図の欠けがないことを確かめます。

ブラウザの場所は環境によって違い、`playwright` 既定の Chromium が入っていない環境もあります。起動に失敗したら、環境変数 `CHROME_PATH` か、`which google-chrome chromium` で見つかるパスを `executable_path` に渡してください。

## 成果物

成果物はリポジトリにコミットせず、Cloudflare R2 の非公開バケットに置きます。他人の記事や動画をもとにした訳や動画を、持ち主が見せたい相手だけに見せられるようにするためです。

1 つの依頼につき 1 つのディレクトリにまとめます。`outputs/` は `.gitignore` 済みです。

```
outputs/YYYY-MM-DD-<内容がわかる短い英語名>/
  translation.html 日本語訳 (依頼された場合)
  summary.html     要点
  script.html      動画の台本
  video.mp4        完成した動画
  work/            取得した原文、スライド、音声などの中間ファイル (アップロードされない)
```

日本語訳・要点・台本は Markdown ではなく HTML で書きます。持ち主がブラウザやスマートフォンで URL を開いてそのまま読むためです。

- 1 つのファイルだけで表示できるようにします。閲覧 URL はファイルごとに別々に発行されるので、同じディレクトリの画像や CSS を相対パスで参照しても表示されません。CSS は `<style>` に書き、画像は data URI で埋め込みます。
- `<html lang="ja">`、`<meta charset="utf-8">`、スマートフォン用の `<meta name="viewport" content="width=device-width, initial-scale=1">` を付けます。
- 長い文章を読みやすい体裁にします (本文の幅を抑える、行間を広めに取る、見出し・表・コードを見分けやすくする)。

完成したら、ディレクトリごとアップロードします。

```bash
python3 scripts/r2.py upload outputs/YYYY-MM-DD-<名前>
```

- `work/` 以外のファイルがバケットに置かれ、ファイルごとに 7 日間有効な閲覧 URL が表示されます。
- バケットを公開設定にしたり、成果物を他の公開サービスに置いたりしないでください。
- アップロードに失敗した場合 (環境変数の不足、ネットワークの制限など) は、代わりにコミットするのではなく、エラーの内容を報告してください。

## 報告

作業の最後に、次のことを伝えてください。

- 成果物ごとの閲覧 URL (`scripts/r2.py` が表示したものを省略せずそのまま) と、その有効期限
- 情報源をどう取得したか (代替手段を使った場合はその旨)
- 確認できたことと、確認できなかったこと
