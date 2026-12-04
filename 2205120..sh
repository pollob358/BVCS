#!/usr/bin/bash
set -u
BVCS_DIR=".bvcs"

usage() {
    cat <<'EOF'
Usage: bvcs <subcommand> [arguments]

Subcommands:
  init                     Initialize an empty BVCS repository
  add <file>...            Stage one or more files for commit
  status                   Show staged, modified, and untracked files
  commit -m "<message>"    Commit all staged files with a message
  log                      Show commit history, most recent first
  diff [file]              Show unstaged changes (one file, or all tracked files)
  restore <file>           Restore a file from the latest commit
  help                     Show this usage message
EOF
}

err() {
    echo "Error: $1"
}

check_repo() {
    if [ ! -d "$BVCS_DIR" ]; then
        err "Not a BVCS repository. Run 'init' first."
        exit 1
    fi
}

get_head() {
    if [ -f "$BVCS_DIR/HEAD" ]; then
        cat "$BVCS_DIR/HEAD"
    fi
}


list_files_rel() {
    local dir="$1"
    if [ -d "$dir" ]; then
        (cd "$dir" && find . -type f | sed 's|^\./||' | sort)
    fi
}



is_staged() {
    local f="$1"
    [ -f "$BVCS_DIR/staging" ] && grep -qxF "$f" "$BVCS_DIR/staging"
}



init_repo() {
    if [ -d "$BVCS_DIR" ]; then
        err "BVCS repository already exists."
        exit 1
    fi
    mkdir -p "$BVCS_DIR/objects"
    : > "$BVCS_DIR/staging"
    : > "$BVCS_DIR/log"
    : > "$BVCS_DIR/HEAD"
    echo "Initialized empty BVCS repository."
}



add_files() {
    check_repo
    if [ "$#" -eq 0 ]; then
        err "No files specified."
        exit 1
    fi
    for f in "$@"; do
        if [ ! -f "$f" ]; then
            err "'$f' not found."
            continue
        fi
        if is_staged "$f"; then
            echo "Already staged: $f"
            continue
        fi
        echo "$f" >> "$BVCS_DIR/staging"
        echo "Staged: $f"
    done
}



show_status() {
    check_repo

    declare -A staged_map
    declare -A tracked_map

    local staged_files=()
    local modified_files=()
    local untracked_files=()

    if [ -s "$BVCS_DIR/staging" ]; then
        while IFS= read -r file
        do
            staged_files+=("$file")
            staged_map["$file"]=1
        done < "$BVCS_DIR/staging"
    fi

    local head=""
    if [ -s "$BVCS_DIR/HEAD" ]; then
        head=$(cat "$BVCS_DIR/HEAD")
    fi

    if [ -n "$head" ]; then
        local snap_path="$BVCS_DIR/objects/$head/files"

        if [ -d "$snap_path" ]; then
            while IFS= read -r snapfile
            do
                local file="${snapfile#$snap_path/}"

                tracked_map["$file"]=1

                if [ "${staged_map[$file]+exists}" ]; then
                    continue
                fi

                if [ -f "$file" ]; then
                    if ! diff -q "$file" "$snapfile" >/dev/null 2>&1
                    then
                        modified_files+=("$file")
                    fi
                fi

            done < <(find "$snap_path" -type f | sort)
        fi
    fi

    while IFS= read -r filepath
    do
        filepath="${filepath#./}"

        if [ "${staged_map[$filepath]+exists}" ]; then
            continue
        fi

        if [ "${tracked_map[$filepath]+exists}" ]; then
            continue
        fi

        untracked_files+=("$filepath")

    done < <(find . -type f ! -path "./$BVCS_DIR/*" | sort)

    local any=0

    if [ "${#staged_files[@]}" -gt 0 ]; then
        any=1
        echo "Staged for commit:"

        for f in "${staged_files[@]}"
        do
            echo "  $f"
        done

        echo
    fi

    if [ "${#modified_files[@]}" -gt 0 ]; then
        any=1
        echo "Modified (not staged):"

        printf "%s\n" "${modified_files[@]}" | sort | while IFS= read -r f
        do
            echo "  $f"
        done

        echo
    fi

    if [ "${#untracked_files[@]}" -gt 0 ]; then
        any=1
        echo "Untracked files:"

        printf "%s\n" "${untracked_files[@]}" | sort | while IFS= read -r f
        do
            echo "  $f"
        done

        echo
    fi

    if [ "$any" -eq 0 ]; then
        echo "Nothing to commit, working tree clean."
    fi
}


do_commit(){
    check_repo

    local message=""
    local last=""
    local id=""

    while [ $# -gt 0 ]
    do
        case "$1" in
            -m)
                shift
                if [ $# -eq 0 ]; then
                    err 'Commit message required. Use -m "message".'
                    exit 1
                fi
                message="$1"
                ;;
            *)
                err 'Commit message required. Use -m "message".'
                exit 1
                ;;
        esac
        shift
    done

    if [ -z "$message" ]; then
        err 'Commit message required. Use -m "message".'
        exit 1
    fi

    if [ ! -s "$BVCS_DIR/staging" ]; then
        err "Nothing to commit."
        exit 1
    fi

    if [ -s "$BVCS_DIR/HEAD" ]; then
        last=$(cat "$BVCS_DIR/HEAD")
        id=$(printf "%04d" $((10#$last + 1)))
    else
        id="0001"
    fi

    local snapshot="$BVCS_DIR/objects/$id/files"

    mkdir -p "$snapshot"

    if [ -n "$last" ]; then
        cp -r "$BVCS_DIR/objects/$last/files/." "$snapshot/"
    fi

    local count=0

    while IFS= read -r file
    do
        [ -z "$file" ] && continue

        mkdir -p "$snapshot/$(dirname "$file")"
        cp "$file" "$snapshot/$file"

        count=$((count + 1))

    done < "$BVCS_DIR/staging"

    local timestamp
    timestamp=$(date +"%Y-%m-%d %H:%M:%S")

    echo "$message" > "$BVCS_DIR/objects/$id/message"
    echo "$timestamp" > "$BVCS_DIR/objects/$id/timestamp"

    echo "$id|$timestamp|$message" >> "$BVCS_DIR/log"

    echo "$id" > "$BVCS_DIR/HEAD"

    > "$BVCS_DIR/staging"

    echo "[$id] $message"
    echo "$count file(s) committed."
}

show_log() {
    check_repo

    if [ ! -s "$BVCS_DIR/log" ]; then
        echo "No commits yet."
        return
    fi

    tac "$BVCS_DIR/log" 2>/dev/null | while IFS='|' read -r id ts msg; do
        [ -n "$id" ] || continue
        echo "commit $id"
        echo "Date: $ts"
        echo "Message: $msg"
        echo
    done
}



diff_one() {
    local f="$1" head="$2"
    local snap="$BVCS_DIR/objects/$head/files/$f"

    if diff -q "$snap" "$f" >/dev/null 2>&1; then
        echo "$f: no changes."
        return
    fi

    diff -u --label ".bvcs/objects/$head/files/$f" --label "$f" "$snap" "$f"
}

show_diff() {
    check_repo

    local head
    head=$(get_head)
    if [ -z "$head" ]; then
        err "No commits yet."
        exit 1
    fi

    if [ "$#" -ge 1 ]; then
        local f="$1"
        if [ ! -f "$BVCS_DIR/objects/$head/files/$f" ]; then
            err "'$f' is not tracked."
            exit 1
        fi
        diff_one "$f" "$head"
    else
        mapfile -t tracked < <(list_files_rel "$BVCS_DIR/objects/$head/files")
        for f in "${tracked[@]}"; do
            [ -n "$f" ] || continue
            diff_one "$f" "$head"
        done
    fi
}


restore_file() {
    check_repo

    if [ "$#" -eq 0 ]; then
        err "No file specified."
        exit 1
    fi
    local f="$1"

    local head
    head=$(get_head)
    if [ -z "$head" ]; then
        err "No commits yet."
        exit 1
    fi

    local snap="$BVCS_DIR/objects/$head/files/$f"
    if [ ! -f "$snap" ]; then
        err "'$f' not found in commit $head."
        exit 1
    fi

    printf "Restore '%s' from commit %s? [y/N]: " "$f" "$head"
    read -r answer
    case "$answer" in
        y|Y)
            mkdir -p "$(dirname "$f")"
            cp -p "$snap" "$f"
            echo "Restored: $f"
            ;;
        *)
            echo "Aborted."
            exit 0
            ;;
    esac
}


main() {
    if [ "$#" -eq 0 ]; then
        usage
        exit 0
    fi

    local sub="$1"
    shift

    case "$sub" in
        init)    init_repo "$@" ;;
        add)     add_files "$@" ;;
        status)  show_status "$@" ;;
        commit)  do_commit "$@" ;;
        log)     show_log "$@" ;;
        diff)    show_diff "$@" ;;
        restore) restore_file "$@" ;;
        help|-h|--help) usage ;;
        *)
            err "Unknown subcommand '$sub'."
            exit 1
            ;;
    esac
}

main "$@"
