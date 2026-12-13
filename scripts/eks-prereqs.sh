#!/usr/bin/env bash
# EKS 에 처음 올릴 때 손으로 넣는 것 전부 : 비밀값 · 마이그레이션 SQL · 쇼핑몰 pg-stub 응답 (eks/README.md 6절)
#   비밀값은 이 스크립트가 무작위로 만들어 클러스터에만 넣는다. 화면 · 파일 · 레포 어디에도 안 남긴다
#   이미 있으면 다시 만들지 않는다 : PG · CH · MySQL 은 첫 기동 때 그 값으로 계정을 만들므로 바꾸면 못 붙는다
#   External Secrets 가 들어오면 이 스크립트의 비밀값 부분은 없어진다 (ADR #62)
#
#   쓰는 법 : AWS_PROFILE=monimo scripts/eks-prereqs.sh
#   관리자 비밀번호 보기 : kubectl -n apm get secret monimo-admin -o jsonpath='{.data.ADMIN_PASSWORD}' | base64 -d
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BACKEND_DIR=${BACKEND_DIR:-$ROOT/../monimo-backend}
SHOP_DIR=${SHOP_DIR:-$ROOT/../monimo-shop}
ADMIN_EMAIL=${ADMIN_EMAIL:-admin@monimo.io}

ok()   { echo "✓ $1"; }
fail() { echo "✗ $1"; exit 1; }
rnd()  { openssl rand -hex 24; }
has()  { kubectl -n "$1" get secret "$2" > /dev/null 2>&1; }

# EKS 컨텍스트에서만 돈다 (로컬 스크립트와 반대 방향의 안전장치)
CTX=$(kubectl config current-context)
case "$CTX" in *@monimo.ap-northeast-2.eksctl.io) ;; *) fail "EKS monimo 컨텍스트가 아니다 : $CTX";; esac
for d in "$BACKEND_DIR/db/postgres" "$BACKEND_DIR/db/clickhouse" "$SHOP_DIR/pg-stub/mappings"; do
  [ -d "$d" ] || fail "폴더가 없다 : $d (BACKEND_DIR · SHOP_DIR 로 알려 준다)"
done
# SQL · 응답 파일은 각 레포의 develop 을 기준으로 한다. 작업 중인 브랜치가 섞이지 않게 알려만 준다
echo "backend $(git -C "$BACKEND_DIR" rev-parse --abbrev-ref HEAD) · shop $(git -C "$SHOP_DIR" rev-parse --abbrev-ref HEAD)"

kubectl apply -k "$ROOT/overlays/eks/0-namespaces" > /dev/null
ok "네임스페이스"

if ! has data monimo-db; then
  PP=$(rnd) CP=$(rnd)
  for ns in data apm; do
    kubectl -n "$ns" create secret generic monimo-db \
      --from-literal=POSTGRES_USER=monimo --from-literal=POSTGRES_PASSWORD="$PP" \
      --from-literal=CLICKHOUSE_USER=monimo --from-literal=CLICKHOUSE_PASSWORD="$CP" > /dev/null
  done
fi
ok "Secret monimo-db (data · apm)"

# 에이전트 토큰은 apm(Collector)과 shop(에이전트)이 같은 값이어야 한다
if ! has apm monimo-tokens; then
  kubectl -n apm create secret generic monimo-tokens \
    --from-literal=MONIMO_AGENT_TOKEN="$(rnd)" --from-literal=MONIMO_INTERNAL_TOKEN="$(rnd)" > /dev/null
fi
if ! has shop monimo-tokens; then
  AT=$(kubectl -n apm get secret monimo-tokens -o jsonpath='{.data.MONIMO_AGENT_TOKEN}' | base64 -d)
  kubectl -n shop create secret generic monimo-tokens --from-literal=MONIMO_AGENT_TOKEN="$AT" > /dev/null
fi
ok "Secret monimo-tokens (apm · shop, 에이전트 토큰 같은 값)"

# 첫 ADMIN · JWT 서명 키 (overlays/eks/3-apps/api-server-public.yaml)
if ! has apm monimo-admin; then
  kubectl -n apm create secret generic monimo-admin \
    --from-literal=ADMIN_EMAIL="$ADMIN_EMAIL" --from-literal=ADMIN_PASSWORD="$(openssl rand -base64 18)" \
    --from-literal=JWT_SECRET="$(openssl rand -hex 32)" > /dev/null
fi
ok "Secret monimo-admin (apm) : 비밀번호는 머리 주석의 명령으로 본다"

if ! has shop shop-db; then
  kubectl -n shop create secret generic shop-db \
    --from-literal=MYSQL_USER=shop --from-literal=MYSQL_PASSWORD="$(rnd)" --from-literal=MYSQL_ROOT_PASSWORD="$(rnd)" > /dev/null
fi
ok "Secret shop-db (shop)"

# ConfigMap 은 server-side apply : 일반 apply 는 내용 전체를 주석에 한 번 더 적어 크기 한도(256 KiB)에 먼저 걸린다
cm() {   # $1 = 네임스페이스, $2 = 이름, $3 = 폴더, $4 = 파일 꼴
  local args=() f
  while IFS= read -r f; do args+=("--from-file=$f"); done < <(find "$3" -name "$4" -type f | sort)
  [ ${#args[@]} -gt 0 ] || fail "$3 에 $4 가 없다"
  kubectl -n "$1" create configmap "$2" "${args[@]}" --dry-run=client -o yaml \
    | kubectl apply --server-side --force-conflicts -f - > /dev/null
  ok "ConfigMap $2 : 파일 ${#args[@]}개"
}
cm data pg-migrations "$BACKEND_DIR/db/postgres" 'V*.sql'
cm data ch-migrations "$BACKEND_DIR/db/clickhouse" 'V*.sql'
cm shop shop-pg-stub-mappings "$SHOP_DIR/pg-stub/mappings" '*.json'
