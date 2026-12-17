# Menu Bar Shelf の開発とリリース

リポジトリのルートで実行します。ビルド直後のアプリと公開 ZIP の中のアプリは ad-hoc 署名です。

## 開発

```sh
./scripts/test.sh
./scripts/build-app.sh
./scripts/test-panel.sh
open "dist/Menu Bar Shelf.app"
```

`test-panel.sh` はログイン中の GUI セッションで実行します。`"dist/Menu Bar Shelf.app/Contents/MacOS/MenuBarShelf" --check` は権限状態と項目数を標準出力に表示して終了します。アプリ名や項目名は記録しません。

## リリース

公開後はタグや配布ファイルを差し替えられません。配布物の修正はバージョンを上げて公開します。

Apple Silicon の Mac で GitHub CLI にログインし、main に変更を push して CI を確認します。公開には `mise.example.toml` より新しいバージョンを指定します。

```sh
scripts/release.sh --dry-run
scripts/release.sh --publish X.Y.Z  # 実際のバージョンに置き換える
```

コミット済みの HEAD を一時ディレクトリでテスト、ビルドし、ZIP を展開して署名、arm64、バージョンを検証します。未追跡ファイルは含みません。公開時はリモートの main と一致し、追跡ファイルに変更がない状態で実行します。スクリプトがタグと GitHub Release を作成し、再取得した ZIP の SHA-256 を照合して `mise.example.toml` を main に反映します。

Mac が使えない場合は、最新の main から次の手順で GitHub ホストのランナーを使います。タグの push だけでは公開されません。

```sh
tag=vX.Y.Z
git push origin "HEAD:refs/tags/$tag"
gh workflow run release.yml --ref "$tag"
```

同じ版を両方から公開しないでください。失敗した場合はタグ、Release、配布ファイル、`mise.example.toml` の順に確認し、完了した処理を繰り返さずに残りを復旧します。
