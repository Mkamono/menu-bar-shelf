#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
repo="Mkamono/menu-bar-shelf"
app="Menu Bar Shelf.app"
mode=${1:---dry-run}
current=$(awk -F'"' '/^version = / {print $2}' mise.example.toml)
version=${2:-$current}
tag="v$version"
file="MenuBarShelf-$version-arm64.zip"
commit=$(git rev-parse HEAD)
fail() { echo "$*" >&2; exit 1; }

[[ $# -le 2 && $version =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail "Expected X.Y.Z"
case "$mode" in
  --dry-run) ;;
  --publish)
    [[ $(git branch --show-current) == main ]] || fail "Switch to main"
    ;;
  --hosted)
    [[ ${GITHUB_EVENT_NAME:-} == workflow_dispatch && ${GITHUB_REF:-} == "refs/tags/$tag" ]] || fail "Expected manual tag dispatch"
    ;;
  *) fail "Usage: scripts/release.sh [--dry-run [X.Y.Z] | --publish X.Y.Z]" ;;
esac

check_source() {
  [[ $(git rev-parse HEAD) == "$commit" && -z $(git status --porcelain -uno) ]] || fail "Commit tracked changes first"
  [[ $(git ls-remote origin refs/heads/main | cut -f1) == "$commit" ]] || fail "HEAD must match origin/main"
}
if [[ $mode != --dry-run ]]; then
  [[ $(git remote get-url --push origin) =~ ^(https://github.com/|git@github.com:)$repo(\.git)?$ ]] || fail "Unexpected origin"
  check_source
  [[ $(printf '%s\n' "$version" "$current" | sort -V | head -1) == "$current" && $version != "$current" ]] || fail "Choose a version newer than $current"
  if [[ $mode == --publish ]]; then
    gh api "repos/$repo" --jq '.permissions.push' | grep -qx true || fail "GitHub write access required"
  fi
  refs=$(git ls-remote origin "refs/tags/$tag")
  if [[ $mode == --publish ]]; then
    [[ -z $refs ]] || fail "Tag already exists"
  else
    [[ -n $refs ]] || fail "Missing remote tag"
  fi
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "Building $repo $tag from $commit"
git archive "$commit" | tar -x -C "$tmp"
(
  cd "$tmp"
  bash scripts/test.sh
  VERSION="$version" bash scripts/build-app.sh
  ditto -c -k --norsrc --keepParent "dist/$app" "$file"
  shasum -a 256 "$file" > "$file.sha256"
  ditto -x -k "$file" unpacked
  codesign --verify --strict "unpacked/$app"
  lipo "unpacked/$app/Contents/MacOS/MenuBarShelf" -verify_arch arm64
  [[ $(plutil -extract CFBundleShortVersionString raw "unpacked/$app/Contents/Info.plist") == "$version" ]]
  cat "$file.sha256"
  hash=$(awk '{print $1}' "$file.sha256")
  sed -e "s/^version = .*/version = \"$version\"/" -e "s/^sha256 = .*/sha256 = \"$hash\"/" mise.example.toml > next.toml
  grep -Fxq "version = \"$version\"" next.toml
  grep -Fxq "sha256 = \"$hash\"" next.toml
)
if [[ $mode == --dry-run ]]; then echo "Dry run complete. Nothing published."; exit 0; fi
check_source
if [[ $mode == --publish ]]; then
  git push origin "$commit:refs/tags/$tag"
fi
gh release create "$tag" "$tmp/$file" "$tmp/$file.sha256" --repo "$repo" --verify-tag --title "$tag" --generate-notes
gh release download "$tag" --repo "$repo" --dir "$tmp/download" --pattern "$file*"
(
  cd "$tmp/download"
  cmp "$file.sha256" "../$file.sha256"
  shasum -a 256 -c "$file.sha256"
)
check_source
cp "$tmp/next.toml" mise.example.toml
git commit --only -m "Update mise.example.toml for $tag" -- mise.example.toml
git push origin HEAD:main
cat "$tmp/$file.sha256"
