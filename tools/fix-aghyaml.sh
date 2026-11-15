#!/bin/sh
# AdGuardHome yaml upstream_dns 段修复（AGH 折行重写导致结构损坏）
Y=/etc/AdGuardHome.yaml
TS=$(date +%s)
cp "$Y" "$Y.bak-$TS" || exit 1
echo "backup: $Y.bak-$TS"

# 1) 从折叠的多行结构提取全部上游条目
awk '
  /  upstream_dns:/ {f=1; next}
  f && /^  [a-zA-Z_]+:/ {exit}
  f {
    line=$0
    gsub(/^[ \t]+-[ \t]*/, "", line)
    gsub(/[ \t]+-[ \t]*/, "\n", line)
    n=split(line, arr, "\n")
    for(i=1;i<=n;i++){ t=arr[i]; gsub(/^[ \t]+|[ \t]+$/,"",t); if(t!="") print t }
  }
' "$Y" | sort -u > /tmp/upstreams.txt
echo "extracted entries: $(wc -l < /tmp/upstreams.txt)"

# 2) 重建 upstream_dns 段（含特殊字符的加引号；追加公共 DNS 兜底）
{
  echo "  upstream_dns:"
  while read -r u; do
    [ -n "$u" ] || continue
    case "$u" in
      *[:/]*|*\'*) echo "    - '$u'" ;;
      *)           echo "    - $u" ;;
    esac
  done < /tmp/upstreams.txt
  echo "    - 223.5.5.5"
  echo "    - 119.29.29.29"
} > /tmp/newsec.txt

# 3) 拼接新 yaml
awk -v secfile=/tmp/newsec.txt '
  /  upstream_dns:/ { insec=1; while((getline l < secfile)>0) print l; close(secfile); next }
  insec && /^  [a-zA-Z_]+:/ { insec=0 }
  !insec { print }
' "$Y" > "$Y.new"

# 4) 预校验，通过才替换
if /usr/bin/AdGuardHome/AdGuardHome -c "$Y.new" --check-config >/tmp/check.log 2>&1; then
  mv "$Y.new" "$Y"
  echo "check-config OK, yaml replaced"
  /etc/init.d/AdGuardHome restart 2>&1 | tail -1
  sleep 4
  pgrep AdGuardHome >/dev/null && echo "AGH running" || echo "AGH NOT running"
else
  echo "check-config FAILED — keeping original yaml"
  tail -5 /tmp/check.log
fi
