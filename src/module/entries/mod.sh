#!/system/bin/sh

# Mod error codes
MOD_ERR_CHECK=1
MOD_ERR_DOWNLOAD=2
MOD_ERR_HASH=3
MOD_ERR_WRITE=4

# Install the kernel module driver from an upstream release tuple (takes effect
# after reboot). Downloads the .ko, verifies the sha256, records the installed
# version and sets the reboot flag. The WebUI parses the release JSON, picks the
# KMI-matching asset and passes version / url / sha256 here, so the shell never
# has to understand JSON itself. This is the install path: on a fresh install
# nothing is on disk yet, the driver has to be downloaded before boot.
# Usage: mod_install <version> <url> <sha256>
# Returns 0 on success, non-zero on failure
mod_install() {
    _in_ver="${1:-}"
    _in_url="${2:-}"
    _in_sha="${3:-}"

    [ -n "$_in_ver" ] && [ -n "$_in_url" ] && [ -n "$_in_sha" ] || {
        log ERROR "usage: mod install <version> <url> <sha256>"
        return "$MOD_ERR_CHECK"
    }

    case "$_in_url" in
        https://?*) ;;
        *)
            log ERROR "invalid download url: $_in_url"
            return "$MOD_ERR_CHECK"
            ;;
    esac

    # The WebUI applies the mirror prefix in JS (upstream.ts withMirror());
    # the install-time bootstrap has no JS in front of it, so apply the same
    # rule here: only github.com asset URLs get the prefix.
    case "$_in_url" in
        https://github.com/*)
            [ -n "$UPSTREAM_MIRROR" ] && _in_url="${UPSTREAM_MIRROR}${_in_url}"
            ;;
    esac

    # Accept upper case from callers, compare in lower case like sha256sum.
    _in_sha=$(printf '%s' "$_in_sha" | tr '[:upper:]' '[:lower:]')
    case "$_in_sha" in
        *[!0-9a-f]*)
            log ERROR "invalid sha256"
            return "$MOD_ERR_HASH"
            ;;
    esac
    [ "${#_in_sha}" -eq 64 ] || {
        log ERROR "invalid sha256"
        return "$MOD_ERR_HASH"
    }

    mkdir -p "$MOD_DIR" 2> /dev/null || {
        log ERROR "cannot create mod dir: $MOD_DIR"
        return "$MOD_ERR_WRITE"
    }

    download "$_in_url" "$UPSTREAM_LOCAL_TARGET" || {
        log ERROR "download failed"
        return "$MOD_ERR_DOWNLOAD"
    }

    chmod 644 "$UPSTREAM_LOCAL_TARGET" || {
        log ERROR "cannot chmod $UPSTREAM_LOCAL_TARGET"
        return "$MOD_ERR_WRITE"
    }

    _in_actual=$(sha256sum "$UPSTREAM_LOCAL_TARGET" 2> /dev/null | awk '{print $1}')
    [ "$_in_actual" = "$_in_sha" ] || {
        log ERROR "sha256 mismatch: expected=$_in_sha actual=$_in_actual"
        return "$MOD_ERR_HASH"
    }

    echo "$_in_ver" > "$UPSTREAM_VERSION_FILE" || {
        log ERROR "cannot write version file"
        return "$MOD_ERR_WRITE"
    }

    touch "$REBOOT_FLAG" 2> /dev/null || {
        log ERROR "cannot create reboot flag"
        return "$MOD_ERR_WRITE"
    }

    # 开关开启时同步副本，否则 post-fs-data.d 里还是上一版脚本。
    # 失败只记一条警告：驱动已经装好，不能因此让安装整体失败。
    if autoload_enabled; then
        autoload_enable || log WARN "failed to refresh autoload script"
    fi

    log INFO "install completed: $_in_ver (reboot to take effect)"
    return 0
}

# Install an update from an explicitly resolved upstream tuple (takes effect after
# reboot). Kept as an alias of mod_install for the WebUI update flow; the forced
# download path calls mod_install directly.
# Usage: mod_update <version> <url> <sha256>
# Returns 0 on success, non-zero on failure
mod_update() {
    mod_install "$@"
}

# Install the driver matching this device from the latest upstream release.
# This is the install-time path used by customize.sh: a freshly installed module
# has no .ko on disk, so fetch it right away instead of waiting for the WebUI.
# The KMI is chosen from the running kernel (GKI branch + kernel version).
# Usage: mod_bootstrap
# Returns 0 on success, non-zero on failure
mod_bootstrap() {
    if [ -f "$UPSTREAM_LOCAL_TARGET" ]; then
        log INFO "driver already installed, skip auto download"
        return 0
    fi

    _bs_tuple=$(resolve_device_asset) || {
        log ERROR "cannot resolve driver for this device"
        return "$MOD_ERR_CHECK"
    }

    IFS='|' read -r _bs_ver _bs_sha _bs_url << EOF
$_bs_tuple
EOF

    mod_install "$_bs_ver" "$_bs_url" "$_bs_sha"
}

# Get local installed version
# Usage: mod_version
# Outputs version to stdout
mod_version() {
    get_local_version
}

# Clear reboot-required marker
# Usage: mod_clear_reboot
# Returns 0 on success, non-zero on failure
mod_clear_reboot() {
    rm -f "$REBOOT_FLAG" || {
        log ERROR "cannot remove reboot flag"
        return 1
    }
    log INFO "reboot flag cleared"
    return 0
}

# Print the effective update source. The setting itself lives in the WebUI
# (localStorage) and reaches the module through UPSTREAM_API / UPSTREAM_MIRROR.
# Usage: mod_upstream
mod_upstream() {
    printf 'upstream=%s\n' "$UPSTREAM_API"
    printf 'mirror=%s\n' "$UPSTREAM_MIRROR"
    printf 'official=%s\n' "$UPSTREAM_API_OFFICIAL"
    return 0
}

# Toggle boot-time autoload. With no argument, print the current state.
# Usage: mod_autoload [on|off]
mod_autoload() {
    _mode="${1:-}"

    case "$_mode" in
        "")
            if autoload_enabled; then
                echo "enabled=true"
            else
                echo "enabled=false"
            fi
            return 0
            ;;
        on)
            autoload_enable || return "$MOD_ERR_WRITE"
            echo "enabled=true"
            return 0
            ;;
        off)
            autoload_disable || return "$MOD_ERR_WRITE"
            echo "enabled=false"
            return 0
            ;;
        *)
            log ERROR "invalid autoload mode: $_mode"
            return 1
            ;;
    esac
}

# Dispatch mod subcommands
# Usage: mod_dispatch <subcommand> [args...]
mod_dispatch() {
    _sub="${1:-}"
    [ -n "$_sub" ] && shift
    case "$_sub" in
        release) release_json "$@" ;;
        update) mod_update "$@" ;;
        install) mod_install "$@" ;;
        bootstrap) mod_bootstrap "$@" ;;
        version) mod_version "$@" ;;
        clear-reboot) mod_clear_reboot "$@" ;;
        upstream) mod_upstream "$@" ;;
        autoload) mod_autoload "$@" ;;
        *) err "unknown mod subcommand: ${_sub:-<empty>}" ;;
    esac
}
