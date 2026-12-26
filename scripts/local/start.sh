#!/usr/bin/env bash
# 共通準備を行い、起動できる構築済み環境であることを確認する。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
prepare
require_existing

# 起動モードを検証し、共通インフラを起動する。infrastructure指定時はここで完了する。
mode="${1:-all}"
case "$mode" in infrastructure|frontend|backend|worker-local|lambda|all) ;; *) exit 2;; esac
start_infra
[[ "$mode" == infrastructure ]] && exit 0

# 適用済みTerraform OutputからCORS・Workerモード・診断フラグを読み込む。
runtime_env

# FlociのCORSや新しいマウントが反映されていない場合だけ再作成する。停止済みLocal Worker、処理中ジョブなし、利用者の承認が前提となる。
# Preserve the running Floci container unless its CORS setting needs an explicit change.
current="$(dc exec -T floci printenv FLOCI_SECURITY_EXTRA_CORS_ALLOWED_ORIGINS)"
if [[ "$current" != "$FLOCI_CORS_ALLOWED_ORIGINS" ]] || ! dc exec -T floci test -f /app/scripts/check-frontend-config.py || ! dc exec -T floci test -d /app/backend-source; then
  confirm 'FlociのCORS・マウント設定反映のため再作成しますか？' || exit 1
  require_stopped worker-local
  assert_drained
  dc up -d --no-deps --force-recreate floci
  wait_floci
fi

# 指定モードに応じて開発用コンテナを起動する。LambdaとLocal Workerの同時稼働を防ぐため、Mapping状態とWorkerモードを確認してから起動する。
case "$mode" in
  # Local Workerモード：MappingがDisabledであることを検証してWorkerと直接Backendを起動する。
  worker-local)
    [[ "$WORKER_EXECUTION_MODE" == local && "$(mapping_state)" == Disabled ]] || { die 'Run worker-mode.sh local first.'; exit 1; }
    if running worker-local; then :; else rc=$?; [[ "$rc" == 1 ]] || exit "$rc"; assert_drained; fi
    dc --profile worker-local up -d --no-deps worker-local
    dc up -d --no-deps backend
    ;;

  # Lambdaモード：MappingがEnabledでLocal Workerが停止済みであることを確認し、Runtime ConfigとFrontendを準備する。allの場合はBackendも起動する。
  lambda|all)
    [[ "$WORKER_EXECUTION_MODE" == lambda && "$(mapping_state)" == Enabled ]] || { die 'Run worker-mode.sh lambda first.'; exit 1; }
    require_stopped worker-local
    run_local export-frontend-config
    dc up -d --no-deps frontend
    if [[ "$mode" == all ]]; then dc up -d --no-deps backend; fi
    ;;

  # 個別起動：Frontendの場合はConfigを再生成する。Backend指定時は開発用の直接APIを起動する。
  frontend) run_local export-frontend-config; dc up -d --no-deps frontend ;;
  backend) dc up -d --no-deps backend ;;
esac

# 起動後のComposeコンテナの状態を表示する。
dc --profile worker-local ps
