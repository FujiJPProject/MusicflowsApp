#!/usr/bin/env bash
# 共通準備を行い、構築済み環境とFlociの必要なマウントを確認する。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
prepare
require_existing
ensure_floci_mounts

# 適用済みTerraform Outputから公開設定を取得し、API URLがローカルFlociを指すことを確認する。
runtime_env
api="$(output runtime_api_url)"
[[ "$api" == http://localhost:4567/* ]] || { die 'Unexpected API URL'; exit 1; }

# Floci内のConfig生成処理を実行し、Workerモードと診断フラグを反映したJSONの構造・設定値を検証する。
dc exec -T -e EXPORT_FRONTEND_CONFIG_FORCE=1 -e FLOCI_INIT_PHASE=runtime \
  -e "WORKER_EXECUTION_MODE=$WORKER_EXECUTION_MODE" -e "TEST_APIS_ENABLED=$TEST_APIS_ENABLED" \
  floci sh /app/manual-init/09-export-frontend-config.sh
dc exec -T floci python3 /app/scripts/check-frontend-config.py /app/export/frontend-config/local-config.json --stage local

# 生成結果のAPI URL・Workerモード・診断画面フラグが、未適用tfvarsではなく適用済みTerraform Outputに一致することを確認する。
# Compare generated values with the applied Terraform outputs, not pending tfvars.
dc exec -T floci python3 -c 'import json,sys; c=json.load(open("/app/export/frontend-config/local-config.json")); expected=(sys.argv[1],sys.argv[2],sys.argv[3]=="true"); actual=(c["apiBaseUrl"],c["workerExecutionMode"],c["testPagesEnabled"]); sys.exit(actual!=expected)' "$api" "$WORKER_EXECUTION_MODE" "$TEST_APIS_ENABLED"
