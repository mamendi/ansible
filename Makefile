# Usage: make <target> ENV=production|non_production
ENV ?= non_production
INV  = inventory/$(ENV)
VAULT_PASS_FILE = .vault_pass.$(ENV)

VAULT_OPT =
ifneq (,$(wildcard $(VAULT_PASS_FILE)))
VAULT_OPT = --vault-password-file $(VAULT_PASS_FILE)
endif

.PHONY: ping baseline team-access patch hardening firewall deploy site check-prod-guard

# Simple guard so `make patch` (no ENV) never silently defaults to prod
check-prod-guard:
	@if [ "$(ENV)" = "production" ]; then \
		read -p "You are targeting PRODUCTION. Type 'yes' to continue: " ans; \
		[ "$$ans" = "yes" ] || (echo "Aborted." && exit 1); \
	fi

ping:
	ansible all -i $(INV) -m ping

baseline: check-prod-guard
	ansible-playbook -i $(INV) playbooks/baseline.yml $(VAULT_OPT)

team-access: check-prod-guard
	ansible-playbook -i $(INV) playbooks/team_access.yml $(VAULT_OPT)

patch: check-prod-guard
	ansible-playbook -i $(INV) playbooks/patch_rhel9.yml $(VAULT_OPT)

hardening: check-prod-guard
	ansible-playbook -i $(INV) playbooks/hardening.yml $(VAULT_OPT)

firewall: check-prod-guard
	ansible-playbook -i $(INV) playbooks/firewall.yml $(VAULT_OPT)

deploy: check-prod-guard
	ansible-playbook -i $(INV) playbooks/deploy_app.yml $(VAULT_OPT)

site: check-prod-guard
	ansible-playbook -i $(INV) playbooks/site.yml $(VAULT_OPT)
