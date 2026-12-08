#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
if [[ -n "$(git status --porcelain --untracked-files=normal)" ]]; then
    print -u2 'Please commit source changes before packaging.'
    exit 1
fi
mkdir -p dist
task_archive="$PWD/dist/Liuyin-source-0.1.0.zip"
git archive --format=zip --prefix=Liuyin/ --output="$task_archive" HEAD
(cd dist && shasum -a 256 Liuyin-source-0.1.0.zip > Liuyin-source-0.1.0.zip.sha256)
printf '%s\n' "$task_archive"
