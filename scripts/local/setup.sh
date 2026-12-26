#!/usr/bin/env bash
# 共通準備を行い、Docker・Compose・DBパスワード・排他ロックを確認する。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
prepare

# 初回構築可能な状態か判定する。既存環境やState/Volumeの不整合がある場合は新規構築せず中断する。
kind="$(state_kind)"
case "$kind" in
  existing) log 'Existing state and volumes: use start.sh or resume the failed step; no bootstrap.'; exit 1;;
  partial) die 'State/Volume mismatch. See troubleshooting. No automatic recovery.'; exit 1;;
  new) ;;
  *) die "Unknown environment state: $kind"; exit 1;;
esac

# 初回構築の承認を受け、作業用ディレクトリを作成してサンプルからtfvarsを初期化する。既存tfvarsは上書きしない。
confirm '新規環境を構築しますか？旧Shell環境のデータは自動移行しません。' || exit 1
mkdir -p "$TFDIR" "$CACHE/frontend-config" "$CACHE/secrets" "$CACHE/backend-gradle" "$CACHE/worker-gradle" "$CACHE/worker-build" "$ROOT/backend/build/distributions" "$ROOT/frontend/dist"
umask 077
[[ ! -e "$TFVARS" ]] || { die 'Existing tfvars: inspect before setup'; exit 1; }
cp "$ROOT/terraform/local/terraform.tfvars.example" "$TFVARS"

# ローカルでRuntimeインフラとFrontend配信を有効にし、接続先URL・Worker実行モードを設定する。
set_var enable_runtime_infrastructure true
set_var enable_frontend_delivery true
set_var frontend_origin '"http://localhost:5174"'
set_var floci_host_url '"http://localhost:4567"'
set_var worker_execution_mode '"lambda"'

# Terraform定義を作業キャッシュへ同期し、PostgreSQL・Flociを起動する。
run_local terraform sync
start_infra

# API/WorkerのLambda ZIPとFrontend配信成果物をビルドし、Terraformを初期化・検証する。
run_local build lambda
run_local build frontend
run_local terraform init
run_local terraform validate

# 初回Bootstrapを許可し、Lambda ZIPの格納先など、全体構築前に必要なS3・SQS・DB Secret等を作成する。
export MUSICFLOWS_NEW_SETUP=yes
run_local terraform bootstrap
unset MUSICFLOWS_NEW_SETUP

# DB接続情報をSecretに登録し、ビルドしたLambda ZIPをS3に配置してハッシュを反映する。
run_local put-db-secret
run_local upload-lambda-artifacts all

# Terraformの全体Planを作成し、確認・承認した内容を適用する。
run_local terraform plan
run_local terraform apply

# 開発用Cognitoユーザーを作成し、標準環境を起動してFrontendを配備する。最後に疎通確認を行う。
run_local seed-cognito-user
run_local start all
run_local deploy-frontend
run_local check
