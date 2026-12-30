# Is this app still to be published for this run? A build job asks before each long step, so a slow
# Mac stops once the `publish` job has settled on another one's build.
# Usage: needed.sh <published artifact name>   -> yes=true|false in $GITHUB_OUTPUT
# When GitHub doesn't answer, the build goes on.
found=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/artifacts?name=$1" -q .total_count) || found=0
if [ "$found" = 0 ]; then yes=true; else yes=false; echo "$1 is already published: skipping."; fi
echo "yes=$yes" >> "$GITHUB_OUTPUT"
