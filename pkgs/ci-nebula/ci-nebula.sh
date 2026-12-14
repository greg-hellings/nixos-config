# vim: set ft=bash:
#
# Usage: ci-nebula up|down
#
# up:   reads NEBULA_CERT and NEBULA_KEY (PEM text) from the environment,
#       starts nebula as root in the background, pins the hostnames needed
#       to reach niks3, and waits until the mesh answers.
# down: stops nebula and removes the key material.
#
# State lives in $CI_NEBULA_DIR (default: $RUNNER_TEMP/ci-nebula).

dir="${CI_NEBULA_DIR:-${RUNNER_TEMP:-/tmp}/ci-nebula}"
marker="# ci-nebula"

up() {
	: "${NEBULA_CERT:?NEBULA_CERT must hold the ci1 certificate}"
	: "${NEBULA_KEY:?NEBULA_KEY must hold the ci1 private key}"

	mkdir -p "$dir"
	chmod 700 "$dir"
	(
		umask 077
		printf '%s\n' "$NEBULA_KEY" >"$dir/host.key"
		printf '%s\n' "$NEBULA_CERT" >"$dir/host.crt"
		cp "$CA_CRT" "$dir/ca.crt"
		sed "s|@DIR@|$dir|g" "$CONFIG_TEMPLATE" >"$dir/config.yml"
	)

	sudo "$NEBULA" -test -config "$dir/config.yml"

	# nebula needs root to create the utun device.
	sudo sh -c "nohup '$NEBULA' -config '$dir/config.yml' >'$dir/nebula.log' 2>&1 </dev/null & echo \$! >'$dir/nebula.pid'"

	printf '%s\n%s\n' "$marker" "$HOSTS_ENTRIES" | sudo tee -a /etc/hosts >/dev/null
	if command -v dscacheutil >/dev/null; then
		sudo dscacheutil -flushcache
		sudo killall -HUP mDNSResponder || true
	fi

	echo "Waiting for $PROBE_IP over nebula..."
	for _ in $(seq 1 60); do
		if ping -c 1 -t 2 "$PROBE_IP" >/dev/null 2>&1 || ping -c 1 -W 2 "$PROBE_IP" >/dev/null 2>&1; then
			echo "Nebula is up"
			curl -fsS -m 10 "http://hosea.nebula.thehellings.com:5751/health" && echo
			return 0
		fi
		sleep 2
	done

	echo "Nebula did not come up; log follows" >&2
	sudo cat "$dir/nebula.log" >&2 || true
	return 1
}

down() {
	if [ -f "$dir/nebula.pid" ]; then
		sudo kill "$(cat "$dir/nebula.pid")" 2>/dev/null || true
	fi
	if [ -f "$dir/nebula.log" ]; then
		echo "--- nebula log ---"
		sudo tail -n 50 "$dir/nebula.log" || true
	fi
	if grep -q "^$marker\$" /etc/hosts; then
		# Drop the marker line and the entries that follow it.
		sed "/^$marker\$/,\$d" /etc/hosts >"$dir/hosts.new"
		sudo cp "$dir/hosts.new" /etc/hosts
	fi
	sudo rm -rf "$dir"
}

case "${1:-}" in
up) up ;;
down) down ;;
*)
	echo "Usage: ci-nebula up|down" >&2
	exit 2
	;;
esac
