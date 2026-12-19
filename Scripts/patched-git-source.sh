# The real index and object database are never written during source validation.
git_source_matches_index() {
    local source_dir=$1 untracked
    git -C "$source_dir" -c core.fileMode=true diff --quiet --no-ext-diff --no-textconv --ignore-submodules=none -- ||
        return 1
    untracked="$(git -C "$source_dir" ls-files --others)" || return 1
    [[ -z "$untracked" ]]
}

apply_git_source_patch() {
    git -C "$1" apply "${@:3}" "$2"
}

git_source_patch_prefix() (
    local source_dir=$1 revision=$2 apply_patch=$3 scratch upstream_objects patch_file count=0 matched=-1
    shift 3
    if [[ "$(git -C "$source_dir" --no-replace-objects rev-parse --verify HEAD)" != "$revision" ]]; then
        printf 'Unexpected upstream source revision in %s.\n' "$source_dir" >&2
        return 1
    fi
    upstream_objects="$(git -C "$source_dir" rev-parse --path-format=absolute --git-path objects)" || return 1
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/handheld-patch-index.XXXXXX")" || return 1
    trap 'rm -rf -- "$scratch"' EXIT
    mkdir -p "$scratch/objects/info" || return 1
    printf '%s\n' "$upstream_objects" > "$scratch/objects/info/alternates" || return 1
    export GIT_INDEX_FILE="$scratch/index"
    export GIT_OBJECT_DIRECTORY="$scratch/objects"
    export GIT_NO_REPLACE_OBJECTS=1
    unset GIT_ALTERNATE_OBJECT_DIRECTORIES
    git -C "$source_dir" read-tree "$revision" || return 1
    if git_source_matches_index "$source_dir"; then
        matched=0
    fi
    for patch_file in "$@"; do
        "$apply_patch" "$source_dir" "$patch_file" --cached || return 1
        count=$((count + 1))
        if git_source_matches_index "$source_dir"; then
            matched=$count
        fi
    done
    if [[ "$matched" -ge 0 ]]; then
        printf '%s\n' "$matched"
        return
    fi
    printf 'Unexpected changes in the pinned source tree at %s. The source tree was left untouched.\n' "$source_dir" >&2
    git -C "$source_dir" -c core.fileMode=true diff --name-status --no-ext-diff --no-textconv --ignore-submodules=none -- >&2
    git -C "$source_dir" ls-files --others >&2
    return 1
)

prepare_patched_git_source() {
    local source_dir=$1 revision=$2 apply_patch=$3 first_pending index patch_file
    shift 3
    first_pending="$(git_source_patch_prefix "$source_dir" "$revision" "$apply_patch" "$@")" || return 1
    if [[ "$first_pending" -eq $# ]]; then
        return
    fi
    index=0
    for patch_file in "$@"; do
        if [[ "$index" -ge "$first_pending" ]]; then
            "$apply_patch" "$source_dir" "$patch_file" || return 1
        fi
        index=$((index + 1))
    done
    index="$(git_source_patch_prefix "$source_dir" "$revision" "$apply_patch" "$@")" || return 1
    if [[ "$index" -ne $# ]]; then
        printf 'Patch recipe did not produce its expected source tree at %s.\n' "$source_dir" >&2
        return 1
    fi
}
