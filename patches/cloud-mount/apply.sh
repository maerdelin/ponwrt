#!/usr/bin/env bash
# Apply the PonWrt cloud-mount package patches to the installed feeds.
#
# Usage: apply.sh <openwrt build root>
#
# Runs after "./scripts/feeds update -a" and "./scripts/feeds install -a"
# and before the configuration is generated. Every patch is pre-checked
# with "git apply --check"; a patch that neither applies nor is already
# applied stops the build. Nothing is skipped silently.
set -euo pipefail

root="${1:?usage: apply.sh <openwrt build root>}"
patch_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
packages_commit="1b1c520da8b5249c6c902e42bf6685c21c5e4d55"

cd "$root"

fail() {
	echo "ERROR: $*" >&2
	exit 1
}

# Exactly one line equal to $2 in file $1.
require_line() {
	local file="$1" line="$2" count
	test -f "$file" || fail "missing $file"
	count="$(grep -cxF -- "$line" "$file" || true)"
	[ "$count" = 1 ] || fail "expected one line '$line' in $file, found $count"
}

# No line containing $2 in file $1.
forbid_text() {
	local file="$1" text="$2"
	test -f "$file" || fail "missing $file"
	if grep -qF -- "$text" "$file"; then
		fail "unexpected '$text' in $file"
	fi
}

apply_patch() {
	local feed="$1" name="$2"
	local repo="feeds/$feed" patch="$patch_dir/$name"

	test -s "$patch" || fail "missing patch $patch"
	git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || fail "$repo is not a git checkout"

	if git -C "$repo" apply --check "$patch" 2>/dev/null; then
		git -C "$repo" apply "$patch"
		echo "APPLIED  $name -> $repo"
	elif git -C "$repo" apply --reverse --check "$patch" 2>/dev/null; then
		echo "PRESENT  $name -> $repo (already applied)"
	else
		echo "FAILED   $name -> $repo" >&2
		git -C "$repo" apply --check "$patch" || true
		fail "$name does not match $repo"
	fi
}

echo "========== Cloud mount package patches =========="

# Baseline: the pinned packages feed and the installed package links.
test "$(git -C feeds/packages rev-parse HEAD)" = "$packages_commit" \
	|| fail "feeds/packages is not at $packages_commit"
echo "feeds/packages: $packages_commit"
echo "feeds/luci:     $(git -C feeds/luci rev-parse HEAD)"
for pkg in packages/rclone packages/rclone-webui-react packages/rclone-ng luci/luci-app-rclone; do
	test -f "package/feeds/$pkg/Makefile" || fail "missing package/feeds/$pkg/Makefile"
done

apply_patch packages 001-rclone-webui-remote-path.patch
apply_patch packages 002-rclone-service-mount-permissions.patch
apply_patch luci 003-luci-app-rclone-apk-detection.patch

echo "========== Verify patched sources =========="

webui=feeds/packages/net/rclone-webui-react
require_line "$webui/Makefile" 'PKG_VERSION:=2.0.5'
require_line "$webui/Makefile" 'PKG_RELEASE:=2'
require_line "$webui/Makefile" 'PKG_HASH:=afd6836ecc5c5a1161e25cb0633c1167eb5933bb5069545680d69fcba635f011'
require_line "$webui/Makefile" '	perl $(CURDIR)/files/fix-mount-dialog.pl $(PKG_BUILD_DIR)/build'
test -s "$webui/files/fix-mount-dialog.pl" || fail "missing $webui/files/fix-mount-dialog.pl"
perl -c "$webui/files/fix-mount-dialog.pl"

rclone=feeds/packages/net/rclone
require_line "$rclone/Makefile" 'PKG_VERSION:=1.76.0'
require_line "$rclone/Makefile" 'PKG_RELEASE:=2'
sh -n "$rclone/files/rclone.init"
forbid_text "$rclone/files/rclone.init" 'procd_set_param user'
forbid_text "$rclone/files/rclone.init" 'procd_set_param group'
require_line "$rclone/files/rclone.init" '	if [ "$password" = "admin" ]; then'
require_line "$rclone/files/rclone.init" '	procd_append_param command "--rc-allow-origin=*"'

luci_app=feeds/luci/applications/luci-app-rclone
require_line "$luci_app/Makefile" 'PKG_VERSION:=1.4.1'
require_line "$luci_app/Makefile" 'PKG_RELEASE:=5'
forbid_text "$luci_app/luasrc/model/cbi/rclone.lua" "require('luci.model.ipkg')"

echo "Cloud mount package patches OK."
