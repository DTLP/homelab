TALENV := talenv.yaml
NODES := 192.168.0.30 192.168.0.40 192.168.0.41 192.168.0.42 192.168.0.43
HOSTS := master-0 worker-0 worker-1 worker-2 worker-3

.PHONY: help genconfig apply-config sync etcd-snapshot upgrade-k8s upgrade-talos rebalance

help:
	@echo "Talos cluster management targets"
	@echo ""
	@echo "  genconfig                  Regenerate machine configs (talhelper genconfig)"
	@echo "  apply-config [NODE=...]    Apply config to nodes. NODE accepts an IP or hostname;"
	@echo "                             omit NODE to apply to all nodes."
	@echo "  sync                       genconfig + apply-config"
	@echo "  etcd-snapshot              Write an etcd snapshot to _out/etcd"
	@echo "                             (runs automatically before upgrades)"
	@echo "  upgrade-k8s                Upgrade Kubernetes control plane to KUBERNETES_VERSION"
	@echo "                             (DRY_RUN=1 to dry run first)"
	@echo "  upgrade-talos              Upgrade nodes to TALOS_VERSION, skipping nodes already on it"
	@echo "  rebalance                  Trigger the descheduler and re-apply CoreDNS anti-affinity"
	@echo ""
	@echo "apply-config options:"
	@echo "  make apply-config                     apply to all nodes"
	@echo "  make apply-config NODE=master-0       apply to one node by hostname"
	@echo "  make apply-config NODE=192.168.0.30   apply to one node by IP"

genconfig:
	@talhelper genconfig
	@# The cluster's etcd encryption key is named key2, but talhelper emits
	@# key1. Applying key1 leaves every existing Secret undecryptable.
	@sed -i 's/name: key1/name: key2/' clusterconfig/homelab-master-0.yaml

apply-config:
	@[ -z "$(NODE)" ] || echo "==> applying to node $(NODE) only"; \
	for pair in $(join $(addsuffix =,$(NODES)),$(HOSTS)); do \
		node=$${pair%%=*}; host=$${pair#*=}; \
		if [ -n "$(NODE)" ] && [ "$$node" != "$(NODE)" ] && [ "$$host" != "$(NODE)" ]; then \
			continue; \
		fi; \
		file=clusterconfig/homelab-$$host.yaml; \
		if [ -f "$$file" ]; then \
			echo "==> applying config to $$node ($$host)"; \
			talosctl apply-config -n $$node -f $$file; \
		else \
			echo "==> skipping $$node: no config file $$file"; \
		fi; \
	done

sync: genconfig apply-config

ETCD_SNAPSHOT_DIR := _out/etcd

etcd-snapshot:
	@mkdir -p $(ETCD_SNAPSHOT_DIR)
	@talosctl etcd snapshot \
		"$(ETCD_SNAPSHOT_DIR)/etcd-$$(date -u +%Y%m%dT%H%M%SZ).snapshot" \
		-n 192.168.0.30

upgrade-k8s: etcd-snapshot
	@KUBERNETES_VERSION=$$(grep '^KUBERNETES_VERSION' $(TALENV) | cut -d ':' -f2 | tr -d ' ') && \
	DRY=$$([ -n "$(DRY_RUN)" ] && echo --dry-run || true) && \
	talosctl upgrade-k8s --to $$KUBERNETES_VERSION -n 192.168.0.30 $$DRY

# Draining blocks on the Longhorn instance-manager pods, which cannot be
# evicted within the drain timeout. Skip the drain for every node and let
# Kubernetes and Longhorn recover after the reboot.
upgrade-talos: etcd-snapshot
	@TALOS_VERSION=$$(grep '^TALOS_VERSION' $(TALENV) | cut -d ':' -f2 | tr -d ' ') && \
	for node in $(NODES); do \
		current=$$(talosctl version --short -n $$node 2>/dev/null | grep -A3 '^Server:' | grep 'Tag:' | tr -d ' ' | cut -d ':' -f2); \
		if [ "$$current" = "$$TALOS_VERSION" ]; then \
			echo "skipping node $$node. already on $$TALOS_VERSION"; \
		else \
			image=$$(talosctl -n $$node get machineconfig -o yaml 2>/dev/null | sed -n 's/.*image: \([^ \\]*installer[^ \\]*\).*/\1/p' | head -1); \
			image=$${image%:*}; \
			if [ -z "$$image" ]; then echo "could not determine installer image for $$node"; exit 1; fi; \
			drain="--drain=false"; \
			echo "upgrading node $$node to $$TALOS_VERSION using $$image:$$TALOS_VERSION"; \
			talosctl upgrade --wait=false $$drain -n $$node --image "$$image:$$TALOS_VERSION" & upgrade_pid=$$!; \
			echo "waiting for $$node to reboot into $$TALOS_VERSION"; \
			deadline=$$(($$(date +%s) + 600)); \
			until talosctl version --short -n $$node 2>/dev/null | grep -q "Tag:.*$$TALOS_VERSION"; do \
				if [ $$(date +%s) -ge $$deadline ]; then echo "timed out waiting for $$node"; kill $$upgrade_pid 2>/dev/null; exit 1; fi; \
				sleep 5; \
			done; \
			kill $$upgrade_pid 2>/dev/null; wait $$upgrade_pid 2>/dev/null; \
			host=$$(kubectl get nodes -o wide --no-headers | awk -v ip="$$node" '$$6==ip {print $$1}'); \
			if [ -z "$$host" ]; then echo "could not find Kubernetes node for $$node"; exit 1; fi; \
			echo "waiting for $$host to be Ready and schedulable"; \
			kubectl wait --for=condition=Ready node/"$$host" --timeout=300s; \
			kubectl uncordon "$$host" >/dev/null 2>&1 || true; \
		fi; \
	done
	@for host in $(HOSTS); do kubectl uncordon $$host >/dev/null 2>&1 || true; done
	@$(MAKE) --no-print-directory rebalance

# Rebalance after an upgrade. The descheduler moves pods off the nodes that
# collected them while the other nodes were rebooting, and the CoreDNS
# anti-affinity is re-applied because Talos owns that Deployment.
rebalance:
	@job="descheduler-manual-$$(date +%s)"; \
	echo "==> triggering descheduler job $$job"; \
	kubectl -n kube-system create job --from=cronjob/descheduler "$$job"; \
	../scripts/coredns-spread.sh
