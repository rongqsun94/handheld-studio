# Use the same ephemeral index as the bundled cores, with explicit exceptions
# for verified overlays and this recipe's own generated files.
source "$(dirname -- "${BASH_SOURCE[0]}")/patched-git-source.sh"

verify_accessory_cache_file() {
    local path=$1 expected=$2 actual
    if [[ ! -e "$path" && ! -L "$path" ]]; then return 0; fi
    if [[ -f "$path" && ! -L "$path" ]]; then
        actual="$(shasum -a 256 < "$path")" || return 1
        if [[ "${actual%% *}" == "$expected" ]]; then return 0; fi
    fi
    printf 'Unexpected contents of accessory source input %s. The file was left untouched.\n' "$path" >&2
    return 1
}

prepare_patched_accessory_source() (
    local source_dir=$1 revision=$2 apply_patch=$3
    shift 3
    local excluded_paths=()
    while [[ "$1" != -- ]]; do
        excluded_paths+=(":(top,exclude,literal)$1")
        shift
    done
    shift

    git_source_matches_index() {
        local source_dir=$1 untracked
        git -C "$source_dir" -c core.fileMode=true diff --quiet --no-ext-diff --no-textconv --ignore-submodules=none -- ||
            return 1
        untracked="$(git -C "$source_dir" ls-files --others -- "${excluded_paths[@]}")" || return 1
        [[ -z "$untracked" ]]
    }

    prepare_patched_git_source "$source_dir" "$revision" "$apply_patch" "$@"
)
