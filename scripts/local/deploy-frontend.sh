#!/usr/bin/env bash
# 共通準備を行い、構築済み環境であることを確認する。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
prepare
require_existing

# 適用済みTerraform設定からRuntime Configを生成・検証し、Frontend用S3のバケット名とDistribution IDを取得する。
run_local export-frontend-config
bucket="$(output frontend_bucket_name)"
id="$(output frontend_distribution_id)"

# Flociコンテナ内でFrontendの配備処理を実行し、アクセス用CloudFront URLを表示する。
dc exec -T floci sh /app/scripts/deploy-frontend-local.sh "$bucket" "$id"
printf 'CloudFront: http://%s:4567\n' "$(dist_host)"
