#!/usr/bin/env bash
# Source only: do not change the caller's shell options.
# プロジェクトルートを基準にCompose名・キャッシュ・Terraform作業先を定義し、コンテナ実行時のUID/GIDを設定する。
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
PROJECT=music-app-terraform-test
CACHE="$ROOT/.docker-cache/terraform-test"
TFDIR="$CACHE/terraform/local"
TFVARS="$TFDIR/terraform.tfvars"
export HOST_UID="$(id -u)" HOST_GID="$(id -g)"

# 共通ログ・エラー出力と対話確認。承認が必要な処理は端末から明示的にyesが入力された場合のみ続行する。
die() { printf '[ERROR] %s\n' "$*" >&2; return 1; }
log() { printf '[local] %s\n' "$*" >&2; }
confirm() {
  local answer
  [[ -t 0 ]] || { die "Interactive approval required: $*"; return 1; }
  read -r -p "$* [yes/no]: " answer
  [[ "$answer" == yes ]]
}

# DBパスワードを環境変数から取得し、未設定なら非表示で対話入力する。空の値や非対話での未設定を拒否する。
require_password() {
  if [[ -z "${TEST_DB_PASSWORD:-}" ]]; then
    [[ -t 0 ]] || { die 'Set TEST_DB_PASSWORD securely first.'; return 1; }
    read -rs -p '開発用DBパスワード（既存DBは元の値）: ' TEST_DB_PASSWORD
    printf '\n' >&2
  fi
  [[ -n "$TEST_DB_PASSWORD" ]] || { die 'Empty password'; return 1; }
  export TEST_DB_PASSWORD
}

# 対象プロジェクトのCompose・Floci内AWS CLI・Terraform専用コンテナ・ローカル操作Shellの呼び出し関数をまとめる。
dc() { docker compose --project-directory "$ROOT" -p "$PROJECT" -f "$ROOT/docker-compose.yml" "$@"; }
aws_test() { dc exec -T floci aws --endpoint-url http://localhost:4566 --region ap-northeast-1 "$@"; }
tf_test() { dc --profile tools run --rm --no-deps -T terraform -chdir=terraform/local "$@"; }
run_local() { bash "$ROOT/scripts/local/$1.sh" "${@:2}"; }

# 操作用ロックファイルをflockで確保し、同時実行を防ぐ。親の操作から引き継いだロックは再取得しない。
lock_local() {
  mkdir -p "$CACHE"
  if [[ "${MUSICFLOWS_LOCK_HELD:-}" == "$CACHE" && -e /proc/$$/fd/9 ]]; then return 0; fi
  exec 9>"$CACHE/.operation.lock"
  flock -n 9 || { die 'Another local operation is running.'; return 1; }
  export MUSICFLOWS_LOCK_HELD="$CACHE"
}

# 各操作の共通準備としてDocker/Composeとflockの利用可否、DBパスワード、操作用ロックを確認する。
prepare() {
  command -v docker >/dev/null
  command -v flock >/dev/null
  docker info >/dev/null
  docker compose version >/dev/null
  require_password
  lock_local
}
# Return failure for a Docker error, not an empty container list.
# サービスの稼働有無を確認し、停止とDocker取得エラーを異なる終了コードで返す。
running() {
  local ids
  ids="$(dc --profile worker-local ps --status running -q "$1")" || return 2
  [[ -n "$ids" ]]
}

# 指定サービスに稼働中のコンテナが存在しないことを確認する。
require_stopped() {
  local ids
  ids="$(dc --profile worker-local ps --status running -q "$1")" || return 1
  [[ -z "$ids" ]] || die "$1 is still running."
}

# Terraform作業先・公開設定・Secret・Gradleキャッシュ・成果物の保存先を作成する。
prepare_dirs() {
  mkdir -p "$TFDIR" "$CACHE/frontend-config" "$CACHE/secrets" "$CACHE/backend-gradle" "$CACHE/worker-gradle" "$CACHE/worker-build" "$ROOT/backend/build/distributions" "$ROOT/frontend/dist"
}

# Flociに必要なスクリプトとBackend・Frontendソースがマウントされていることを確認し、旧構成での作業を防ぐ。
ensure_floci_mounts() {
  if ! dc exec -T floci test -f /app/scripts/check-frontend-config.py || ! dc exec -T floci test -d /app/backend-source || ! dc exec -T floci test -d /app/frontend-source; then
    die 'Floci has legacy mounts. Stop new jobs and follow the existing-environment migration procedure.'
    return 1
  fi
}

# PostgreSQL/Flociの永続Volumeと空でないTerraform Stateの有無を照合し、新規・構築済み・不整合を判定する。
state_kind() {
  local pg=0 fl=0 st=0 volumes
  volumes="$(docker volume ls --format '{{.Name}}')" || return 1
  if grep -Fxq "${PROJECT}_terraform_test_postgres_data" <<< "$volumes"; then pg=1; fi
  if grep -Fxq "${PROJECT}_terraform_test_floci_data" <<< "$volumes"; then fl=1; fi
  if [[ -s "$TFDIR/terraform.tfstate" ]]; then st=1; fi
  case "$pg$fl$st" in 000) echo new;; 111) echo existing;; *) echo partial;; esac
}

# Stateと両方の永続Volumeが揃った構築済み環境であることを必須とする。
require_existing() {
  local kind
  kind="$(state_kind)" || return 1
  [[ "$kind" == existing ]] || die 'State/Volume mismatch or new environment. See setup/troubleshooting; do not delete data.'
}

# FlociのS3 APIへ定期的に接続し、利用できる状態になるまで待機する。上限に達した場合はエラーを返す。
wait_floci() {
  local n
  for n in $(seq 1 60); do
    if aws_test s3 ls >/dev/null 2>&1; then return 0; fi
    sleep 2
  done
  die 'Floci not ready; inspect dc logs floci.'
}

# 永続データと既存コンテナを維持しながらPostgreSQLを起動してReadyを待ち、続いてFlociを起動する。
start_infra() {
  prepare_dirs
  dc up -d --no-deps --no-recreate --wait postgres
  dc up -d --no-deps --no-recreate floci
  wait_floci
}

# 適用済みTerraform Stateから出力値を取得し、存在しない値や空の値を拒否する。
output() {
  local v
  v="$(tf_test output -raw "$1")" || return 1
  [[ -n "$v" && "$v" != null && "$v" != None ]] || { die "Missing Terraform output: $1"; return 1; }
  printf '%s\n' "$v"
}

# TerraformのDistribution IDを検証し、Flociで利用するCloudFrontのローカルホスト名を生成する。
dist_host() {
  local id
  id="$(output frontend_distribution_id)" || return 1
  [[ "$id" =~ ^[a-zA-Z0-9]+$ ]] || { die 'Invalid distribution id'; return 1; }
  printf '%s.cloudfront.localhost.floci.io' "$(printf '%s' "$id" | tr '[:upper:]' '[:lower:]')"
}

# Terraform OutputをもとにViteとCloudFrontの許可Origin、Worker実行モード、診断フラグを設定する。
runtime_env() {
  local host
  host="$(dist_host)" || return 1
  export FLOCI_CORS_ALLOWED_ORIGINS="http://localhost:5174,http://$host:4567"
  export FRONTEND_ALLOWED_ORIGINS="$FLOCI_CORS_ALLOWED_ORIGINS"
  WORKER_EXECUTION_MODE="$(output worker_execution_mode)" || return 1
  TEST_APIS_ENABLED="$(output test_apis_enabled)" || return 1
  [[ "$WORKER_EXECUTION_MODE" == local || "$WORKER_EXECUTION_MODE" == lambda ]] || return 1
  [[ "$TEST_APIS_ENABLED" == true || "$TEST_APIS_ENABLED" == false ]] || return 1
  export WORKER_EXECUTION_MODE TEST_APIS_ENABLED
}

# tfvarsの指定変数だけを更新する。キーの形式・値に改行がないことを確認し、一時ファイルで更新内容を作成する。指定キーの重複定義があれば中断する。
set_var() {
  local key="$1" value="$2" tmp
  [[ "$key" =~ ^[a-z_]+$ && "$value" != *$'\n'* ]] || return 1
  [[ -f "$TFVARS" ]] || return 1
  tmp="$(mktemp "$TFDIR/.tfvars.XXXXXX")"
  if ! awk -v k="$key" -v v="$value" '
    $0 ~ "^[[:space:]]*" k "[[:space:]]*=" {n++; if(n==1) {print substr($0, 1, index($0, "=")) " " v} next}
    {print}
    END {if(n==0) print k " = " v; if(n>1) exit 1}
  ' "$TFVARS" > "$tmp"; then rm -f "$tmp"; return 1; fi

  # 既存キーの代入位置を維持し、検証済みの一時ファイルでtfvarsを置き換えて変更前のPlanを無効化する。
  mv "$tmp" "$TFVARS"
  rm -f "$TFDIR/runtime.tfplan"
}

# Terraform OutputからSQSイベントソースMappingのUUIDを取得し、Lambda側の現在状態を問い合わせる。
mapping_state() {
  local uuid
  uuid="$(output runtime_mapping_uuid)" || return 1
  [[ "$uuid" =~ ^[a-fA-F0-9-]+$ ]] || return 1
  aws_test lambda get-event-source-mapping --uuid "$uuid" --query State --output text
}

# イベントソースMappingが指定状態に達するまで定期的に確認し、待機上限を超えた場合はエラーを返す。
wait_mapping() {
  local n state
  for n in $(seq 1 60); do
    state="$(mapping_state)" || return 1
    [[ "$state" == "$1" ]] && return 0
    sleep 2
  done
  die "Mapping failed to reach $1"
}

# 通常キューの処理中メッセージの概算数が0であることを確認し、新規登録停止・処理完了を対話確認してから後続操作を許可する。
assert_drained() {
  local url count
  url="$(output job_queue_url)" || return 1
  count="$(aws_test sqs get-queue-attributes --queue-url "$url" --attribute-names ApproximateNumberOfMessagesNotVisible --query Attributes.ApproximateNumberOfMessagesNotVisible --output text)" || return 1
  [[ "$count" == 0 ]] || { die 'In-flight jobs exist; stop submissions and wait.'; return 1; }
  confirm '新規ジョブ停止・実行中ジョブ終了を確認しましたか？'
}
