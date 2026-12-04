#!/usr/bin/env bash
# daily-catchup セットアップスクリプト
#
# Codex / Claude Code のクラウド環境 (Ubuntu) で、YouTube・論文・Web 記事・X の投稿を
# 取得して日本語訳し、解説動画を作るために必要なツール一式を入れる。
#
#   bash scripts/setup.sh                 # ツール導入 + docs/ の不足分を取得
#   bash scripts/setup.sh --docs-only     # docs/ の取得だけ (ローカルの macOS でも動く)
#   bash scripts/setup.sh --refresh-docs  # docs/ を全て取り直す
#   bash scripts/setup.sh --force         # 導入済みでもインストールをやり直す
#
# - このファイル単体で完結しているので、クラウド環境の「Setup script」欄にそのまま貼っても動く
# - 何度実行してもよい。導入済みならインストールは数秒で読み飛ばす
# - 一部が失敗しても終了コードは 0 (Claude Code は非 0 だとセッションを開始できないため)。
#   失敗した項目は最後にまとめて表示する

set -u

# ---- 入れるもの -------------------------------------------------------------

# apt: 動画合成 / 日本語フォント (字幕・スライド) / PDF のテキスト・画像化
APT_PACKAGES="ffmpeg fonts-noto-cjk poppler-utils"

# pip:
#   google-genai            Gemini (動画・画像理解, TTS)
#   openai                  文字起こし
#   xdk                     X API の公式 Python SDK
#   yt-dlp[default]         YouTube の動画・字幕の取得
#   youtube-transcript-api  YouTube の字幕だけを軽く取得
#   trafilatura             Web 記事の本文抽出
#   pymupdf                 論文 PDF のテキスト・図の抽出
#   playwright              HTML スライドの画像化, JS が必要なページの取得
#   pillow                  画像の加工
#   boto3                   成果物を Cloudflare R2 に置く (scripts/r2.py)
PIP_PACKAGES="google-genai openai xdk yt-dlp[default] youtube-transcript-api trafilatura pymupdf playwright pillow boto3 requests python-dotenv"

# docs/ に保存する公式ドキュメント (保存名 URL)
DOCS="\
x_api.md                       https://docs.x.com/x-api/overview.md
x_api_post.md                  https://docs.x.com/x-api/posts/lookup/quickstart.md
x_api_timelines.md             https://docs.x.com/x-api/posts/timelines/introduction.md
x_api_search.md                https://docs.x.com/x-api/posts/search/introduction.md
x_api_data_dictionary.md       https://docs.x.com/x-api/fundamentals/data-dictionary.md
gemini_image_understanding.md  https://aistudio.google.com/docs/image-understanding.md
gemini_video_understanding.md  https://aistudio.google.com/docs/video-understanding.md
gemini_document_processing.md  https://aistudio.google.com/docs/document-processing.md
gemini_image_generation.md     https://aistudio.google.com/docs/image-generation.md
gemini_tts.md                  https://aistudio.google.com/docs/speech-generation.md
openai_transcribe.md           https://developers.openai.com/api/docs/guides/speech-to-text.md"

# エージェントが実行時に使う API キーと、成果物の置き場所 (R2) の設定
# (値は各クラウド環境の環境変数に設定する)
API_KEYS="X_BEARER_TOKEN GEMINI_API_KEY OPENAI_API_KEY R2_ACCOUNT_ID R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_BUCKET"

# ---- オプション -------------------------------------------------------------

DOCS_ONLY=0
REFRESH_DOCS=0
FORCE=0
for arg in "$@"; do
  case "$arg" in
    --docs-only) DOCS_ONLY=1 ;;
    --refresh-docs) REFRESH_DOCS=1 ;;
    --force) FORCE=1 ;;
    -h | --help)
      sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "unknown option: $arg (see --help)" >&2
      exit 2
      ;;
  esac
done

# ---- 共通の道具 -------------------------------------------------------------

LOG="${TMPDIR:-/tmp}/daily-catchup-setup.log"
: >"$LOG" 2>/dev/null || LOG=/dev/null
FAILURES=""

fail() {
  FAILURES="${FAILURES}
  - $1"
}

# run <表示名> <コマンド...> : 出力はログに回し、結果だけ 1 行で出す
run() {
  local label="$1"
  shift
  if "$@" >>"$LOG" 2>&1; then
    echo "  ok      $label"
  else
    echo "  FAILED  $label"
    fail "$label"
    return 1
  fi
}

have() { command -v "$1" >/dev/null 2>&1; }

SUDO=""
if [ "$(id -u)" != "0" ] && have sudo; then
  SUDO="sudo -n" # -n: パスワードを聞かれる環境で止まらず、すぐ失敗させる
fi

# このリポジトリのルート。貼り付け実行などで見つからなければ空 (docs の取得を飛ばす)
find_repo_dir() {
  local src="${BASH_SOURCE[0]:-}" dir
  for dir in \
    "${DAILY_CATCHUP_DIR:-}" \
    "$([ -f "$src" ] && cd "$(dirname "$src")/.." 2>/dev/null && pwd)" \
    "${CLAUDE_PROJECT_DIR:-}" \
    "$(git rev-parse --show-toplevel 2>/dev/null)"; do
    if [ -n "$dir" ] && [ -f "$dir/scripts/setup.sh" ]; then
      echo "$dir"
      return
    fi
  done
}

script_hash() {
  local src="${BASH_SOURCE[0]:-}"
  [ -f "$src" ] || return 0
  if have sha256sum; then
    sha256sum "$src" | cut -d' ' -f1
  elif have shasum; then
    shasum -a 256 "$src" | cut -d' ' -f1
  fi
}

find_browser() {
  local c
  for c in "${CHROME_PATH:-}" google-chrome google-chrome-stable chromium chromium-browser; do
    if [ -n "$c" ] && have "$c"; then
      command -v "$c"
      return
    fi
  done
  # Playwright が自分で入れた Chromium
  python3 - <<'PY' 2>/dev/null
import os
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    path = p.chromium.executable_path
    if os.path.exists(path):
        print(path)
PY
}

# ---- インストール -----------------------------------------------------------

install_apt() {
  local missing="" pkg
  for pkg in $APT_PACKAGES; do
    dpkg -s "$pkg" >/dev/null 2>&1 || missing="$missing $pkg"
  done
  have curl || missing="$missing curl ca-certificates"
  python3 -m pip --version >/dev/null 2>&1 || missing="$missing python3-pip"
  if [ -z "$missing" ]; then
    echo "  ok      apt packages (already installed)"
    return 0
  fi
  export DEBIAN_FRONTEND=noninteractive
  run "apt-get update" $SUDO apt-get update || true
  # shellcheck disable=SC2086
  run "apt-get install:$missing" $SUDO apt-get install -y --no-install-recommends $missing
}

pip_install() {
  # Ubuntu 24.04 の system Python は PEP 668 で pip を拒むことがあるので、その時だけ許可して再実行
  # shellcheck disable=SC2086
  python3 -m pip install --upgrade $PIP_PACKAGES ||
    python3 -m pip install --upgrade --break-system-packages $PIP_PACKAGES
}

install_pip() {
  run "pip install: $PIP_PACKAGES" pip_install
}

install_browser() {
  local browser
  browser="$(find_browser)"
  if [ -n "$browser" ]; then
    echo "  ok      browser (already installed: $browser)"
    return 0
  fi
  run "playwright install chromium" python3 -m playwright install --with-deps chromium
}

# yt-dlp は YouTube の解析に JS ランタイムが要る。既定で有効なのは deno だけなので、
# deno が無く node がある環境では node を使うよう設定しておく
configure_ytdlp() {
  local conf="${XDG_CONFIG_HOME:-$HOME/.config}/yt-dlp/config"
  if have deno || ! have node || [ -e "$conf" ]; then
    return 0
  fi
  mkdir -p "$(dirname "$conf")" && echo "--js-runtimes node" >"$conf" &&
    echo "  ok      yt-dlp: use node as JS runtime ($conf)"
}

install_tools() {
  if ! have apt-get; then
    echo "  skip    apt-get が無い環境なのでインストールは行いません (対象は Ubuntu のクラウド環境)。"
    echo "          手元で使う場合は次を自分で入れてください:"
    echo "            system: $APT_PACKAGES"
    echo "            python: $PIP_PACKAGES"
    return 0
  fi

  local stamp="$HOME/.cache/daily-catchup/setup.stamp" hash
  hash="$(script_hash)"
  if [ "$FORCE" = 0 ] && [ -n "$hash" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$hash" ]; then
    echo "  ok      tools (already set up; --force で再インストール)"
    return 0
  fi

  local before="$FAILURES"
  if python3 -m pip --version >/dev/null 2>&1; then
    # apt と pip は独立なので並列に走らせる (セットアップ全体を 5 分以内に収めるため)
    local pip_out pip_status=0
    pip_out="$(mktemp)"
    install_pip >"$pip_out" 2>&1 &
    local pip_pid=$!
    install_apt
    wait "$pip_pid" || pip_status=$?
    cat "$pip_out"
    rm -f "$pip_out"
    # バックグラウンド側で付けた失敗の印はこのシェルに届かないので、ここで付け直す
    [ "$pip_status" = 0 ] || fail "pip install"
  else
    install_apt
    install_pip
  fi
  # playwright の --with-deps が apt を使うので、apt が終わってから実行する
  install_browser
  configure_ytdlp
  have fc-cache && fc-cache -f >>"$LOG" 2>&1

  if [ "$FAILURES" = "$before" ] && [ -n "$hash" ]; then
    mkdir -p "$(dirname "$stamp")" && echo "$hash" >"$stamp"
  fi
}

# ---- docs/ の取得 -----------------------------------------------------------

fetch_docs() {
  local repo="$1" name url tmp got=0 kept=0
  mkdir -p "$repo/docs"
  while read -r name url; do
    [ -n "$name" ] || continue
    if [ "$REFRESH_DOCS" = 0 ] && [ -s "$repo/docs/$name" ]; then
      kept=$((kept + 1))
      continue
    fi
    # 失敗した時に既存のファイルを壊さないよう、一時ファイルに落としてから置き換える
    tmp="$repo/docs/.$name.tmp"
    if curl -fsSL --retry 2 --max-time 60 -o "$tmp" "$url" 2>>"$LOG" && [ -s "$tmp" ]; then
      mv "$tmp" "$repo/docs/$name"
      got=$((got + 1))
    else
      rm -f "$tmp"
      echo "  FAILED  docs/$name <- $url"
      fail "docs/$name (ネットワーク設定で $(echo "$url" | cut -d/ -f3) を許可してください)"
    fi
  done <<EOF
$DOCS
EOF
  echo "  ok      docs: $got fetched, $kept already present ($repo/docs)"
}

# ---- 確認 -------------------------------------------------------------------

verify() {
  local cmd mod browser font key
  for cmd in ffmpeg ffprobe yt-dlp pdftotext; do
    if have "$cmd"; then echo "  ok      $cmd"; else
      echo "  MISSING $cmd"
      fail "$cmd が見つかりません"
    fi
  done
  for mod in google.genai openai xdk yt_dlp youtube_transcript_api trafilatura pymupdf playwright PIL boto3 dotenv; do
    if python3 -c "import $mod" >>"$LOG" 2>&1; then echo "  ok      python: $mod"; else
      echo "  MISSING python: $mod"
      fail "python モジュール $mod が import できません"
    fi
  done
  browser="$(find_browser)"
  if [ -n "$browser" ]; then echo "  ok      browser: $browser"; else
    echo "  MISSING browser (Chrome / Chromium)"
    fail "ブラウザが見つかりません (cdn.playwright.dev を許可して再実行してください)"
  fi
  font="$(fc-list :lang=ja family 2>/dev/null | head -n 1)"
  if [ -n "$font" ]; then echo "  ok      japanese font: $font"; else
    echo "  MISSING japanese font"
    fail "日本語フォントが見つかりません"
  fi
  # 値は表示しない。セットアップ段階ではまだ注入されていない環境もあるので、未設定でも失敗扱いにしない
  for key in $API_KEYS; do
    if [ -n "$(printenv "$key")" ]; then echo "  ok      env: $key"; else echo "  unset   env: $key"; fi
  done
}

# ---- 実行 -------------------------------------------------------------------

REPO_DIR="$(find_repo_dir)"

if [ "$DOCS_ONLY" = 0 ]; then
  echo "[tools]"
  install_tools
fi

echo "[docs]"
if [ -n "$REPO_DIR" ]; then
  fetch_docs "$REPO_DIR"
else
  echo "  skip    リポジトリが見つからないため docs/ の取得を飛ばします (リポジトリ内で再実行してください)"
fi

if [ "$DOCS_ONLY" = 0 ] && have apt-get; then
  echo "[verify]"
  verify
fi

if [ -n "$FAILURES" ]; then
  echo
  echo "一部のセットアップに失敗しました (詳細: $LOG):$FAILURES"
else
  echo
  echo "setup complete"
fi
exit 0
