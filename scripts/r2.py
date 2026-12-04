#!/usr/bin/env python3
"""成果物を Cloudflare R2 の非公開バケットに置き、期限付きの閲覧 URL を発行する。

    python3 scripts/r2.py upload outputs/2026-12-04-foo   # work/ 以外をアップロードして URL を表示
    python3 scripts/r2.py links 2026-12-04-foo            # アップロード済みのものの URL を発行し直す
    python3 scripts/r2.py links                           # バケットにある成果物の一覧

バケットは非公開のままにする。URL は署名付きで、知っている人だけが期限 (既定で最長の 7 日)
まで開ける。期限が切れたら links で発行し直せる (ファイルはバケットに残っている)。

必要な環境変数 (手元ではリポジトリ直下の .env でもよい):
    R2_ACCOUNT_ID          Cloudflare のアカウント ID
    R2_ACCESS_KEY_ID       R2 API トークンの Access Key ID
    R2_SECRET_ACCESS_KEY   R2 API トークンの Secret Access Key
    R2_BUCKET              バケット名
    R2_ENDPOINT_URL        (任意) EU などの jurisdiction 付きバケットを使う場合のエンドポイント
"""

import argparse
import datetime
import mimetypes
import os
import sys
from pathlib import Path

REQUIRED_ENV = ["R2_ACCOUNT_ID", "R2_ACCESS_KEY_ID", "R2_SECRET_ACCESS_KEY", "R2_BUCKET"]
MAX_DAYS = 7  # R2 の署名付き URL の上限

# ブラウザでそのまま開けるようにする。Markdown は text/plain にしないとダウンロードになる
# ブラウザがあり、charset を付けないと日本語が文字化けする
CONTENT_TYPES = {
    ".md": "text/plain; charset=utf-8",
    ".txt": "text/plain; charset=utf-8",
    ".srt": "text/plain; charset=utf-8",
    ".vtt": "text/vtt; charset=utf-8",
    ".json": "application/json; charset=utf-8",
    ".html": "text/html; charset=utf-8",
    ".mp4": "video/mp4",
}


def content_type(path):
    known = CONTENT_TYPES.get(path.suffix.lower())
    if known:
        return known
    return mimetypes.guess_type(path.name)[0] or "application/octet-stream"


def connect():
    try:
        from dotenv import load_dotenv

        load_dotenv(Path(__file__).resolve().parent.parent / ".env")
    except ImportError:
        pass

    missing = [name for name in REQUIRED_ENV if not os.environ.get(name)]
    if missing:
        sys.exit("環境変数が設定されていません: " + ", ".join(missing))
    try:
        import boto3
    except ImportError:
        sys.exit("boto3 がありません。bash scripts/setup.sh か pip install boto3 を実行してください")

    endpoint = os.environ.get("R2_ENDPOINT_URL") or (
        "https://%s.r2.cloudflarestorage.com" % os.environ["R2_ACCOUNT_ID"]
    )
    client = boto3.client(
        "s3",
        endpoint_url=endpoint,
        aws_access_key_id=os.environ["R2_ACCESS_KEY_ID"],
        aws_secret_access_key=os.environ["R2_SECRET_ACCESS_KEY"],
        region_name="auto",
    )
    return client, os.environ["R2_BUCKET"]


def print_links(client, bucket, keys, days):
    seconds = days * 24 * 60 * 60
    jst = datetime.timezone(datetime.timedelta(hours=9))
    until = datetime.datetime.now(jst) + datetime.timedelta(seconds=seconds)
    print("閲覧 URL (日本時間 %s まで有効):" % until.strftime("%Y-%m-%d %H:%M"))
    for key in keys:
        url = client.generate_presigned_url(
            "get_object", Params={"Bucket": bucket, "Key": key}, ExpiresIn=seconds
        )
        print("\n%s\n%s" % (key, url))


def list_keys(client, bucket, prefix):
    keys = []
    for page in client.get_paginator("list_objects_v2").paginate(Bucket=bucket, Prefix=prefix):
        keys.extend(obj["Key"] for obj in page.get("Contents", []))
    return sorted(keys)


def cmd_upload(args):
    root = Path(args.directory).resolve()
    if not root.is_dir():
        sys.exit("ディレクトリがありません: %s" % args.directory)
    files = sorted(
        path
        for path in root.rglob("*")
        if path.is_file()
        and path.relative_to(root).parts[0] != "work"
        and not any(part.startswith(".") for part in path.relative_to(root).parts)
    )
    if not files:
        sys.exit("アップロードするファイルがありません (work/ と隠しファイルは対象外): %s" % root)

    client, bucket = connect()
    keys = []
    for path in files:
        key = "%s/%s" % (root.name, path.relative_to(root).as_posix())
        client.upload_file(str(path), bucket, key, ExtraArgs={"ContentType": content_type(path)})
        keys.append(key)
    print("%d 個のファイルを r2://%s/%s/ に置きました" % (len(keys), bucket, root.name))
    print_links(client, bucket, keys, args.days)


def cmd_links(args):
    client, bucket = connect()
    if not args.name:
        pages = client.get_paginator("list_objects_v2").paginate(Bucket=bucket, Delimiter="/")
        names = sorted(p["Prefix"].rstrip("/") for page in pages for p in page.get("CommonPrefixes", []))
        print("\n".join(names) if names else "バケットは空です")
        return
    keys = list_keys(client, bucket, args.name.strip("/") + "/")
    if not keys:
        sys.exit("バケットに見つかりません: %s" % args.name)
    print_links(client, bucket, keys, args.days)


def days(value):
    number = int(value)
    if not 1 <= number <= MAX_DAYS:
        raise argparse.ArgumentTypeError("1 から %d の範囲で指定してください" % MAX_DAYS)
    return number


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)

    upload = commands.add_parser("upload", help="ディレクトリをアップロードして閲覧 URL を表示する")
    upload.add_argument("directory", help="例: outputs/2026-12-04-foo")
    upload.set_defaults(run=cmd_upload)

    links = commands.add_parser("links", help="閲覧 URL を発行し直す (名前を省くと一覧)")
    links.add_argument("name", nargs="?", help="例: 2026-12-04-foo")
    links.set_defaults(run=cmd_links)

    for sub in (upload, links):
        sub.add_argument("--days", type=days, default=MAX_DAYS, help="URL の有効日数 (1-%d)" % MAX_DAYS)

    args = parser.parse_args()
    try:
        args.run(args)
    except Exception as error:
        # 認証・バケット名・ネットワークの問題は boto3 の例外で届く。原因だけを 1 行で出す
        if type(error).__module__.split(".")[0] not in ("boto3", "botocore", "s3transfer"):
            raise
        sys.exit("R2 との通信に失敗しました: %s" % error)


if __name__ == "__main__":
    main()
