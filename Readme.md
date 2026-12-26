# MusicflowsApp

React / Spring Boot / PostgreSQL / Floci を用いた音楽制作アプリの開発リポジトリです。

## 開発環境

標準環境は Terraform 管理の `docker-compose.yml` です。Compose Project 名は `music-app-terraform-test`。新規構築・日常開発を対象とし、旧 Shell 環境のデータは移行しません。

- [環境構築手順書](doc/開発環境/環境構築手順書.md)
- [動作確認手順書](doc/開発環境/動作確認手順書.md)
- [トラブルシューティング](doc/開発環境/トラブルシューティング.md)
- [削除保留一覧](doc/開発環境/削除保留一覧.md)
- [Issue #39 回帰確認・検証記録](doc/開発環境/Issue39回帰確認.md)
- [コンテナ構成](doc/コンテナ構成/Readme.md)

## クイックスタート

Docker Engine / Compose v2、Bash、Git、curl、flock が必要です。WSL/Linux のリポジトリルートで実行してください。Java、Node.js、Terraform、AWS CLI、Python はコンテナ内で利用します。

初めて構築する場合は、[環境構築手順書の共通準備・状態確認](doc/開発環境/環境構築手順書.md) に従い、新規構築可能な状態であることを確認してから実行してください。

```bash
# 初回の空環境でのみ、一括構築を行う。
set +eu
bash scripts/local/setup.sh
echo "STEP_EXIT=$?"
```

構築済み環境ではsetup.shを再実行せず、初回と同じDBパスワードで日常の起動手順を実施してください。Issue #39の工程別回帰確認を行う場合は [専用手順](https://github.com/FujiJPProject/MusicflowsDocument/issues/39) を使用し、一括構築と重複実行しないでください。

日常開発（Lambdaモード）:

```bash
# 標準環境を起動する。
set +eu
bash scripts/local/start.sh all
```

起動成功を確認してから基本疎通を確認する。

```bash
bash scripts/local/check.sh
```

作業終了時は新規ジョブ登録を停止し、処理完了を確認してからコンテナのみ停止する。

```bash
bash scripts/local/stop.sh
```

Local Workerへの切替も含め、その他の起動・更新操作は環境構築手順書を参照してください。

Frontend: http://localhost:5174/  
Backend: http://localhost:8081/api/health  
Floci: http://localhost:4567/  

診断画面: /dev/db-test、/auth-test、/jobtest（有効時のみ）。CloudFront URL は check.sh で表示されます。

## 注意事項

- `docker compose down -v`、`terraform destroy`、Volume prune、State の削除を通常の復旧手順にしない。
- Lambda と Local Worker は同時に稼働させない。切替は worker-mode.sh を使う。
- Terraform Apply は Plan を確認してから実行する。
- AWS 実機での Terraform 管理は MusicflowInfra 側。ローカルの State や資格情報を共有しない。
