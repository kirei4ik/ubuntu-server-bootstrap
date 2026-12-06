#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
state_file="$(mktemp)"
trap 'rm -f "$state_file"' EXIT

python3 "$project_dir/bootstrap_state.py" save "$state_file" \
  address 2222 root secret host admin key users summary rules firewall-summary step

[[ "$(stat -f '%Lp' "$state_file")" == "600" ]]
values=()
while IFS= read -r -d '' value; do
  values+=("$value")
done < <(python3 "$project_dir/bootstrap_state.py" load "$state_file")

[[ "${#values[@]}" == "12" ]]
[[ "${values[0]}" == "address" ]]
[[ "${values[1]}" == "2222" ]]
[[ "${values[11]}" == "step" ]]
