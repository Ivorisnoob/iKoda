# Waits for the best build of one app and downloads it into ./picked.
# Usage: pick.sh ios|mac   (RUNNERS: the runner labels, best first)
# A runner's build counts once its candidate artifact is there. The first runner in the list wins;
# a later one only when every one before it has finished, or was dropped by GitHub, without a build.
set -uo pipefail
app="$1"
api="repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
while :; do
  # Jobs first, then artifacts: a job seen as finished has already uploaded what it had.
  if jobs=$(gh api "$api/attempts/$GITHUB_RUN_ATTEMPT/jobs?per_page=100" -q '.jobs[] | .name + "=" + .status') &&
     files=$(gh api "$api/artifacts?per_page=100" -q '.artifacts[].name'); then
    waiting=""
    for runner in $RUNNERS; do
      if grep -qxF "candidate-$app-$runner" <<<"$files"; then
        rm -rf picked
        if gh run download "$GITHUB_RUN_ID" -R "$GITHUB_REPOSITORY" -n "candidate-$app-$runner" -D picked; then
          echo "runner=$runner" >> "$GITHUB_OUTPUT"
          echo "- **$app**: built on \`$runner\`" >> "$GITHUB_STEP_SUMMARY"
          echo "::notice title=Koda for $app::Built on $runner"
          exit 0
        fi
        waiting="$runner (download failed, trying again)"; break
      fi
      if ! grep -qxF "build on $runner=completed" <<<"$jobs"; then waiting="$runner"; break; fi
    done
    if [ -z "$waiting" ]; then
      echo "- **$app**: no runner built it" >> "$GITHUB_STEP_SUMMARY"
      echo "::error::No runner built the $app app"
      exit 1
    fi
    echo "$(date -u +%H:%M:%S) $app: waiting for $waiting"
  fi
  sleep 60
done
