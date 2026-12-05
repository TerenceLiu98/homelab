#!/usr/bin/env sh
set -eu

MASTER_IP="${MASTER_IP:-192.168.2.153}"
# External IP advertised for the control-plane node (ingress/loadbalancer egress).
# The optiplex5060's Tailscale IP is 100.88.135.20; keep node-ip on the intranet
# while exposing ingress over Tailscale.
MASTER_EXTERNAL_IP="${MASTER_EXTERNAL_IP:-100.88.135.20}"
WORKER_IPS="${WORKER_IPS-192.168.2.148 192.168.2.197}"
REMOTE_USER="${REMOTE_USER:-terenceliu}"
[ -z "${REMOTE_SSH:-}" ] && REMOTE_SSH="ssh -F /dev/null -o StrictHostKeyChecking=no"
INSTALL_HELM="${INSTALL_HELM:-1}"
UNINSTALL_PREVIOUS="${UNINSTALL_PREVIOUS:-1}"
CILIUM_VERSION="${CILIUM_VERSION:-1.20.5}"
CILIUM_MTU="${CILIUM_MTU:-1500}"
K3S_VERSION="${INSTALL_K3S_VERSION:-}"
WORKER_DATA_DIR="${WORKER_DATA_DIR:-/srv/k3s-agent}"

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this script as root on optiplex5060." >&2
  exit 1
fi

KUBECTL="kubectl"
if command -v k3s >/dev/null 2>&1; then
  KUBECTL="k3s kubectl"
fi

if ! command -v helm >/dev/null 2>&1; then
  echo "helm is required. Install it first (scripts/install-host-tools-arch.sh)." >&2
  exit 1
fi

uninstall_node() {
  ip="$1"
  ${REMOTE_SSH} "${REMOTE_USER}@${ip}" "if command -v k3s >/dev/null 2>&1; then if [ -x /usr/local/bin/k3s-agent-uninstall.sh ]; then sudo /usr/local/bin/k3s-agent-uninstall.sh; else sudo k3s-killall.sh || true; fi; fi; for table in nat filter mangle raw; do for chain in OLD_CILIUM_PRE_nat OLD_CILIUM_POST_nat OLD_CILIUM_OUTPUT_nat OLD_CILIUM_INPUT OLD_CILIUM_OUTPUT OLD_CILIUM_FORWARD; do if sudo iptables -t \"\$table\" -S \"\$chain\" >/dev/null 2>&1; then sudo iptables -t \"\$table\" -F \"\$chain\" || true; sudo iptables -t \"\$table\" -X \"\$chain\" || true; fi; done; done"
}

cleanup_old_cilium_chains() {
  for table in nat filter mangle raw; do
    for chain in OLD_CILIUM_PRE_nat OLD_CILIUM_POST_nat OLD_CILIUM_OUTPUT_nat OLD_CILIUM_INPUT OLD_CILIUM_OUTPUT OLD_CILIUM_FORWARD; do
      if iptables -t "$table" -S "$chain" >/dev/null 2>&1; then
        iptables -t "$table" -F "$chain" || true
        iptables -t "$table" -X "$chain" || true
      fi
    done
  done
}

if [ "$UNINSTALL_PREVIOUS" = "1" ]; then
  if [ -x /usr/local/bin/k3s-uninstall.sh ]; then
    /usr/local/bin/k3s-uninstall.sh || true
  fi

  for ip in $WORKER_IPS; do
    uninstall_node "$ip"
  done
fi

cleanup_old_cilium_chains

if [ "${SKIP_HOST_STORAGE_CHECK:-0}" != "1" ]; then
  if [ ! -d /srv/k3s-data/gluster/mounts/gv0 ]; then
    echo "Host JuiceFS Gluster mount not found: /srv/k3s-data/gluster/mounts/gv0" >&2
    echo "Run scripts/prepare-host-storage.sh --device /dev/sda --yes first, or set SKIP_HOST_STORAGE_CHECK=1 to continue." >&2
    exit 1
  fi
fi

curl -sfL https://get.k3s.io | \
  INSTALL_K3S_EXEC="server --node-ip ${MASTER_IP} --node-external-ip ${MASTER_EXTERNAL_IP} --advertise-address ${MASTER_IP} --tls-san ${MASTER_IP},${MASTER_EXTERNAL_IP} --flannel-backend=none --disable-network-policy --disable local-storage --write-kubeconfig-mode 0644" \
  sh -

if command -v k3s >/dev/null 2>&1; then
  KUBECTL="k3s kubectl"
fi

if [ "$INSTALL_HELM" = "1" ]; then
  helm upgrade --install cilium cilium --repo https://helm.cilium.io --version "${CILIUM_VERSION}" --namespace kube-system --create-namespace \
    --kubeconfig /etc/rancher/k3s/k3s.yaml \
    --set k8sServiceHost="${MASTER_IP}" \
    --set k8sServicePort=6443 \
    --set ipam.mode=kubernetes \
    --set mtu="${CILIUM_MTU}" \
    --set operator.replicas=1 \
    --set prometheus.enabled=true \
    --set prometheus.port=9962 \
    --set operator.prometheus.enabled=true \
    --set cni.exclusive=false \
    --set cni.confPath=/etc/cni/net.d \
    --set cni.binPath=/opt/cni/bin
  if command -v cilium >/dev/null 2>&1; then
    cilium status --wait
  else
    echo "cilium CLI not found, waiting for Cilium pods to become Ready."
    ${KUBECTL} -n kube-system wait --for=condition=ready pod -l app.kubernetes.io/name=cilium --timeout=180s
  fi
fi

for ip in $WORKER_IPS; do
  NODE_TOKEN="$(cat /var/lib/rancher/k3s/server/node-token)"
  ${REMOTE_SSH} "${REMOTE_USER}@${ip}" "curl -sfL https://get.k3s.io | K3S_URL=https://${MASTER_IP}:6443 K3S_TOKEN='${NODE_TOKEN}' INSTALL_K3S_VERSION='${K3S_VERSION}' INSTALL_K3S_EXEC='agent --node-ip ${ip} --node-external-ip ${ip} --data-dir ${WORKER_DATA_DIR} --node-label kubeflow-compute=true --node-taint workload=kubeflow:NoSchedule --kubelet-arg image-gc-high-threshold=75 --kubelet-arg image-gc-low-threshold=65 --kubelet-arg eviction-hard=memory.available<1Gi,nodefs.available<10%,imagefs.available<15%' sh -"
done

scripts/prepare-host-redis.sh "${MASTER_IP}"
scripts/apply-storage-now.sh

echo "k3s redeploy complete. Run:"
echo "  sudo k3s kubectl get nodes -o wide"
echo "  sudo k3s kubectl -n kube-system get pods -l app.kubernetes.io/name=cilium"
echo "  sudo k3s kubectl -n kube-system get pods -l app.kubernetes.io/name=juicefs-csi-driver"
echo "  sudo k3s kubectl get storageclass"
