#!/usr/bin/env bash
# Move the netbird chart's default images to new NetBird releases and bump the chart patch version.
#   scripts/bump-netbird.sh                      latest releases (needs gh and skopeo)
#   scripts/bump-netbird.sh 0.85.2 v2.103.0      backend and dashboard versions; the enterprise
#                                                build is the newest <backend>-enterprise.N tag
# Exits 0 without changes when the chart is current or an image the chart pulls is not published yet.
set -euo pipefail
cd "$(dirname "$0")/.."
helpers=charts/netbird/templates/_helpers.tpl

tag_of() { grep -m1 -oP "repository: $1, tag: \K[^}]+" "$helpers"; }
cur_nb=$(tag_of netbirdio/management)
cur_ee=$(tag_of ghcr.io/netbirdio/management-cloud)
cur_db=$(tag_of netbirdio/dashboard)

nb=${1:-$(gh release view -R netbirdio/netbird --json tagName -q .tagName)}; nb=${nb#v}
db=${2:-$(gh release view -R netbirdio/dashboard --json tagName -q .tagName)}
ee=$(skopeo list-tags docker://ghcr.io/netbirdio/management-cloud | grep -oP "\"\K${nb//./\\.}-enterprise\.[0-9]+(?=\")" | sort -V | tail -1 || true)
[ -n "$ee" ] || { echo "no enterprise build of $nb yet"; exit 0; }

if [ "$nb $ee $db" = "$cur_nb $cur_ee $cur_db" ]; then echo "up to date: $nb $ee $db"; exit 0; fi

# Every image any edition or image set of the chart can render.
images=(docker.io/netbirdio/dashboard:{$db,$db-rootless,$db-ubi} ghcr.io/netbirdio/dashboard-cloud:{$db,$db-rootless})
for c in management signal relay; do images+=(docker.io/netbirdio/$c:$nb ghcr.io/netbirdio/$c:$nb-ubi); done
for c in management signal flow-receiver flow-enricher; do images+=(ghcr.io/netbirdio/$c-cloud:{$ee,$ee-ubi}); done
for i in "${images[@]}"; do
  skopeo inspect --raw "docker://$i" >/dev/null 2>&1 || { echo "$i is not published yet"; exit 0; }
done

re() { printf '%s' "$1" | sed 's/\./\\./g'; }
files=$(git grep -lE "$(re "$cur_nb")|$(re "$cur_db")" -- charts/netbird e2e)
# Enterprise first: the community version is a prefix of the enterprise tag.
sed -i -E -e "s/$(re "$cur_ee")\b/$ee/g" -e "s/$(re "$cur_db")\b/$db/g" -e "s/$(re "$cur_nb")\b/$nb/g" $files

chart=charts/netbird/Chart.yaml
old=$(grep -oP '^version: \K.*' "$chart")
new=$(echo "$old" | awk -F. '{print $1"."$2"."$3+1}')
sed -i -e "s/^version: .*/version: $new/" -e "s/^appVersion: .*/appVersion: \"$nb\"/" "$chart"
sed -i "s/\`$(re "$old")\`/\`$new\`/g" $(git grep -l "\`$old\`" -- charts/netbird)

echo "chart $old -> $new: netbird $cur_nb -> $nb, enterprise $cur_ee -> $ee, dashboard $cur_db -> $db"
