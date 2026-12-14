# vim: set ft=bash:
#
# Usage: ci-build [--flake REF] [--out FILE] [--home NAME]...
#
# Builds .#darwinConfigurations.<every name>.system and
# .#homeConfigurations.<NAME>.activationPackage for each --home NAME, then
# writes the built store paths to FILE (default: ./ci-out-paths).

flake="."
out="ci-out-paths"
homes=()

while [ $# -gt 0 ]; do
	case "$1" in
	--flake)
		flake="$2"
		shift 2
		;;
	--out)
		out="$2"
		shift 2
		;;
	--home)
		homes+=("$2")
		shift 2
		;;
	*)
		echo "ci-build: unknown argument: $1" >&2
		exit 2
		;;
	esac
done

# Every directory/symlink under darwin/hosts is a darwinConfiguration.
mapfile -t darwins < <(
	nix eval --json "${flake}#darwinConfigurations" --apply builtins.attrNames | jq -r '.[]'
)

targets=()
for d in "${darwins[@]}"; do
	# Quote the attribute: several names contain dots.
	targets+=("${flake}#darwinConfigurations.\"${d}\".system")
done
for h in "${homes[@]}"; do
	targets+=("${flake}#homeConfigurations.\"${h}\".activationPackage")
done
targets+=("${flake}#devShells.aarch64-darwin.default")

echo "Building ${#targets[@]} targets:"
printf '  %s\n' "${targets[@]}"

# One target at a time, so a broken host doesn't stop the others from being
# built and pushed. Shared dependencies are still only built once, since
# they land in the same store.
: >"${out}"
failed=()
for t in "${targets[@]}"; do
	echo "::group::${t}"
	if nix build --no-link --print-out-paths -L "${t}" >>"${out}"; then
		echo "::endgroup::"
	else
		echo "::endgroup::"
		echo "::error::Failed to build ${t}"
		failed+=("${t}")
	fi
done

sort -u -o "${out}" "${out}"
echo "Built $(wc -l <"${out}") store paths into ${out}"

if [ "${#failed[@]}" -gt 0 ]; then
	echo "${#failed[@]} target(s) failed:" >&2
	printf '  %s\n' "${failed[@]}" >&2
	exit 1
fi
