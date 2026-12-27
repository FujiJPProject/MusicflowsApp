#!/usr/bin/env bash
# 共通準備・排他ロックを取得したうえで、Local Workerを含むComposeサービスを停止する。VolumeとTerraform Stateは削除しない。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
prepare
dc --profile worker-local stop
log 'Containers stopped; volumes and Terraform state retained.'
