# Ansible users role

Manage selected Linux accounts, Unix groups, sudo rules and SSH public keys from inventory. No custom Python filters or blacklist. Unlisted accounts and accounts that do not match the current host are **not** changed. The role uses short Ansible module names; `meta/main.yml` registers the `ansible.posix` collection.

## Requirements

- Linux targets with standard `useradd`, `usermod`, `groupadd`, `getent` and OpenSSH account handling (Debian/Ubuntu are the intended targets).
- Ansible Core 2.19+ and the `ansible.posix` collection. Install the collection with `ansible-galaxy collection install -r requirements.yml`.
- Direct SSH connection as root on targets (no internal privilege escalation), and `ssh-keygen` on the Linux Ansible controller to validate public key material. Do not enable play-level privilege escalation; delegated controller tasks should run as the controller user.
- Install sudo separately if using sudo management; `/usr/sbin/visudo` and `/etc/sudoers.d` must exist, and the main sudoers policy must include that directory.
- This is intended for local Unix accounts, not provisioning LDAP/AD users. NSS can expose nonlocal accounts through getent. Do not list directory-managed identities in the role.

## Minimal example

```yaml
users:
  - name: alice
    state: present
    ansible_groups: [servers]
    authorized_keys:
      - desktop.pub
      - laptop.pub
```

Place public keys in `files/ssh_key/` relative to the playbook or role. Ansible's standard lookup search paths also apply. Only the `ssh_key/` directory is searched; the optional `sshKeyGroup: personal/` relative directory prefix is supported. There is no `public_keys/` fallback. Supply raw public key files (not private keys or pre-optioned authorized_keys lines).

```yaml
- hosts: servers
  remote_user: root
  roles:
    - ansible_roles_users
```

All options are shown in the commented `defaults/main.yml`. Empty defaults make no account or group changes.

## Selection and account states

A user is selected if any of `ansible_groups`, `servers_fqdn`, `hosts` (inventory hostname) or `all_hosts: true` matches. Without a matching selector the role does nothing to that account. Provide final `users`, `users_groups` and `users_ssh_key_groups` through inventory. Host-specific overrides and variable merging are handled outside the role. No automatic deletion occurs when a definition is removed from inventory.

| State | Effect |
| --- | --- |
| `present` | Create/update the account; synchronize keys exclusively. Account expiry is cleared unless `expires` is supplied. |
| `absent` | Remove account and standard managed key file, remove role-owned sudo rule. Home preserved unless `remove_home: true`. |
| `locked` | For an existing account only: remove managed keys and role-owned sudo rule, expire the account and set nologin shell. Preserve account, home, groups and password hash. |
| `ignore` | Do not change the account. |

The `state` field is required. Use `state: present` to unlock a previously locked account and restore its configured shell, keys and sudo rule (if requested). Locking relies on normal Linux account-expiry enforcement (e.g. PAM) and the nologin shell; it does not terminate existing sessions, remove group-granted sudo rights, or guarantee revocation of external authentication mechanisms. The root account and other UID 0 accounts are never managed by this role. A root account definition is rejected. The `nobody` account cannot be locked or deleted; add names to `users_protected_accounts` to protect others against lock/delete.

Unknown user and group options are rejected. Inventory migration: remove obsolete options and use only the documented fields in `defaults/main.yml`.

## Global account defaults

```yaml
users_account_defaults:
  shell: /bin/bash
  append_groups: true
  create_home: true
  remove_home: false
```

All four fields are optional. The default mapping is empty, retaining the normal and system-account defaults. Explicit per-user values override these defaults. This is not host variable merging; provide your final inventory externally. Global shell/home defaults also apply to system accounts if configured, so override those fields explicitly as needed.

## Groups and IDs

```yaml
users_groups:
  - name: media
    gid: 1600
  - name: backup

users:
  - name: alice
    state: present
    ansible_groups: [servers]
    uid: 1500
    gid: 1500
    group: alice
    groups: [media, backup]
    append_groups: true
    authorized_keys: [desktop.pub]
```

`users_groups` creates/updates groups on each host where this variable is configured; use group_vars/host_vars to target different hosts. `group` ensures the primary group exists; `gid` without `group` uses the username for the primary group. Supplementary groups in `groups` are handled according to the global `users_missing_group_policy` setting, which applies to every selected user on the host:

| Policy | Behaviour when a supplementary group is missing |
| --- | --- |
| `skip_group` (default) | Ignore unavailable groups; create/update the user with the available ones. |
| `skip_user` | Skip all account changes, including SSH keys, sudo and the user's primary group. Existing accounts remain untouched. |
| `add_group` | Create missing supplementary groups with OS-assigned GIDs, then configure the user. |

```yaml
users_missing_group_policy: skip_group
users:
  - name: alice
    state: present
    all_hosts: true
    groups: [docker, video]
    authorized_keys: [desktop.pub]
  - name: bob
    state: present
    all_hosts: true
    groups: [backup]
    authorized_keys: [desktop.pub]
```

Set `users_missing_group_policy` in `group_vars`, `host_vars` or play variables to select a policy for the entire host. The former per-user `missing_group_policy` is no longer read; remove it from user definitions.

The policies apply only to `present` accounts, never to explicit lock/delete requests. `skip_user` checks groups already present at the start of the role, groups explicitly declared in `users_groups`, and that account's explicitly managed primary group. It does not depend on groups another user might create later in the same run; declare shared dependencies in `users_groups` for predictable results. Explicit `users_groups` remain independently managed even if a user is skipped. The skipped account's key files are not loaded. `skip_group` uses all available groups after group creation. `add_group` preserves existing or explicitly configured group IDs and does not delete groups later. Primary group creation is unchanged.

`append_groups: true` (default) adds available memberships and preserves other memberships; if none of the requested groups exist, existing memberships remain unchanged. `false` replaces supplementary memberships with the available requested groups, including clearing all supplementary memberships if the filtered list is empty. Omitting `groups` preserves existing memberships. Groups are not automatically deleted. IDs must be unique. Existing UID/GID conflicts are checked before application. `users_allow_id_changes: false` (default) permits assigning IDs to new accounts/groups, but rejects changing existing IDs. Set it to `true` only for an intentional migration; conflicts remain rejected, including swaps. Changing an existing UID/GID can leave ownership of files outside the home inconsistent; plan migrations separately. Assigning a different primary group is separate from changing a group ID. Shared supplementary groups should be declared in `users_groups`; the role reads available groups once after creating them rather than depending on private groups created later by other users.

## Sudo

The global policy determines what happens when a present user omits the `sudo` field:

| `users_sudo_policy` | Behaviour |
| --- | --- |
| `ignore` (default) | Preserve the role-owned rule |
| `allow` | Install the role-owned rule |
| `deny` | Remove the role-owned rule |

Explicit `sudo: true` or `sudo: false` overrides this policy. The role manages only `/etc/sudoers.d/ansible-users-<name>`, validates the requested rule before application and again before installation with `visudo`, and sets ownership to root and mode 0440. Password-required sudo is the default; `sudo_nopasswd: true` explicitly requests passwordless sudo.

Optional granular permissions restrict the role-owned rule to the listed commands:

```yaml
users:
  - name: serviceoperator
    state: present
    all_hosts: true
    sudo: true
    sudo_commands:
      - /usr/bin/systemctl status myservice.service
      - /usr/bin/systemctl restart myservice.service
```

If `sudo_commands` is omitted the rule allows all commands, as before. Command entries use absolute executable paths and optional literal arguments (no wildcard or raw sudoers syntax). A command without arguments is restricted to running without arguments. Review the allowed executables and service definitions carefully: allowed commands may provide broader privileges depending on their behavior. A command list and passwordless sudo require an effective allow policy.

Lock/delete removes the role-owned rule regardless of policy. Existing sudoers rules, groups and other privilege mechanisms are not altered. A password-required sudo rule does not set a password; configure authentication separately. Do not assume removing one rule revokes all privileges.

## SSH keys and restrictions

```yaml
users_ssh_key_groups:
  personal: [desktop.pub, laptop.pub]
  backup:
    - key: backup.pub
      options:
        - 'from="192.168.1.0/24"'
        - restrict

users:
  - name: alice
    state: present
    hosts: [ca, fr]
    ssh_key_groups: [personal, backup]
    authorized_keys: [extra.pub]
```

Groups and individual keys are combined. `sshKeyGroup` applies to all filenames for that user; include a trailing slash in the directory prefix. Exact duplicate key lines are removed; the same key material with differing comments/options is rejected to avoid ambiguity. Options are comma-joined in the final key line, using native OpenSSH authorized_keys syntax; newline injection is rejected but the semantic validity of options is the administrator's responsibility. All public keys for accounts being applied are resolved and checked with `ssh-keygen` before account changes. Missing explicitly configured files, and empty or malformed files (including an existing optional username file), fail rather than silently revoking access.

- If `authorized_keys` is omitted, no nonempty `ssh_key_groups` list is supplied and this is not a system account, optionally load `<username>.pub` from `ssh_key/` (with the `sshKeyGroup` prefix if specified). A missing optional file is ignored. Existing files are read without ignoring errors; unreadable or malformed files fail the playbook before account changes.
- `authorized_keys: []` disables the username convention; named key groups still apply. Explicit keys and nonempty named key groups also take precedence over the username convention.
- If no keys are resolved, remove the managed key file if present, for normal and system accounts alike. **Important:** a missing optional username file does not preserve manually installed keys under exclusive management.
- All complete key lines are passed together to `authorized_key` with `exclusive: true`. Unlisted keys in the managed file are removed.
- Only the standard `~/.ssh/authorized_keys` is synchronized. Alternative authorized-key files, certificates, `AuthorizedKeysCommand` and unrelated accounts are not managed. Existing symlinked/unsafe homes and key files are rejected or left untouched; review them manually. Always include your connection key if managing that account.

## System accounts and homes

```yaml
users:
  - name: myservice
    state: present
    ansible_groups: [servers]
    system: true
    home: /var/lib/myservice
    create_home: false
    authorized_keys: []
```

`system: true` is a creation-time option; it defaults to nologin shell, no home creation and no keys. Normal users default to `/bin/bash` and home creation; keys may be explicitly configured or discovered via the optional username convention. `home` sets the home path, `move_home: true` moves an existing home if the path changes, and `remove_home: true` deletes the home only in the absent state. Review the path and ownership before using home removal; do not use it on shared or important directories. Explicit keys require a real, account-owned home directory. Optional `comment` sets the account description (omission preserves it). Optional `expires: "2035-01-01"` sets the account expiration date using the YYYY-MM-DD format; omitting it for a present account clears expiration, consistent with state-based unlocking. Locking overrides the configured date. The role never sets, resets, locks or unlocks password hashes. Existing hashes are preserved when updating, locking or re-enabling accounts; account deletion removes the account and its password entry. A newly created account normally has no usable password until configured separately.

## Validation and testing

```bash
ansible-galaxy collection install -r requirements.yml
ansible-playbook -i inventory site.yml --limit testhost --check --diff
```

The role validates inventory, prepares selected users and groups, resolves SSH keys, and validates the complete plan before applying changes. It checks configured UID/GID collisions, local account/group identity, shells, requested sudo rules and existing homes scheduled for removal. NSS enumeration may not expose every remote identity; use local Unix accounts only. Runtime filesystem and operating system errors remain possible after changes begin.

`users_show_summary: true` (default) reports planned present/absent/locked account actions, ignored/unselected users, and skipped groups/accounts after application. The summary describes requested actions, not necessarily changes on the host (for instance, an already absent user is listed as absent).

Check mode validates inventory and key files; new users/groups are not actually created, so dependent key operations and user tasks requiring newly created groups cannot be fully simulated. Test two real runs on a disposable target before deploying. This role is not transactional across hosts: OS errors can occur after earlier tasks have applied.

Automated integration tests are supplied in `tests/` and invoked by `.github/workflows/test.yml`. They exercise state-only configuration, selection, key restrictions/exclusive revocation, group IDs, membership and all three missing-group policies, sudo, password hash preservation, locking/unlocking, protected accounts, empty keys, system accounts, home preservation/removal, missing/malformed keys, optional username key discovery and rejection of the old directory fallback, check mode and idempotence. Run them only in a disposable Linux container:

```bash
docker run --rm -v "$PWD:/role:ro" python:3.12-slim-bookworm sh -ec '
  apt-get update && apt-get install -y sudo openssh-client passwd
  pip install "ansible-core>=2.19,<2.21"
  ansible-galaxy collection install -r /role/requirements.yml
  USERS_TEST_DISPOSABLE=1 bash /role/tests/run.sh
'
```
