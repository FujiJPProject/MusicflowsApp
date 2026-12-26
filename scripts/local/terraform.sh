#!/usr/bin/env bash
# 共通準備を行い、指定されたTerraform操作と追加引数を取得する。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
prepare
cmd="${1:-}"
shift || true
case "$cmd" in
  # 同期：Git管理のTerraform定義を作業キャッシュへ反映する。State・tfvars・Providerロックは上書きしない。
  sync)
    mkdir -p "$CACHE/terraform"
    # Only .tf files are synchronized; never overwrite state, tfvars or lock files.
    # 作業キャッシュ側にだけ残った古い.tf定義は、利用者の承認を得て削除する。
    while IFS= read -r -d '' f; do
      rel="${f#"$CACHE/terraform/"}"
      if [[ ! -f "$ROOT/terraform/$rel" ]]; then
        confirm "Remove stale Terraform definition $rel?" || exit 1
        rm -- "$f"
      fi
    done < <(find "$CACHE/terraform" -name .terraform -prune -o -type f -name '*.tf' -print0)

    # ソース側のlocal/modules配下の.tf定義を同期し、変更前の保存済みPlanを無効化する。
    while IFS= read -r -d '' f; do
      rel="${f#"$ROOT/terraform/"}"
      mkdir -p "$CACHE/terraform/$(dirname "$rel")"
      cp -- "$f" "$CACHE/terraform/$rel"
    done < <(find "$ROOT/terraform/local" "$ROOT/terraform/modules" -type f -name '*.tf' -not -path '*/.terraform/*' -print0)
    rm -f "$TFDIR/runtime.tfplan"
    ;;

  # 初期化・定義検証・Output取得の各操作をTerraform専用コンテナ内で実行する。
  init) tf_test init -input=false ;;
  validate) tf_test validate ;;
  output) tf_test output "$@" ;;

  # 通常Plan：構築済み環境を確認し、変更予定をruntime.tfplanとして保存する。リソースはまだ変更しない。
  plan)
    require_existing
    rm -f "$TFDIR/runtime.tfplan"
    tf_test plan -input=false -out=runtime.tfplan
    ;;

  # 通常Apply：保存済みPlanが存在し、Local Workerが停止していることを確認してからPlanの内容を表示する。
  apply)
    require_existing
    [[ -f "$TFDIR/runtime.tfplan" ]] || { die 'Run plan first.'; exit 1; }
    require_stopped worker-local
    tf_test show runtime.tfplan

    # PlanをJSONでも検査して削除・置換を含む変更を拒否する。承認後に保存済みPlanを適用し、使用済みPlanを削除する。
    tf_test show -json runtime.tfplan | dc exec -T floci python3 -c 'import json,sys; p=json.load(sys.stdin); sys.exit(any("delete" in r["change"]["actions"] for r in p.get("resource_changes",[])))' || { die 'Plan contains deletion/replacement or inspection failed.'; exit 1; }
    confirm '表示されたPlanを適用しますか？' || exit 1
    tf_test apply -input=false runtime.tfplan
    rm -f "$TFDIR/runtime.tfplan"
    ;;

  # 再Plan：実リソースとの差分を確認する。Terraformの終了コード0（差分なし）・1（エラー）・2（差分あり）をそのまま返す。
  check)
    require_existing
    rc=0
    tf_test plan -input=false -detailed-exitcode || rc=$?
    printf 'Plan exit code: %s\n' "$rc"
    exit "$rc"
    ;;

  # 初回Bootstrap：新規構築時だけ許可し、先に必要となるジョブ用S3/SQS等とDB Secretを対象にPlanを生成する。
  bootstrap)
    [[ "${MUSICFLOWS_NEW_SETUP:-}" == yes && ! -e "$TFDIR/terraform.tfstate" ]] || { die 'Bootstrap is restricted to a fresh setup.'; exit 1; }
    tf_test plan -input=false -target=module.job_messaging -target='module.runtime[0].aws_secretsmanager_secret.db' -out=bootstrap.tfplan

    # Bootstrap Planの内容と削除の有無を確認し、承認後に適用する。適用済みのPlanは削除する。
    tf_test show bootstrap.tfplan
    tf_test show -json bootstrap.tfplan | dc exec -T floci python3 -c 'import json,sys; p=json.load(sys.stdin); sys.exit(any("delete" in r["change"]["actions"] for r in p.get("resource_changes",[])))'
    confirm '初回Bootstrap Planを適用しますか？' || exit 1
    tf_test apply -input=false bootstrap.tfplan
    rm -f "$TFDIR/bootstrap.tfplan"
    ;;
  *) die 'Usage: terraform.sh sync|init|validate|plan|apply|check|output|bootstrap'; exit 2 ;;
esac
