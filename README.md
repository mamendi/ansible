# RHEL 9 Ansible Automation

Production-ready Ansible repo for managing a RHEL 9 fleet split across
**production** and **non-production** environments, with sudo access scoped
per-team (DevOps, Security, Postgres).

## Why this structure

### 0. Inventory comes from Satellite, not from files in this repo

There are no `hosts.ini` files. Both environments use the
`theforeman.foreman.foreman` dynamic inventory plugin, configured in
`inventory/production/foreman.yml` and
`inventory/non_production/foreman.yml`. Hosts and their group membership
are read from Satellite at run time, so adding a host to a host collection
in Satellite is the only step needed to bring it under management — there
is no inventory file to update and no drift between the two.

Groups are derived from **Satellite host collections**, lowercased with
spaces turned into underscores:

| Satellite host collection | Ansible group       |
| ------------------------- | ------------------- |
| `Production`              | `production`        |
| `Development`             | `development`       |
| `Stage`                   | `stage`             |
| `Test`                    | `test`              |
| `Postgres Servers`        | `postgres_servers`  |
| `Satellite Servers`       | `satellite_servers` |

Groups that have no host collection of their own (`devops_servers`,
`security_servers`, `web_servers`, `app_servers`, `db_servers`,
`security_appliances`) are driven by two **Satellite host parameters** you
set on the host or host group: `ansible_team` and `ansible_function`. The
value of each is the literal Ansible group name. Hosts missing them land in
`unowned_servers` / `unclassified`, so gaps are visible in
`make inventory`.

### 1. Environment is still the top-level split

```
inventory/
  production/foreman.yml       <- host_collection = "Production"
  non_production/foreman.yml   <- host_collection ^ ("Development", "Stage", "Test")
```

Each environment is a **completely separate inventory directory** (own
Satellite query, own group_vars, own host_vars, own vault password). This
is deliberate:

- You can never accidentally run a playbook against prod when you meant
  non-prod. The `host_filters` in each config make it impossible for a
  non-prod host to appear in the production inventory at all, so a typo in
  `--limit` has nothing to cross over to. This is the same guarantee the
  old separate `hosts.ini` files gave, enforced by the Satellite query
  instead of by hand-maintained files.
- Each environment can have its own Vault password / secrets, rotated and
  stored independently.
- `ansible.cfg` does **not** set a default inventory. You always pass
  `-i inventory/production` or `-i inventory/non_production` explicitly
  (or use the `Makefile` targets below, which do this for you). This forces
  a conscious choice every time you run something against prod.

### 2. Team ownership is modeled as inventory groups, with vars scoping sudo

Within each environment, hosts are grouped both **by team that owns them**
and **by function**:

```
devops_servers      <- DevOps team has sudo here
security_servers    <- Security team has sudo here
postgres_servers    <- Postgres team has sudo here

web_servers         <- functional group, cuts across team groups
app_servers
db_servers
```

Each team group has a matching `group_vars/<team>_servers.yml` file that
defines:

- `team_admin_group` — the Linux group created on those hosts
- `team_admin_users` — the list of users + SSH keys for that team
- `team_sudo_nopasswd` — whether sudo requires a password on that team's
  boxes

The `team_sudo_access` role (see `roles/`) reads these vars and:

1. Creates the team's admin group
2. Creates/maintains the team's users
3. Deploys their SSH keys
4. Writes a **scoped** `/etc/sudoers.d/<team>_team` file

Because `group_vars` only apply to hosts inside that inventory group, this
means: DevOps users and their sudoers file only ever get pushed to
`devops_servers` hosts, Security only to `security_servers`, Postgres only
to `postgres_servers`. A host can belong to at most one "owning" team group
at a time, which keeps the sudo boundary unambiguous. If a host genuinely
needs two teams to have sudo, add it to both groups — the role will just
run twice and create two scoped sudoers files, one per team.

### 3. Why not just one inventory filtered at run time?

You could point a single Satellite inventory at the whole fleet and rely on
`--limit production`. Many shops do this. We keep two scoped configs
instead because:

- It's much harder to accidentally target prod — a forgotten or misspelled
  `--limit` yields *no hosts*, not *all hosts*
- Vault secrets are cleanly separated per environment
- CI/CD pipelines can grant different Satellite credentials and approval
  gates per inventory directory

The tradeoff: slightly more duplication in `group_vars` between
`production/` and `non_production/`. In practice the duplication is small
(team membership, sudo policy) and worth the safety.

## Layout

```
ansible-rhel9/
├── ansible.cfg
├── Makefile
├── requirements.yml
├── inventory/
│   ├── production/
│   │   ├── foreman.yml          <- Satellite query, prod-scoped
│   │   ├── group_vars/
│   │   │   ├── all.yml
│   │   │   ├── devops_servers.yml
│   │   │   ├── security_servers.yml
│   │   │   └── postgres_servers.yml
│   │   └── host_vars/
│   └── non_production/
│       ├── foreman.yml          <- Satellite query, non-prod-scoped
│       ├── group_vars/
│       │   ├── all.yml
│       │   ├── devops_servers.yml
│       │   ├── security_servers.yml
│       │   └── postgres_servers.yml
│       └── host_vars/
├── playbooks/
│   ├── site.yml
│   ├── baseline.yml
│   ├── team_access.yml
│   ├── patch_rhel9.yml
│   ├── hardening.yml
│   ├── firewall.yml
│   ├── solarwinds_install.yml
│   └── deploy_app.yml
└── roles/
    ├── baseline/
    └── team_sudo_access/
```

## First-time setup

```bash
cd ansible-rhel9

# Installs theforeman.foreman, which provides the Satellite inventory
# plugin. Nothing in this repo works without it.
ansible-galaxy collection install -r requirements.yml

# Satellite credentials -- the inventory reads these from the environment
# so they never land in git (.satellite_env is gitignored):
cat > .satellite_env <<'EOF'
export SATELLITE_URL=https://satellite.example.com
export SATELLITE_USER=ansible_svc
export SATELLITE_PASSWORD=replace-me
EOF
chmod 600 .satellite_env
source .satellite_env

# Confirm Satellite is reachable and hosts land in the groups you expect:
make inventory ENV=non_production

# Put real usernames + SSH public keys into:
vim inventory/production/group_vars/devops_servers.yml
vim inventory/production/group_vars/security_servers.yml
vim inventory/production/group_vars/postgres_servers.yml
# (repeat for non_production/)

# Create a vault password file (keep this OUT of git):
echo 'super-secret-vault-password' > .vault_pass.production
echo 'super-secret-vault-password' > .vault_pass.non_production
chmod 600 .vault_pass.*

# Create the encrypted vault holding the SNMPv3 credentials (see below):
ansible-vault create --vault-password-file .vault_pass.production \
  inventory/production/group_vars/all/vault.yml
ansible-vault create --vault-password-file .vault_pass.non_production \
  inventory/non_production/group_vars/all/vault.yml
```

## Secrets

Each environment's `group_vars/all/` is a **directory**, not a single file:

```
group_vars/all/
├── vars.yml     <- plaintext, committed, readable in review
└── vault.yml    <- ansible-vault encrypted, committed as ciphertext
```

`vault.yml` holds only `vault_`-prefixed variables. `vars.yml` maps them
onto the names playbooks actually use:

```yaml
# vars.yml (plaintext)
snmpv3_user:      "{{ vault_snmpv3_user }}"
snmpv3_auth_pass: "{{ vault_snmpv3_auth_pass }}"
snmpv3_priv_pass: "{{ vault_snmpv3_priv_pass }}"
```

The indirection is deliberate. Encrypted files are opaque — you can't
grep them, diff them, or tell in review which variables a change touched.
Keeping the *names* in plaintext and only the *values* encrypted means
`grep -r snmpv3_auth_pass` still finds everything, while the credential
itself never appears in git.

`vault.yml` should contain:

```yaml
---
vault_snmpv3_user: snmpadmin
vault_snmpv3_auth_pass: <SHA auth passphrase, 8+ chars>
vault_snmpv3_priv_pass: <AES privacy passphrase, 8+ chars>
```

Use **different credentials per environment** — separate vaults with
separate passwords is the entire point of the prod/non-prod split.

```bash
# Edit an existing vault (decrypts to $EDITOR, re-encrypts on save)
ansible-vault edit --vault-password-file .vault_pass.production \
  inventory/production/group_vars/all/vault.yml

# Read it without editing
ansible-vault view --vault-password-file .vault_pass.production \
  inventory/production/group_vars/all/vault.yml

# Rotate the vault password itself
ansible-vault rekey --vault-password-file .vault_pass.production \
  --new-vault-password-file .vault_pass.production.new \
  inventory/production/group_vars/all/vault.yml
```

Never run `ansible-vault decrypt` on a file in the repo — it rewrites it
in place as plaintext and it's one `git commit` away from being permanent.
Use `view` or `edit` instead.

Note that `ansible-inventory` and `make ping` also need the vault password
once `group_vars` contains encrypted files, since parsing the inventory
means loading those vars. The `make` targets pass
`--vault-password-file` automatically when `.vault_pass.<env>` exists.

## Common operations

```bash
# What is Satellite actually returning, and which groups did hosts land in?
make inventory ENV=production

# Same, ignoring the 15-minute inventory cache (use after editing host
# collections or host parameters in Satellite)
make refresh-inventory ENV=production

# Connectivity check
make ping ENV=production
make ping ENV=non_production

# Push team sudo/user access (safe to re-run, idempotent)
make team-access ENV=production

# Apply baseline config (timezone, chrony, SELinux, firewalld, packages)
make baseline ENV=production

# Dry run patching against prod web tier only, one host at a time
ansible-playbook -i inventory/production playbooks/patch_rhel9.yml \
  --limit web_servers --check --diff

# Real patch run
make patch ENV=production
```

## Notes

- Satellite inventory results are cached for 15 minutes
  (`[inventory]` in `ansible.cfg`). If a host you just added in Satellite
  doesn't show up, use `make refresh-inventory` or append
  `--flush-cache` to your `ansible-playbook` command.
- `any_unparsed_is_failed = True` is set so an unreachable Satellite or a
  bad credential fails loudly. Without it you'd get an empty inventory and
  a "no hosts matched" message, which reads like a successful no-op.
- `serial` + `max_fail_percentage: 0` is used in `patch_rhel9.yml` and
  `deploy_app.yml` so a bad host halts the whole rollout instead of
  cascading.
- Replace the `rhel-lockdown.rhel9_cis` role usage in `hardening.yml` with
  `rhel-system-roles.security_policy` if you'd rather use the RPM-packaged,
  Red Hat-supported content instead of the community CIS role — both are
  referenced in comments.
- All playbooks assume an `ansible_svc` service account with key-based SSH
  already provisioned during host bootstrap (e.g., via kickstart/cloud-init)
  — this repo manages *ongoing* config, not initial bootstrap.
