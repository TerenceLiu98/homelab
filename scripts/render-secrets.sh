#!/usr/bin/env sh
set -eu

cd "$(dirname "$0")/.."
. scripts/load-env.sh

JUICEFS_SECRET_NAME="${JUICEFS_SECRET_NAME:-juicefs-sc-secret}"
JUICEFS_SECRET_NAMESPACE="${JUICEFS_SECRET_NAMESPACE:-kube-system}"
JUICEFS_STORAGE="${JUICEFS_STORAGE:-gluster}"
JUICEFS_BUCKET="${JUICEFS_BUCKET:-${JUICEFS_OBJECT_PATH:-192.168.2.153/gv0/juicefs-objects}}"
JUICEFS_ENVS="${JUICEFS_ENVS:-{JFS_DROP_OSCACHE: 1}}"

require_env \
  BASE_DOMAIN \
  GITHUB_CLIENT_ID \
  GITHUB_CLIENT_SECRET \
  ARGO_DEX_CLIENT_SECRET \
  DEX_LOCAL_ADMIN_EMAIL \
  DEX_LOCAL_ADMIN_USERNAME \
  DEX_LOCAL_ADMIN_BCRYPT_HASH \
  GRAFANA_OIDC_CLIENT_SECRET \
  GRAFANA_ADMIN_PASSWORD \
  JUICEFS_NAME \
  JUICEFS_META_PASSWORD \
  JUICEFS_META_HOST \
  JUICEFS_BUCKET

mkdir -p rendered

cat > rendered/secrets.yaml <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: identity
---
apiVersion: v1
kind: Namespace
metadata:
  name: storage
---
apiVersion: v1
kind: Namespace
metadata:
  name: monitoring
---
apiVersion: v1
kind: Secret
metadata:
  name: dex-config
  namespace: identity
type: Opaque
stringData:
  config.yaml: |
    issuer: https://auth.${BASE_DOMAIN}
    storage:
      type: sqlite3
      config:
        file: /var/dex/dex.db
    web:
      http: 0.0.0.0:5556
    oauth2:
      skipApprovalScreen: true
    enablePasswordDB: true
    staticPasswords:
      - email: "${DEX_LOCAL_ADMIN_EMAIL}"
        username: "${DEX_LOCAL_ADMIN_USERNAME}"
        userID: "local-admin"
        hash: "${DEX_LOCAL_ADMIN_BCRYPT_HASH}"
    staticClients:
      - id: argo-cd
        name: Argo CD
        secret: "${ARGO_DEX_CLIENT_SECRET}"
        redirectURIs:
          - https://argo.${BASE_DOMAIN}/auth/callback
      - id: grafana
        name: Grafana
        secret: "${GRAFANA_OIDC_CLIENT_SECRET}"
        redirectURIs:
          - https://grafana.${BASE_DOMAIN}/login/generic_oauth
    connectors:
      - type: github
        id: github
        name: GitHub
        config:
          clientID: "${GITHUB_CLIENT_ID}"
          clientSecret: "${GITHUB_CLIENT_SECRET}"
          redirectURI: https://auth.${BASE_DOMAIN}/callback
          useLoginAsID: true
          loadAllGroups: false
---
apiVersion: v1
kind: Secret
metadata:
  name: grafana-oauth-dex
  namespace: monitoring
type: Opaque
stringData:
  client-id: "grafana"
  client-secret: "${GRAFANA_OIDC_CLIENT_SECRET}"
---
apiVersion: v1
kind: Secret
metadata:
  name: grafana-admin
  namespace: monitoring
type: Opaque
stringData:
  admin-user: "admin"
  admin-password: "${GRAFANA_ADMIN_PASSWORD}"
---
apiVersion: v1
kind: Secret
metadata:
  name: ${JUICEFS_SECRET_NAME}
  namespace: ${JUICEFS_SECRET_NAMESPACE}
type: Opaque
stringData:
  name: "${JUICEFS_NAME}"
  metaurl: "redis://:${JUICEFS_META_PASSWORD}@${JUICEFS_META_HOST}:6379/1"
  storage: "${JUICEFS_STORAGE}"
  bucket: "${JUICEFS_BUCKET}"
  envs: "${JUICEFS_ENVS}"
EOF

echo "Rendered rendered/secrets.yaml"
