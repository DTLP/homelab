VERSION ?= 2026.11.0
NAMESPACE ?= auth
KUBE_VERSION ?= 1.37.2

.PHONY: get-upstream

get-upstream:
	helm repo add authentik https://charts.goauthentik.io >/dev/null 2>&1 || true
	helm repo update authentik
	helm template authentik authentik/authentik \
		--version $(VERSION) \
		--kube-version $(KUBE_VERSION) \
		--namespace $(NAMESPACE) \
		--values values.yaml \
		> upstream/authentik.yaml
