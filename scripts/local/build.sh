#!/usr/bin/env bash
# ビルド中のエラーで処理を中断するため、共通関数を読み込み、Docker・DB設定・排他ロックを確認する。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
prepare

# 引数でビルド対象を切り替える。対象ごとに必要な準備と成果物の検証を行う。
case "${1:-}" in
  # Frontend：常駐コンテナを停止してイメージを作成し、クリーンな依存関係でLint・本番ビルドを実行する。
  frontend)
    prepare_dirs
    dc stop frontend
    dc build frontend
    dc run --rm --no-deps -T frontend npm ci
    dc run --rm --no-deps -T frontend npm run lint
    dc run --rm --no-deps -T frontend npm run build
    test -f "$ROOT/frontend/dist/index.html"
    ;;

  # Backend：構築済み環境のPostgreSQLを利用し、JavaコンパイルとGradleテストを実行する。
  backend)
    require_existing
    prepare_dirs
    dc stop backend
    dc build backend
    dc up -d --no-deps --no-recreate --wait postgres
    dc run --rm --no-deps -T backend ./gradlew classes test --no-daemon
    ;;

  # Lambda：前回のビルド成功記録を無効化し、API・Worker用のZIPをクリーンビルドする。
  lambda)
    prepare_dirs
    rm -f "$CACHE/lambda-build.ok"
    dc stop backend
    dc build backend
    dc run --rm --no-deps -T backend ./gradlew clean buildLambdaZips --no-daemon

    # 両ZIPが生成されたことを確認し、配備前に照合するSHA-256を記録する。
    test -s "$ROOT/backend/build/distributions/musicflows-api-lambda.zip"
    test -s "$ROOT/backend/build/distributions/musicflows-worker-lambda.zip"
    (cd "$ROOT/backend/build/distributions" && sha256sum musicflows-api-lambda.zip musicflows-worker-lambda.zip) > "$CACHE/lambda-build.ok"
    ;;

  # Terraform：専用イメージ取得後、ソース・tfvarsの整形、同期、書式検査、初期化・定義検証を実行する。
  terraform)
    dc --profile tools pull terraform
    run_local terraform fmt
    run_local terraform fmt-check
    run_local terraform init
    run_local terraform validate
    ;;

  # すべての対象を順にビルドする。途中で失敗した場合は後続対象に進まない。
  all)
    for target in frontend backend lambda terraform; do run_local build "$target"; done
    ;;
  *) die 'Usage: build.sh frontend|backend|lambda|terraform|all'; exit 2 ;;
esac
