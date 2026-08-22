# Usage: make <target> ENV=production|non_production
ENV ?= non_production
INV  = inventory/$(ENV)
VAULT_PASS_FILE = .vault_pass.$(ENV)

VAULT_OPT =
ifneq (,$(wildcard $(VAULT_PASS_FILE)))
VAULT_OPT = --vault-password-file $(VAULT_PASS_FILE)
endif

.PHONY: ping baseline team-access patch hardening firewall deploy site solarwinds \
        check-prod-guard check-satellite-env inventory refresh-inventory

# Simple guard so `make patch` (no ENV) never silently defaults to prod
check-prod-guard:
	@if [ "$(ENV)" = "production" ]; then \
		read -p "You are targeting PRODUCTION. Type 'yes' to continue: " ans; \
		[ "$$ans" = "yes" ] || (echo "Aborted." && exit 1); \
	fi

# Inventory now comes from Satellite, so a missing credential means an
# empty host list rather than an obvious error. Fail loudly up front.
check-satellite-env:
	@for v in SATELLITE_URL SATELLITE_USER SATELLITE_PASSWORD; do \
		eval "val=\$$$$v"; \
		[ -n "$$val" ] || (echo "$$v is not set -- source your .satellite_env first." && exit 1); \
	done

# Show what Satellite is actually returning, and which groups each
# host landed in. Run this after changing host collections.
# VAULT_OPT is needed even here: group_vars/all/vault.yml is encrypted,
# and parsing the inventory means loading those vars.
inventory: check-satellite-env
	ansible-inventory -i $(INV) --graph $(VAULT_OPT)

# Same, but bypass the 15-minute inventory cache.
refresh-inventory: check-satellite-env
	ansible-inventory -i $(INV) --graph --flush-cache $(VAULT_OPT)

ping: check-satellite-env
	ansible all -i $(INV) -m ping $(VAULT_OPT)

baseline: check-satellite-env check-prod-guard
	ansible-playbook -i $(INV) playbooks/baseline.yml $(VAULT_OPT)

team-access: check-satellite-env check-prod-guard
	ansible-playbook -i $(INV) playbooks/team_access.yml $(VAULT_OPT)

patch: check-satellite-env check-prod-guard
	ansible-playbook -i $(INV) playbooks/patch_rhel9.yml $(VAULT_OPT)

hardening: check-satellite-env check-prod-guard
	ansible-playbook -i $(INV) playbooks/hardening.yml $(VAULT_OPT)

firewall: check-satellite-env check-prod-guard
	ansible-playbook -i $(INV) playbooks/firewall.yml $(VAULT_OPT)

deploy: check-satellite-env check-prod-guard
	ansible-playbook -i $(INV) playbooks/deploy_app.yml $(VAULT_OPT)

site: check-satellite-env check-prod-guard
	ansible-playbook -i $(INV) playbooks/site.yml $(VAULT_OPT)

solarwinds: check-satellite-env check-prod-guard
	ansible-playbook -i $(INV) playbooks/solarwinds_install.yml $(VAULT_OPT)
