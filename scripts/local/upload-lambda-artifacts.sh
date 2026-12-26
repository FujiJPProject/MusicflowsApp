#!/usr/bin/env bash
# 共通準備を行い、構築済み環境とFlociの配備用マウントを確認する。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
prepare
require_existing
ensure_floci_mounts

# Lambdaのビルド成功記録が存在し、両ZIPのSHA-256が一致することを確認して古い成果物の誤配備を防ぐ。
[[ -s "$CACHE/lambda-build.ok" ]] || { die 'Build Lambda ZIPs successfully first.'; exit 1; }
(cd "$ROOT/backend/build/distributions" && sha256sum -c "$CACHE/lambda-build.ok")

# 配備するAPI/WorkerのZIPを選択し、Terraform Outputから取得した配置先バケットが想定のローカルS3であることを確認する。
case "${1:-all}" in api|worker) targets=("$1");; all) targets=(api worker);; *) exit 2;; esac
bucket="$(output file_bucket_name)"
[[ "$bucket" == music-app-local-files ]] || { die 'Unexpected artifact bucket'; exit 1; }

# 既存tfvarsや配置済みZIPを保持するためのバックアップ先を作成する。
backup="$(mktemp -d "$CACHE/lambda-backup.XXXXXX")"
chmod 700 "$backup"
cp "$TFVARS" "$backup/terraform.tfvars"

# 対象ZIPごとにS3キー・Floci内のファイルパスを組み立て、ZIPの整合性とBase64 SHA-256を検証する。
for kind in "${targets[@]}"; do
  name="musicflows-$kind-lambda.zip"
  key="_lambda-artifacts/$name"
  path="/app/backend-source/build/distributions/$name"
  hash="$(dc exec -T floci python3 -c 'import sys,zipfile,hashlib,base64,pathlib; p=pathlib.Path(sys.argv[1]); z=zipfile.ZipFile(p); assert z.testzip() is None; print(base64.b64encode(hashlib.sha256(p.read_bytes()).digest()).decode())' "$path")"
  [[ "$hash" =~ ^[A-Za-z0-9+/]{43}=$ ]] || exit 1

  # 同じキーのZIPが存在する場合は旧ZIPをバックアップする。存在確認が404等以外のエラーなら上書きせず中断する。
  if aws_test s3api head-object --bucket "$bucket" --key "$key" > /dev/null 2>"$backup/head-$kind.log"; then
    aws_test s3 cp "s3://$bucket/$key" - > "$backup/$name"
  elif ! grep -Eq '404|Not Found|NoSuchKey' "$backup/head-$kind.log"; then
    die 'Cannot verify old ZIP; refusing overwrite'; exit 1
  fi

  # 新しいZIPをS3へアップロードし、再取得した内容のハッシュを照合してからtfvarsに反映する。
  aws_test s3 cp "$path" "s3://$bucket/$key"
  actual="$(aws_test s3 cp "s3://$bucket/$key" - | dc exec -T floci python3 -c 'import sys,hashlib,base64; print(base64.b64encode(hashlib.sha256(sys.stdin.buffer.read()).digest()).decode())')"
  [[ "$actual" == "$hash" ]] || { die 'Uploaded ZIP checksum mismatch'; exit 1; }
  set_var "${kind}_zip_hash" "\"$hash\""
done

# バックアップの保存先と、次に必要なTerraform Plan/Applyを案内する。
log "Backup: $backup. Run Terraform plan/apply next."
