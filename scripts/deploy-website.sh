#!/bin/zsh
# Upload a staged website release to the origin server and switch
# the live site to it atomically. Nginx is not touched. Server settings come
# from config/release.local.env (scripts/release/local-config.sh).
#
#   scripts/deploy-website.sh check    <stage-dir> <release-name>   read-only preflight
#   scripts/deploy-website.sh deploy   <stage-dir> <release-name>   upload, verify, switch
#   scripts/deploy-website.sh rollback <release-name>               switch back to an existing release
#
# The stage directory comes from stage-website-release.sh and carries MANIFEST.sha256.
set -euo pipefail
source "${0:A:h}/release/local-config.sh"
host=$VOLISLE_DEPLOY_HOST
site=$VOLISLE_SITE_DIR
releases=$VOLISLE_RELEASES_DIR
driver="${0:A:h}/release/website_deploy.py"
action="${1:-}"

remote() { ssh -o BatchMode=yes -o ConnectTimeout=15 "$host" "$@"; }
valid_name() { [[ "$1" =~ '^[0-9]{8}-[A-Za-z0-9.-]+$' ]] || { print -u2 "发行目录名无效：$1"; exit 1; }; }

preflight() {  # $1 release name
  remote "set -e
    test -L $site || { echo '当前站点不是符号链接，停止'; exit 1; }
    echo \"当前指向：\$(readlink $site)\"
    test ! -e $releases/$1 || { echo '同名发行目录已存在，停止'; exit 1; }
    df -h /data | tail -1
    avail=\$(df -Pk /data | awk 'NR==2 {print \$4}')
    test \"\$avail\" -ge 2097152 || { echo \"服务器 /data 只剩 \$((avail / 1024)) MB，不足 2 GB：先清理不再需要的旧发行目录再发布\"; exit 1; }
    sudo -n nginx -t 2>&1 | tail -1"
}

case "$action" in
  check)
    stage="${2:A}" name="$3"; valid_name "$name"
    [[ -f "$stage/MANIFEST.sha256" ]] || { print -u2 '缺少暂存清单'; exit 1; }
    (cd "$stage" && shasum -a 256 -c MANIFEST.sha256 >/dev/null)
    print '本地暂存清单校验通过'
    preflight "$name" ;;
  deploy)
    stage="${2:A}" name="$3"; valid_name "$name"
    preflight "$name"
    python3 -B "$driver" "$host" "$site" "$releases" deploy "$name" "$stage" ;;
  rollback)
    name="$2"; valid_name "$name"
    python3 -B "$driver" "$host" "$site" "$releases" rollback "$name" ;;
  *)
    sed -n 2,10p "$0"; exit 2 ;;
esac
