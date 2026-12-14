#!/bin/bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
    printf 'YURA-Core.app must be built on macOS.\n' >&2
    exit 1
fi

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
build_dir="$root_dir/build"
web_dir="$root_dir/web"
workspace_app="$build_dir/YURA-Core.app"
mkdir -p "$build_dir"

if [[ "${YURA_BUILD_LOCK_HELD:-}" != 1 ]]; then
    # Keep the lock file in place so waiting builds always share the same lock.
    exec /usr/bin/lockf -k "$build_dir/.package.lock" \
        /usr/bin/env YURA_BUILD_LOCK_HELD=1 /bin/bash "$root_dir/scripts/build-app.sh"
fi

command -v node >/dev/null && command -v npm >/dev/null || {
    printf 'Node.js and npm are required to build the YURA Core interface.\n' >&2
    exit 1
}
/usr/bin/xcrun --sdk macosx --find swiftc >/dev/null

product_dir="$build_dir"
ancestor="$root_dir"
while [[ "$ancestor" != / ]]; do
    if /usr/bin/xattr -p com.apple.file-provider-domain-id "$ancestor" >/dev/null 2>&1; then
        checkout_id="$(printf '%s' "$root_dir" | /usr/bin/shasum -a 256 | cut -c 1-16)"
        product_dir="$HOME/Library/Caches/org.yuracore.desktop/$checkout_id"
        mkdir -p "$product_dir"
        break
    fi
    ancestor="$(dirname "$ancestor")"
done
app="$product_dir/YURA-Core.app"

(
    cd "$web_dir"
    dependency_stamp="node_modules/.yura-dependencies"
    node_runtime="$(node -p '[process.version, process.platform, process.arch].join(" ")')"
    npm_version="$(npm --version)"
    package_hashes="$(/usr/bin/shasum -a 256 package.json package-lock.json)"
    dependency_key="$node_runtime npm $npm_version"$'\n'"$package_hashes"
    current_key=""
    if [[ -f "$dependency_stamp" ]]; then
        current_key="$(cat "$dependency_stamp")"
    fi
    if [[ "$current_key" != "$dependency_key" || ! -f node_modules/.package-lock.json ]]; then
        npm ci --include=dev --cache "$web_dir/.npm-cache" --no-audit --no-fund
        printf '%s\n' "$dependency_key" > "$dependency_stamp"
    fi
    npm run build
)

if [[ ! -f "$web_dir/dist/index.html" ]]; then
    printf 'The web build did not generate web/dist/index.html.\n' >&2
    exit 1
fi

sources=("$root_dir"/Sources/YURACore/*.swift)
if [[ ! -f "${sources[0]}" ]]; then
    printf 'No Swift sources found in Sources/YURACore.\n' >&2
    exit 1
fi

# macOS file providers can add Finder metadata to any app bundle created inside
# a synced Documents folder. Assemble and sign the bundle in a local temp folder.
staging="$(mktemp -d "${TMPDIR:-/tmp}/yura-core-package.XXXXXX")"
staged_app="$staging/YURA-Core.app"
previous_app="$staging/previous.app"
previous_workspace_app="$staging/previous-workspace-app"

cleanup() {
    if [[ -e "$previous_app" && ! -e "$app" ]] && ! mv "$previous_app" "$app"; then
        printf 'Previous build is preserved at %s\n' "$previous_app" >&2
        return 1
    fi
    if [[ -e "$previous_workspace_app" && ! -e "$workspace_app" ]] && ! mv "$previous_workspace_app" "$workspace_app"; then
        printf 'Previous workspace build is preserved at %s\n' "$previous_workspace_app" >&2
        return 1
    fi
    rm -rf "$staging"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

contents="$staged_app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
/usr/bin/plutil -lint "$root_dir/packaging/Info.plist"
cp "$root_dir/packaging/Info.plist" "$contents/Info.plist"
/usr/bin/ditto "$web_dir/dist" "$contents/Resources/web"
if [[ -d "$root_dir/config" ]]; then
    mkdir -p "$contents/Resources/config"
    cp "$root_dir"/config/*.example.json "$contents/Resources/config/"
fi
/usr/bin/xcrun --sdk macosx swift -module-cache-path "$build_dir/.module-cache" \
    "$root_dir/packaging/generate-icon.swift" "$staging/YURACore.iconset"
/usr/bin/iconutil --convert icns --output "$contents/Resources/YURACore.icns" "$staging/YURACore.iconset"

/usr/bin/xcrun --sdk macosx swiftc \
    -target "$(uname -m)-apple-macos14.0" -O -parse-as-library \
    -module-name YURACore -module-cache-path "$build_dir/.module-cache" \
    -framework Foundation -framework AppKit -framework WebKit -framework ServiceManagement \
    "${sources[@]}" -o "$contents/MacOS/YURACore"

/usr/bin/xattr -cr "$staged_app"
/usr/bin/codesign --force --sign - --timestamp=none "$staged_app"
/usr/bin/codesign --verify --strict --verbose=2 "$staged_app"

if [[ -e "$app" ]]; then
    mv "$app" "$previous_app"
fi
mv "$staged_app" "$app"
/usr/bin/codesign --verify --strict "$app"

if [[ "$app" != "$workspace_app" ]]; then
    # A symlink keeps the normal project path usable without resyncing the bundle.
    if [[ ! -L "$workspace_app" || "$(readlink "$workspace_app")" != "$app" ]]; then
        if [[ -e "$workspace_app" || -L "$workspace_app" ]]; then
            mv "$workspace_app" "$previous_workspace_app"
        fi
        ln -s "$app" "$workspace_app"
    fi
    /usr/bin/codesign --verify --strict "$workspace_app"
    printf 'Signed bundle stored locally at %s because the workspace is managed by a file provider.\n' "$app"
fi
printf 'Built %s\n' "$workspace_app"
