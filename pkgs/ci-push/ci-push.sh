# vim: set ft=bash:
#
# Usage: ci-push [FILE]
#
# FILE defaults to ./ci-out-paths. Needs NIKS3_TOKEN (the niks3 API token)
# in the environment. NIKS3_SERVER_URL overrides the server.

paths_file="${1:-ci-out-paths}"
: "${NIKS3_TOKEN:?NIKS3_TOKEN must hold the niks3 API token}"
export NIKS3_SERVER_URL="${NIKS3_SERVER_URL:-http://hosea.nebula.thehellings.com:5751}"

if [ ! -s "$paths_file" ]; then
	echo "ci-push: $paths_file is empty or missing, nothing to push" >&2
	exit 1
fi

token_file="$(mktemp)"
trap 'rm -f "$token_file"' EXIT
printf '%s' "$NIKS3_TOKEN" >"$token_file"

mapfile -t paths <"$paths_file"
echo "Pushing ${#paths[@]} closures to $NIKS3_SERVER_URL"

# niks3 walks each path's full closure itself and skips what's cached.
niks3 push \
	--auth-token-path "$token_file" \
	--retry-timeout 2m \
	"${paths[@]}"
