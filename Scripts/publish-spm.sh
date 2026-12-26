#!/bin/bash
#
# Publishes a released FFmpegBuild version to FFmpegBuild-SPM, the package that downloads ZIPs instead of
# this repository's binary history (#20).
#
#   Scripts/publish-spm.sh 4.4.0            # build, upload, verify, tag
#   Scripts/publish-spm.sh 4.4.0 --dry-run  # build and compare only, nothing leaves this machine
#
# Run it after `gh release create`. The order matters: the manifest carries the checksum of every ZIP, so
# the ZIPs go up first, and once the package is tagged they are never replaced.
set -euo pipefail
# ZIP entries carry local time, so another time zone would give the same release other checksums.
export TZ=UTC

usage() { echo "usage: Scripts/publish-spm.sh <version> [--dry-run]" >&2; exit 2; }
version=${1:-}
dry_run=${2:-}
[ -n "$version" ] && [ $# -le 2 ] || usage
case "$dry_run" in ""|--dry-run) ;; *) usage ;; esac
owner=superuser404notfound
source_url="https://github.com/$owner/FFmpegBuild"
spm_url="https://github.com/$owner/FFmpegBuild-SPM"
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/ffmpegbuild-spm.XXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$root"

# A local tag can be stale or was never fetched, and the ZIPs have to belong to the public release.
published=$(git ls-remote "$source_url" "refs/tags/$version" "refs/tags/$version^{}" | tail -1 | cut -f1)
if [ -z "$published" ] || [ "$published" != "$(git rev-parse -q --verify "refs/tags/$version^{commit}")" ]; then
  echo "Tag $version here is not the one on GitHub, run git fetch --tags" >&2
  exit 1
fi

swift Scripts/package-release.swift "$version" "$work/dist"

# Every ZIP has to unpack to exactly what the tag holds, symlinks and file modes included.
mkdir "$work/tag" "$work/unzipped"
git archive "$version" Sources | tar -x -C "$work/tag"
for zip in "$work"/dist/assets/*.zip; do
  ditto -x -k "$zip" "$work/unzipped"
done
rm -rf "$work/tag/Sources/AetherFFmpegBuild"
list() { (cd "$1" && find . \( -type f -o -type l \) -print0 | sort -z | xargs -0 stat -f '%N %Sp %Y') ; }
diff <(list "$work/tag/Sources") <(list "$work/unzipped")
diff -r --no-dereference "$work/tag/Sources" "$work/unzipped"
echo "ZIPs match the tag"
du -sh "$work/dist/assets"
[ "$dry_run" = "--dry-run" ] && exit 0

spm_tags=$(git ls-remote --tags --refs "$spm_url" | sed 's#.*refs/tags/##')
if grep -qxF "$version" <<<"$spm_tags"; then
  echo "FFmpegBuild-SPM already has $version" >&2
  exit 1
fi

# Uploads only what is missing, so a run after a dropped connection carries on. A dropped upload can leave
# an asset that is not in the state "uploaded", and only that kind is what --clobber replaces here.
uploaded=$(gh release view "$version" -R "$owner/FFmpegBuild" --json assets -q '.assets[]|select(.state=="uploaded")|.name')
for zip in "$work"/dist/assets/*.zip; do
  grep -qxF "$(basename "$zip")" <<<"$uploaded" || gh release upload "$version" "$zip" --clobber -R "$owner/FFmpegBuild"
done
mkdir "$work/published"
gh release download "$version" -R "$owner/FFmpegBuild" -p '*.xcframework.zip' -D "$work/published"
diff -r "$work/dist/assets" "$work/published"
echo "Uploaded ZIPs match"

git clone -q "$spm_url" "$work/spm"
cd "$work/spm"
git ls-files -z | xargs -0 rm -f
cp -R "$work/dist/package/." .
# Downloads the ZIPs the way a consumer does and checks them against the manifest.
swift package --scratch-path "$work/scratch" --cache-path "$work/cache" resolve
git add -A
git commit -q -m "FFmpegBuild $version"
git tag "$version"
# A fix for an older line gets its tag, but main stays on the newest version.
newest=$(printf '%s\n' $spm_tags "$version" | sort -V | tail -1)
if [ "$newest" = "$version" ]; then
  git push -q --atomic origin HEAD:refs/heads/main "refs/tags/$version"
else
  git push -q origin "refs/tags/$version"
fi
echo "Published FFmpegBuild-SPM $version"
