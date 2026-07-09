# RHEL 9 Ansible Automation

Production-ready Ansible repo for managing a RHEL 9 fleet split across
**production** and **non-production** environments, with sudo access scoped
per-team (DevOps, Security, Postgres).

## Why this structure

### 1. Environment is the top-level split, not a group inside one inventory

```
inventory/
  production/
  non_production/
```

Each environment is a **completely separate inventory directory** (own
hosts file, own group_vars, own host_vars, own vault password). This is
deliberate:

- You can never accidentally run a playbook against prod when you meant
  non-prod — there's no shared inventory file where a typo in `--limit`
  could cross the line.
- Each environment can have its own Vault password / secrets, rotated and
  stored independently.
- `ansible.cfg` does **not** set a default inventory. You always pass
  `-i inventory/production` or `-i inventory/non_production` explicitly
  (or use the `Makefile` targets below, which do this for you). This forces
  a conscious choice every time you run something against prod.

### 2. Team ownership is modeled as inventory groups, with vars scoping sudo

Inside each environment, hosts are grouped both **by team that owns them**
and **by function**:

```
[devops_servers]      <- DevOps team has sudo here
[security_servers]    <- Security team has sudo here
[postgres_servers]    <- Postgres team has sudo here

[web_servers]         <- functional group, cuts across team groups
[app_servers]
[db_servers]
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

### 3. Why not just one inventory with an `env` variable?

You could merge prod/non-prod into one inventory and tag hosts with
`environment: production`. Many shops do this. We chose physical separation
instead because:

- It's much harder to accidentally target prod (no shared file to fat-finger)
- Vault secrets are cleanly separated per environment
- CI/CD pipelines can grant different credentials/approval gates per
  inventory directory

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
│   │   ├── hosts.ini
│   │   ├── group_vars/
│   │   │   ├── all.yml
│   │   │   ├── devops_servers.yml
│   │   │   ├── security_servers.yml
│   │   │   └── postgres_servers.yml
│   │   └── host_vars/
│   └── non_production/
│       ├── hosts.ini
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
│   └── deploy_app.yml
└── roles/
    ├── baseline/
    └── team_sudo_access/
```

## First-time setup

```bash
cd ansible-rhel9
ansible-galaxy collection install -r requirements.yml

# Edit the hosts files for your real fleet:
vim inventory/production/hosts.ini
vim inventory/non_production/hosts.ini

# Put real usernames + SSH public keys into:
vim inventory/production/group_vars/devops_servers.yml
vim inventory/production/group_vars/security_servers.yml
vim inventory/production/group_vars/postgres_servers.yml
# (repeat for non_production/)

# Create a vault password file (keep this OUT of git):
echo 'super-secret-vault-password' > .vault_pass.production
echo 'super-secret-vault-password' > .vault_pass.non_production
chmod 600 .vault_pass.*
```

## Common operations

```bash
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
