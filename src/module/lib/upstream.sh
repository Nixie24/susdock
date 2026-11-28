#!/system/bin/sh

# Required variables from common.sh
[ -n "${UPSTREAM_API:-}" ] || {
    log ERROR "UPSTREAM_API not defined"
    return 1
}
[ -n "${UPSTREAM_VERSION_FILE:-}" ] || {
    log ERROR "UPSTREAM_VERSION_FILE not defined"
    return 1
}

# Upstream error codes.
US_ERR_HTTP=6
US_ERR_PARSE=7
US_ERR_NOFILE=3

# Resolve the upstream release tuple for this device: "<tag>|<sha256>|<url>".
# Used by the install-time auto download, where no WebUI is available to parse
# the JSON. GitHub returns the release with a nested "author"/"uploader" object
# inside every asset, so the JSON cannot be split on '{' (that would truncate
# each asset right after its "name" and hide digest/browser_download_url).
# Instead: flatten the document, locate the exact asset name, then keep only
# the text up to the NEXT "name": field, i.e. exactly this asset's fields.
# Usage: resolve_device_asset
resolve_device_asset() {
    _da_av=$(android_kernel_version 2> /dev/null)
    [ -n "$_da_av" ] || _da_av=$(android_version 2> /dev/null)
    _da_av=${_da_av%%.*}
    _da_kv=$(kernel_version 2> /dev/null)
    _da_name="susfs_guard_lkm-android${_da_av}-${_da_kv}.ko"

    _da_json="${DATA_DIR}/release.$$.json"
    mkdir -p "$DATA_DIR" 2> /dev/null

    # Direct API access and asset downloads fail on networks that block
    # GitHub. ghfast.top proxies api.github.com as well, so when a mirror
    # prefix is configured, fetch the API through it too. Without a mirror
    # this stays the plain official URL.
    _da_api="$UPSTREAM_API"
    case "$UPSTREAM_API" in
        https://api.github.com/*)
            [ -n "$UPSTREAM_MIRROR" ] && _da_api="${UPSTREAM_MIRROR}${UPSTREAM_API}"
            ;;
    esac

    download "$_da_api" "$_da_json" || {
        log ERROR "failed to fetch release info"
        rm -f "$_da_json"
        return "$US_ERR_HTTP"
    }

    _da_flat=$(tr -d '\n' < "$_da_json" | sed 's/":[[:space:]]*"/":"/g')
    _da_tag=$(printf '%s\n' "$_da_flat" | sed -n 's/.*"tag_name":"\([^"]*\)".*/\1/p' | head -n 1)
    rm -f "$_da_json"

    case "$_da_flat" in
        *"\"name\":\"${_da_name}\""*) ;;
        *)
            log ERROR "no asset for android ${_da_av:-unknown} / kernel ${_da_kv:-unknown}: $_da_name"
            return "$US_ERR_PARSE"
            ;;
    esac

    # Shortest prefix cut lands on the first (unique) occurrence of the asset
    # name; longest suffix cut drops everything from the next "name": field,
    # so no field of a neighbouring asset can leak into this segment.
    _da_seg=${_da_flat#*"\"name\":\"${_da_name}\""}
    _da_seg=${_da_seg%%'"name":'*}

    _da_sha=$(printf '%s\n' "$_da_seg" | sed -n 's/.*"digest":"sha256:\([^"]*\)".*/\1/p')
    _da_url=$(printf '%s\n' "$_da_seg" | sed -n 's/.*"browser_download_url":"\([^"]*\)".*/\1/p')
    if [ -z "$_da_sha" ] || [ -z "$_da_url" ] || [ -z "$_da_tag" ]; then
        log ERROR "incomplete release asset: $_da_name"
        return "$US_ERR_PARSE"
    fi

    printf '%s|%s|%s\n' "$_da_tag" "$_da_sha" "$_da_url"
    return 0
}

# Download the release JSON and print it verbatim.
# The WebUI parses it with JSON.parse. Keeping the shell out of the JSON
# avoids the fragile grep/awk parsing this module used to do: minified
# bodies, error pages and SELinux read failures all looked like
# "cannot parse tag_name".
# Usage: release_json
release_json() {
    # Do not name this _tmp: download() reuses _tmp for its own scratch file
    # and would overwrite the path before cat runs.
    _json_file="${DATA_DIR}/release.$$.json"
    mkdir -p "$DATA_DIR" 2> /dev/null

    # Normal paths below delete the file; the trap also covers a signal or an
    # early exit so the release JSON never stays behind.
    trap 'rm -f "$_json_file"' EXIT HUP INT TERM

    download "$UPSTREAM_API" "$_json_file" || {
        log ERROR "failed to fetch release info"
        rm -f "$_json_file"
        return "$US_ERR_HTTP"
    }

    cat "$_json_file"
    _json_rc=$?
    rm -f "$_json_file"
    return "$_json_rc"
}

# Get local version from config file
# Usage: get_local_version
# Outputs version to stdout
get_local_version() {
    [ -f "$UPSTREAM_VERSION_FILE" ] || {
        log ERROR "local version file not found: $UPSTREAM_VERSION_FILE"
        return "$US_ERR_NOFILE"
    }

    _local_ver=$(tr -d '[:space:]' < "$UPSTREAM_VERSION_FILE" 2> /dev/null)
    [ -n "$_local_ver" ] || {
        log ERROR "local version file is empty"
        return "$US_ERR_NOFILE"
    }

    echo "$_local_ver"
    return 0
}
