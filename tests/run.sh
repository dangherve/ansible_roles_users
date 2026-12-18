#!/usr/bin/env bash
set -euo pipefail
# Tests make actual changes to Unix accounts. Never run on a production machine.
if [[ ${USERS_TEST_DISPOSABLE:-} != 1 || $(id -u) != 0 ]]; then
  echo 'Run only as root in a disposable Linux container (USERS_TEST_DISPOSABLE=1).' >&2
  exit 1
fi
role_dir=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/roles" "$work/files/ssh_key"
ln -s "$role_dir" "$work/roles/ansible_roles_users"
cp "$role_dir"/tests/*.yml "$work/"
for key in desktop backup extra; do
  ssh-keygen -q -t ed25519 -N '' -C "$key" -f "$work/files/ssh_key/$key"
  rm "$work/files/ssh_key/$key"
done
# Test the optional username convention and the removed directory fallback.
mkdir -p "$work/files/ssh_key/famille"
cp "$work/files/ssh_key/desktop.pub" "$work/files/ssh_key/famille/ar_users_legacy.pub"
mkdir -p "$work/files/public_keys"
cp "$work/files/ssh_key/desktop.pub" "$work/files/public_keys/fallback-only.pub"
printf '[role_test]\nlocalhost ansible_connection=local\n' > "$work/inventory.ini"
printf 'ssh-ed25519 AAAA invalid\n' > "$work/files/ssh_key/malformed.pub"
export ANSIBLE_ROLES_PATH="$work/roles" ANSIBLE_NOCOLOR=1 ANSIBLE_FORCE_COLOR=0
cd "$work"
run() { ansible-playbook -i inventory.ini -c local "$@"; }
run stable.yml --syntax-check
if run stable.yml -e users_missing_group_policy=invalid >policy.log 2>&1; then
  echo 'Invalid global policy should fail' >&2; exit 1
fi
grep -q 'Validate configuration containers' policy.log
run check.yml --check --diff
if getent passwd ar_users_dry || getent passwd ar_users_dry_add \
   || getent passwd ar_users_dry_skip || getent group ar_users_drygroup \
   || getent group ar_users_dry_add_group || getent group ar_users_dry_skip_group; then
  echo 'Check mode modified the target' >&2; exit 1
fi
if run invalid.yml >invalid.log 2>&1; then echo 'Missing key should fail' >&2; exit 1; fi
grep -q 'missing.pub' invalid.log
if run invalid.yml -e '{"test_bad_key":"fallback-only.pub"}' >fallback.log 2>&1; then
  echo 'A key in public_keys/ only should fail' >&2; exit 1
fi
grep -q 'fallback-only.pub' fallback.log
if run invalid.yml -e '{"test_bad_key":"malformed.pub"}' >malformed.log 2>&1; then echo 'Malformed key should fail' >&2; exit 1; fi
grep -q 'Validate public key with OpenSSH' malformed.log
if getent passwd ar_users_invalid; then echo 'Invalid user was created' >&2; exit 1; fi
if run protected.yml >protected.log 2>&1; then echo 'Protected account should fail' >&2; exit 1; fi
grep -q 'Root is not managed by this role' protected.log
run stable.yml
run stable.yml | tee stable-second.log
grep -Eq 'localhost[[:space:]]*:.*changed=0[[:space:]].*failed=0' stable-second.log
run lifecycle.yml
