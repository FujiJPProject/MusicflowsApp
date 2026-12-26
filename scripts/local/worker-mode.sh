#!/usr/bin/env bash
# 共通準備を行い、Worker切替対象の構築済み環境であることを確認する。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
prepare
require_existing

# statusの場合はTerraform上の実行モード・Lambda Mapping・Local Workerのコンテナ状態を表示する。
mode="${1:-status}"
if [[ "$mode" == status ]]; then
  current_mode="$(output worker_execution_mode)"
  state="$(mapping_state)"
  printf 'Terraform mode: %s\nMapping: %s\n' "$current_mode" "$state"
  dc --profile worker-local ps worker-local
  exit 0
fi

# 切替先モードを検証し、新規ジョブの登録を停止するよう利用者へ確認する。
[[ "$mode" == local || "$mode" == lambda ]] || exit 2
confirm '切替中は新規ジョブを登録しないでください。続行しますか？' || exit 1

# Lambda Mappingの変更前にLocal Workerを停止し、双方が同時にSQSを処理することを防ぐ。
# Stop local worker before any mapping change; never run both consumers.
dc --profile worker-local stop worker-local
require_stopped worker-local

# Terraformの現在モードと要求モードを比較し、変更が必要な場合だけtfvars・Plan・Applyを実行する。
current_mode="$(output worker_execution_mode)"
if [[ "$current_mode" != "$mode" ]]; then
  set_var worker_execution_mode "\"$mode\""
  run_local terraform plan
  run_local terraform apply
fi

# 切替先がlocalならMappingの無効化と処理中ジョブ終了を確認する。lambdaならMappingの有効化を待つ。
if [[ "$mode" == local ]]; then
  wait_mapping Disabled
  assert_drained
else
  wait_mapping Enabled
fi

# 変更後のTerraform Outputを環境変数に反映する。
runtime_env

# 直接Backendが稼働中の場合はComposeで設定を反映し、停止中の場合は起動しない。
# Recreate a running direct Backend only when its environment changed.
if running backend; then dc up -d --no-deps backend; else rc=$?; [[ "$rc" == 1 ]] || exit "$rc"; fi

# 新しいWorker実行モードをRuntime ConfigとFrontend配信に反映する。localの場合はMappingの無効状態を再確認してLocal Workerを起動する。
run_local deploy-frontend
if [[ "$mode" == local ]]; then
  wait_mapping Disabled
  dc --profile worker-local up -d --no-deps worker-local
fi
