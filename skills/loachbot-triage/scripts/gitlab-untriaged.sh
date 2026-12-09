#!/usr/bin/env bash
#
# List the open drupal.org issues other people filed that nobody has triaged yet.
#
# Usage: bash scripts/gitlab-untriaged.sh [<project>...] [<project>#<iid>...]
#
# "Untriaged" is: open, not written by you, assigned to nobody, and carrying no
# `state::` label. On drupal.org the state label is the triage: a maintainer who has
# looked at an issue has accepted it, postponed it or closed it, and each of those is a
# label. So an issue leaves this list by being triaged. One deliberately left alone
# does not, which is what the trailing `<project>#<iid>` arguments are for: items this
# session already looked at.
#
# With no <project>, every project in the namespace you maintain is read, one API call
# each. A project whose queue never moved to GitLab has no issues here to list, and is
# named on stderr rather than read as empty.
#
# Prints one line per issue, newest first within each project:
#   <namespace>/<project>#<iid>\t<author>\t<created date>\t<comments>\t<url>\t<title>
# At most 20 per project.
#
# Exit codes:
#   0  Issues printed.
#   5  The authenticated user, the project list or every project's queue could not be
#      read. A single unreadable project is a `skipped` line on stderr instead.
#   6  Nothing to triage, or you maintain no project in the namespace: name one.

set -euo pipefail

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}

api() { glab api --hostname "$HOST" "$@"; }

PROJECTS=()
SKIP='[]'
for ARG in "$@"; do
    case $ARG in
        -*)
            echo "usage: bash scripts/gitlab-untriaged.sh [<project>...] [<project>#<iid>...]" >&2
            exit 64
            ;;
        *'#'*) SKIP=$(jq -c --arg ref "$NAMESPACE/${ARG#"$NAMESPACE/"}" '. + [$ref]' <<<"$SKIP") ;;
        *) PROJECTS+=("${ARG#"$NAMESPACE/"}") ;;
    esac
done

USER_JSON=$(api user 2>/dev/null) || USER_JSON=''
ME=$(printf '%s' "${USER_JSON:-null}" | jq -r '.username // empty')
if [ -z "$ME" ]; then
    echo "cannot read the authenticated user from $HOST" >&2
    exit 5
fi

if [ "${#PROJECTS[@]}" -eq 0 ]; then
    MINE=$(api "projects?membership=true&min_access_level=40&simple=true&archived=false&per_page=100" \
        2>/dev/null) || MINE=''
    if [ "$(printf '%s' "${MINE:-null}" | jq -r 'type' 2>/dev/null)" != "array" ]; then
        echo "cannot list the projects you maintain on $HOST" >&2
        exit 5
    fi
    while IFS= read -r NAME; do
        [ -z "$NAME" ] || PROJECTS+=("$NAME")
    done < <(printf '%s' "$MINE" | jq -r --arg scope "$NAMESPACE/" \
        '.[].path_with_namespace | select(startswith($scope)) | ltrimstr($scope)')
    if [ "${#PROJECTS[@]}" -eq 0 ]; then
        echo "you maintain no project under $NAMESPACE/ on $HOST; name one" >&2
        exit 6
    fi
fi

PRINTED=0
READ=0
for PROJECT in "${PROJECTS[@]}"; do
    PAGE=$(api "projects/$NAMESPACE%2F$PROJECT/issues?state=opened&assignee_id=None&order_by=created_at&sort=desc&per_page=20" \
        2>/dev/null) || PAGE=''
    if [ "$(printf '%s' "${PAGE:-null}" | jq -r 'type' 2>/dev/null)" != "array" ]; then
        echo "skipped $NAMESPACE/$PROJECT: its queue could not be read here (not on GitLab, or no access)" >&2
        continue
    fi
    READ=$((READ + 1))
    LINES=$(printf '%s' "$PAGE" | jq -r --arg me "$ME" --argjson skip "$SKIP" '
        .[]
        | select(.author.username != $me)
        | select(.labels | any(startswith("state::")) | not)
        | select(.references.full as $ref | $skip | index($ref) | not)
        | [.references.full, .author.username, (.created_at | .[0:10]), .user_notes_count, .web_url, .title]
        | @tsv')
    [ -n "$LINES" ] || continue
    printf '%s\n' "$LINES"
    PRINTED=$((PRINTED + 1))
done

if [ "$READ" -eq 0 ]; then
    echo "no project's queue could be read" >&2
    exit 5
fi
if [ "$PRINTED" -eq 0 ]; then
    echo "nothing to triage" >&2
    exit 6
fi
