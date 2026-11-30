#!/bin/sh
set -eu
umask 077

fail() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}

for cmd in uci yq flock mktemp cp mv cmp dirname rm chmod service pgrep grep; do
	command -v "$cmd" >/dev/null 2>&1 || fail "missing dependency: $cmd"
done

config_path="$(uci -q get AdGuardHome.AdGuardHome.configpath 2>/dev/null || true)"
core_path="$(uci -q get AdGuardHome.AdGuardHome.binpath 2>/dev/null || true)"
[ -n "$config_path" ] || config_path=/etc/AdGuardHome.yaml
[ -n "$core_path" ] || core_path=/usr/bin/AdGuardHome/AdGuardHome

case "$config_path" in /*) ;; *) fail "configpath must be absolute" ;; esac
case "$core_path" in /*) ;; *) fail "binpath must be absolute" ;; esac
[ -f "$config_path" ] && [ ! -L "$config_path" ] || fail "configpath must be a regular, non-symlink file"
[ -x "$core_path" ] && [ ! -L "$core_path" ] || fail "binpath must be an executable, non-symlink file"

lock_file="${TMPDIR:-/tmp}/fix-aghyaml.lock"
exec 9>>"$lock_file"
flock -w 10 9 || fail "another repair is still running"

workdir="$(mktemp -d "${TMPDIR:-/tmp}/fix-aghyaml.XXXXXX")" || fail "cannot create temporary directory"
candidate=""
cleanup() {
	status=$?
	trap - EXIT HUP INT TERM
	set +e
	[ -z "$candidate" ] || rm -f -- "$candidate"
	rm -rf -- "$workdir"
	exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

dns_keys="$(grep -cE "^['\"]?dns['\"]?:[[:space:]]*" "$config_path" || true)"
upstream_keys="$(grep -cE "^[[:space:]]*['\"]?upstream_dns['\"]?[[:space:]]*:" "$config_path" || true)"
[ "$dns_keys" -eq 1 ] && [ "$upstream_keys" -eq 1 ] || fail "duplicate or ambiguous dns/upstream_dns keys"

original_tag="$(yq eval '.dns.upstream_dns | tag' "$config_path")" || fail "invalid YAML or missing upstream_dns"
case "$original_tag" in
	!!seq|!!str) ;;
	*) fail "upstream_dns must be a string or a list of strings" ;;
esac
if [ "$original_tag" = '!!seq' ]; then
	original_strings="$(yq eval '.dns.upstream_dns | all_c(tag == "!!str")' "$config_path")" || fail "cannot validate original upstream_dns entries"
	[ "$original_strings" = "true" ] || fail "nested or non-string upstream_dns entries are unsupported"
fi

config_dir="$(dirname "$config_path")"
candidate="$(mktemp "$config_dir/.AdGuardHome.yaml.fix.XXXXXX")" || fail "cannot create candidate beside config"
cp -p -- "$config_path" "$candidate" || fail "cannot copy config to candidate"

yq eval -i '
	.dns.upstream_dns |= (
		if kind() == "seq" then . else [.] end |
		map(
			if tag == "!!str" then
				sub("\\r\\n", "\n") |
				sub("[\\r\\n]", " ") |
				sub("[ \\t]+-[ \\t]+", " - ") |
				if test(" - ") then split(" - ") else . end
			else
				.
			end
		) |
		flatten |
		map(if tag == "!!str" then trim else . end)
	)
' "$candidate" || fail "unsupported upstream_dns structure"

valid="$(yq eval '
	(.dns.upstream_dns | kind() == "seq") and
	(.dns.upstream_dns | length > 0) and
	(.dns.upstream_dns | all_c(tag == "!!str" and test("^\\S+$")))
' "$candidate")" || fail "cannot validate normalized upstream_dns"
[ "$valid" = "true" ] || fail "upstream_dns must contain non-empty string entries without whitespace"

yq eval -o=json 'del(.dns.upstream_dns)' "$config_path" > "$workdir/original-other.json" || fail "cannot parse original config"
yq eval -o=json 'del(.dns.upstream_dns)' "$candidate" > "$workdir/candidate-other.json" || fail "cannot parse candidate"
cmp -s "$workdir/original-other.json" "$workdir/candidate-other.json" || fail "fields outside upstream_dns would change"

yq eval -o=json '.' "$config_path" > "$workdir/original.json" || fail "cannot normalize original config"
yq eval -o=json '.' "$candidate" > "$workdir/candidate.json" || fail "cannot normalize candidate"
if cmp -s "$workdir/original.json" "$workdir/candidate.json"; then
	printf 'upstream_dns is already normalized; no changes made\n'
	exit 0
fi

"$core_path" -c "$candidate" --check-config >/dev/null 2>&1 || fail "AdGuardHome rejected the candidate"
chmod 600 "$candidate" || fail "cannot protect candidate permissions"

backup="$(mktemp "$config_dir/AdGuardHome.yaml.bak.XXXXXX")" || fail "cannot allocate backup"
cp -p -- "$config_path" "$backup" || fail "cannot back up config"
chmod 600 "$backup" || fail "cannot protect backup permissions"
printf 'Backup: %s\n' "$backup"

wait_for_service() {
	attempt=0
	while [ "$attempt" -lt 20 ]; do
		if "$core_path" -c "$config_path" --check-config >/dev/null 2>&1 &&
			service AdGuardHome status >/dev/null 2>&1 &&
			pgrep -x AdGuardHome >/dev/null 2>&1; then
			return 0
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	return 1
}

rollback() {
	reason="$1"
	printf 'ERROR: %s; restoring %s\n' "$reason" "$backup" >&2
	candidate="$(mktemp "$config_dir/.AdGuardHome.yaml.rollback.XXXXXX")" || fail "cannot allocate rollback file; backup retained"
	cp -p -- "$backup" "$candidate" || fail "cannot copy rollback; backup retained"
	chmod 600 "$candidate" || fail "cannot protect rollback; backup retained"
	mv -f -- "$candidate" "$config_path" || fail "cannot restore config; backup retained"
	candidate=""
	service AdGuardHome restart >/dev/null 2>&1 || fail "config restored but service restart failed; backup retained"
	fail "$reason; original config restored"
}

mv -f -- "$candidate" "$config_path" || fail "cannot install candidate; original config retained"
candidate=""
service AdGuardHome restart >/dev/null 2>&1 || rollback "service restart failed"
wait_for_service || rollback "service did not become healthy"
printf 'upstream_dns normalized and AdGuardHome restarted successfully\n'
