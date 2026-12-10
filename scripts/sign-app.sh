#!/usr/bin/env bash
# Подписывает SinMinions.app. Аргумент — путь к бандлу.
#
# SIGN_IDENTITY — SHA-1 сертификата «SinMinions Signing» в связке ключей; без него — ad-hoc.
# REQUIRE_IDENTITY=1 — подпись ad-hoc запрещена (релиз): без сертификата скрипт падает.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:?путь к SinMinions.app}"

IDENTITY="${SIGN_IDENTITY:--}"
if [ "$IDENTITY" = "-" ] && [ "${REQUIRE_IDENTITY:-}" = "1" ]; then
  echo "Релизу нужна подпись сертификатом: SIGN_IDENTITY не задан" >&2
  exit 1
fi

# В синхронизируемых папках (iCloud/Documents) на файлах висят xattr, и codesign на них падает.
xattr -cr "$APP"
codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP"
codesign --verify --verbose "$APP"

if [ "$IDENTITY" = "-" ]; then
  echo "Подпись ad-hoc"
  exit 0
fi

if ! codesign -d -r- "$APP" 2>&1 | grep -q "certificate leaf"; then
  echo "Подпись не привязана к сертификату" >&2
  exit 1
fi

# Проверка подписи тем же требованием, что применяет апдейтер приложения (SigningIdentity).
# Отпечаток берём у сертификата, которым подписывали, и сверяем со списком в исходниках:
# сборка, подписанная сертификатом вне списка, не должна уехать в релиз — её отвергнут установленные версии.
ALLOWED="Sources/SinMinionsCore/SigningIdentity.swift"
LEAF="$(security find-certificate -c "SinMinions Signing" -Z 2>/dev/null | awk '/SHA-1/ {print $NF; exit}')"
if [ -z "$LEAF" ]; then
  echo "Сертификат «SinMinions Signing» не найден в связке ключей" >&2
  exit 1
fi
if ! grep -q "\"$LEAF\"" "$ALLOWED"; then
  echo "Отпечаток $LEAF отсутствует в SigningIdentity.leafHashes ($ALLOWED)." >&2
  echo "Выпустите переходную версию с двумя отпечатками — иначе обновление не установится." >&2
  exit 1
fi
codesign --verify --strict "-R=certificate leaf = H\"$LEAF\"" "$APP"
echo "Подпись сертификатом $LEAF"
