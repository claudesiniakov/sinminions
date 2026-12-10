#!/usr/bin/env bash
# Офлайн-подпись релиза: подписывает SinMinions.zip из черновика релиза ключом Ed25519,
# которого нет на GitHub, загружает SinMinions.zip.sig и публикует релиз.
#
#   scripts/sign-release.sh v0.1.58            — показать, что будет подписано
#   scripts/sign-release.sh v0.1.58 --confirm  — подписать и опубликовать
#
# Ключ: $SINMINIONS_UPDATE_KEY (по умолчанию ~/.sinminions-update-key/ed25519.pem).
# Нужны gh (с правом записи в репозиторий), openssl 3, git, python3, unzip.
#
# Подпись ручается за то, что архив собран из кода, который вы выпускаете. Поэтому
# перед подписью скрипт показывает коммит тега и коммиты с прошлого релиза: подписывайте,
# только если это ваши изменения.
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="${1:?тег релиза, например v0.1.58}"
CONFIRM="${2:-}"
REPO="claudesiniakov/sinminions"
KEY="${SINMINIONS_UPDATE_KEY:-$HOME/.sinminions-update-key/ed25519.pem}"
ARCHIVE="SinMinions.zip"

[ -r "$KEY" ] || { echo "Нет ключа $KEY" >&2; exit 1; }

# Открытый ключ из исходников должен совпадать с ключом подписи: иначе подпись не примет приложение.
PUB="$(openssl pkey -in "$KEY" -pubout -outform DER | tail -c 32 | base64)"
if ! grep -q "\"$PUB\"" Sources/SinMinionsCore/UpdateSignature.swift; then
  echo "Открытый ключ $PUB отсутствует в UpdateSignature.publicKeys" >&2
  exit 1
fi

IS_DRAFT="$(gh release view "$TAG" -R "$REPO" --json isDraft -q .isDraft)"
if [ "$IS_DRAFT" != "true" ]; then
  echo "Релиз $TAG не черновик: CI публикует черновик, подпись его открывает." >&2
  echo "Перевыпуск: перезапустите job release — он вернёт релиз в черновики с новым архивом." >&2
  exit 1
fi

git fetch -q --tags origin main
COMMIT="$(git rev-parse "$TAG^{commit}")"
git merge-base --is-ancestor "$COMMIT" origin/main || { echo "Коммит тега $TAG не в main" >&2; exit 1; }
PREVIOUS="$(gh release view -R "$REPO" --json tagName -q .tagName 2>/dev/null || true)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
gh release download "$TAG" -R "$REPO" -p "$ARCHIVE" -p "$ARCHIVE.sha256" -D "$WORK"
(cd "$WORK" && sha256sum -c "$ARCHIVE.sha256")

unzip -p "$WORK/$ARCHIVE" SinMinions.app/Contents/Info.plist > "$WORK/Info.plist"
VERSION="$(python3 -c 'import plistlib,sys; print(plistlib.load(open(sys.argv[1],"rb"))["CFBundleShortVersionString"])' "$WORK/Info.plist")"
[ "$VERSION" = "${TAG#v}" ] || { echo "В архиве версия $VERSION, а тег $TAG" >&2; exit 1; }
# Внутри — только бандл: без абсолютных путей и выходов наверх.
if unzip -Z1 "$WORK/$ARCHIVE" | grep -Ev '^SinMinions\.app/' | grep -q . \
  || unzip -Z1 "$WORK/$ARCHIVE" | grep -q '\.\./'; then
  echo "В архиве есть файлы вне SinMinions.app" >&2
  exit 1
fi

echo "Тег:      $TAG → $COMMIT"
echo "Архив:    $(sha256sum "$WORK/$ARCHIVE" | cut -d' ' -f1)  ($(stat -c %s "$WORK/$ARCHIVE") байт)"
if [ -n "$PREVIOUS" ] && [ "$PREVIOUS" != "$TAG" ]; then
  echo "Коммиты с $PREVIOUS:"
  git log --format='  %h %an  %s' "$PREVIOUS..$COMMIT"
  echo "Изменённые файлы CI и скриптов:"
  git diff --stat "$PREVIOUS..$COMMIT" -- .github scripts | sed 's/^/  /'
fi

if [ "$CONFIRM" != "--confirm" ]; then
  echo
  echo "Проверьте список. Подписать и опубликовать: $0 $TAG --confirm"
  exit 0
fi

openssl pkeyutl -sign -rawin -inkey "$KEY" -in "$WORK/$ARCHIVE" -out "$WORK/raw.sig"
openssl pkeyutl -verify -rawin -inkey "$KEY" -in "$WORK/$ARCHIVE" -sigfile "$WORK/raw.sig" > /dev/null
base64 -w0 "$WORK/raw.sig" > "$WORK/$ARCHIVE.sig"
echo >> "$WORK/$ARCHIVE.sig"

gh release upload "$TAG" -R "$REPO" "$WORK/$ARCHIVE.sig" --clobber
gh release edit "$TAG" -R "$REPO" --draft=false --latest
echo "Опубликован $TAG с офлайн-подписью"
