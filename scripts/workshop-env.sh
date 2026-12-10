#!/bin/bash
# Source in Bash or zsh. Persist configuration, but keep credentials shell-local.

: "${WORKSHOP_ENV_FILE:=$HOME/.workshop-env}"

workshop_is_secret() {
    [[ "$1" == *PASSWORD* || "$1" == *SECRET* || "$1" == *KEY* || "$1" == *CONNECTION_STRING* ]]
}

set_var() {
    local var_name="$1" var_value="$2" temporary
    if [[ ! "$var_name" =~ ^[A-Z_][A-Z0-9_]*$ || -z "$var_value" ]]; then
        printf 'Usage: set_var UPPERCASE_VARIABLE non-empty-value\n' >&2
        return 1
    fi
    export "$var_name=$var_value"
    temporary=$(mktemp "${WORKSHOP_ENV_FILE}.XXXXXX") || return 1
    if [[ -f "$WORKSHOP_ENV_FILE" ]]; then
        # awk also succeeds when the removed entry was the only line.
        awk -v prefix="export $var_name=" 'index($0, prefix) != 1' "$WORKSHOP_ENV_FILE" > "$temporary" || {
            rm -- "$temporary"
            return 1
        }
    fi
    if ! workshop_is_secret "$var_name"; then
        printf 'export %s=%q\n' "$var_name" "$var_value" >> "$temporary"
    fi
    chmod 600 "$temporary" && mv -- "$temporary" "$WORKSHOP_ENV_FILE" || {
        rm -f -- "$temporary"
        return 1
    }
    if workshop_is_secret "$var_name"; then
        printf '%s exported for this shell only; not saved.\n' "$var_name"
    else
        printf '%s exported and saved.\n' "$var_name"
    fi
}

show_vars() {
    local line var_name
    [[ -f "$WORKSHOP_ENV_FILE" ]] || return 0
    while IFS= read -r line; do
        [[ "$line" == export\ *=* ]] || continue
        var_name=${line#export }
        var_name=${var_name%%=*}
        if workshop_is_secret "$var_name"; then
            printf '%s = [redacted]\n' "$var_name"
        else
            printf '%s\n' "${line#export }"
        fi
    done < "$WORKSHOP_ENV_FILE"
}

load_vars() {
    if [[ -f "$WORKSHOP_ENV_FILE" ]]; then
        source "$WORKSHOP_ENV_FILE" || return 1
        printf 'Workshop configuration loaded. Credentials are not displayed.\n'
    else
        printf 'No workshop configuration found; follow Part 1 setup.\n'
    fi
}

verify_vars() {
    local var_name value failed=0
    if [[ $# -eq 0 ]]; then
        set -- BASE_NAME RESOURCE_GROUP APIM_GATEWAY_URL SUBSCRIPTION_KEY
    fi
    for var_name in "$@"; do
        value=$(printenv "$var_name")
        if [[ -z "$value" ]]; then
            printf 'Missing exported variable: %s\n' "$var_name" >&2
            failed=1
        fi
    done
    return "$failed"
}

clear_vars() {
    rm -f -- "$WORKSHOP_ENV_FILE"
    printf 'Saved configuration removed; current shell variables are unchanged.\n'
}

if [[ -n "${ZSH_VERSION:-}" && "$ZSH_EVAL_CONTEXT" == *:file ]] ||
   [[ -n "${BASH_VERSION:-}" && "${BASH_SOURCE[0]}" != "$0" ]]; then
    load_vars
else
    printf 'Source this helper: source scripts/workshop-env.sh\n'
fi
