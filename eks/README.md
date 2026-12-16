# EKS 클러스터 만들기 · 끄기 · 지우기

- 이 폴더가 하는 일 : **클러스터 자체**를 만드는 입력 파일을 둔다
- 앱 · 저장소 매니페스트는 여기 없다 : `overlays/eks/` 가 그 일을 한다
- Terraform 자리를 받았다 (ADR `#44` · `#62` 되돌림 발동, `cluster.yaml` 머리 주석)

| 파일 | 무엇 |
|---|---|
| `cluster.yaml` | eksctl ClusterConfig. VPC · NAT · 컨트롤 플레인 · 노드 그룹 둘 · 애드온 넷 |
| `storageclass.yaml` | PVC 가 쓸 `ebs-gp3-retain` (gp3 · `Retain` · `WaitForFirstConsumer`) |

## 1. 전제

- 계정 : **`218549829575`** (팀 계정). ECR 저장소 다섯 · GitHub OIDC 공급자 · CI 역할 `monimo-ci-backend` 가 모두 여기 있다
  - 이 맥의 `default` 프로필은 **다른 계정**이다. 이 폴더의 명령은 모두 프로필 `monimo` 로 돌린다

    ```
    aws login --profile monimo          # 세션이 만료되면 다시
    export AWS_PROFILE=monimo           # 이 터미널의 aws · eksctl · kubectl 이 모두 이 계정을 쓴다
    aws sts get-caller-identity         # Account 가 218549829575 인지 먼저 본다
    ```

- `aws` CLI : 깔려 있다 (aws-cli 2.35.3 · 리전 `ap-northeast-2`)
- `kubectl` : 깔려 있다
- `eksctl` : **없다.** `brew install eksctl`
- 이 계정의 기존 자원 (2026-12-12) :
  - ECR backend 다섯 `monimo/{collector,ingester,api-server,detector,notifier}` : backend CI 가 develop 머지마다 arm64 · 커밋 SHA 태그로 올린다 (backend `#307`)
  - ECR `monimo/clickhouse-migrate` : 아직 CI 가 없어 맥에서 arm64 로 빌드해 손으로 올렸다
  - ECR shop 넷 `monimo/shop-{gateway,order,payment,inventory}` · CI 역할 `monimo-ci-shop` : shop CI 가 올린다 (shop `#59`)
  - S3 `monimo-tfstate-218549829575` (Terraform 상태) · 예산 `monimo-monthly` $10
  - EKS 클러스터 0개 (2026-12-12 첫 시험 배포 뒤 지웠다)
  - VPC 대역은 아직 안 봤다 : 만들기 전에 `aws ec2 describe-vpcs --query 'Vpcs[].CidrBlock'` 로 `cluster.yaml` 의 `192.168.0.0/16` 과 안 겹치는지 본다

## 2. 만드는 순서

1. **클러스터** : `eksctl create cluster -f eks/cluster.yaml` (약 15 ~ 20분)
2. **StorageClass** : `kubectl apply -f eks/storageclass.yaml`
3. **ECR 레포** : 있다 (backend 모듈 다섯). 마이그레이션 · shop 저장소는 아직 없다
4. **이미지 올리기** : backend 는 CI 가 한다 (develop 머지 → ECR push → `overlays/eks/3-apps` 태그 커밋). 손으로 올리지 않는다
5. **네임스페이스 · 저장소 · Job · 앱** : `overlays/eks/0-namespaces` → `1-infra` → `2-jobs` → `3-apps` 차례로 `kubectl apply -k`

- 2번을 빼면 PVC 셋이 `Pending` 에서 멈춘다
- 4번을 빼면 파드가 `ImagePullBackOff` 다 (base 이미지 이름이 일부러 받을 수 없는 `monimo-local.invalid/*` 다)

## 3. 비용 끄기

- 끄는 것은 **노드 대수만** 0으로 내리는 것이다 : 데이터는 EBS(PVC)에 남는다

```
eksctl scale nodegroup --cluster monimo --name app  --nodes 0 --nodes-min 0
eksctl scale nodegroup --cluster monimo --name data --nodes 0 --nodes-min 0
```

- 다시 켤 때는 같은 명령에 `--nodes 1` · `--nodes 2`
- **노드를 0으로 내려도 계속 나가는 돈 셋** : EKS 컨트롤 플레인 · NAT 게이트웨이 · NLB (NLB 는 정지 기능이 아예 없다)
- 완전히 지우는 것 : `eksctl delete cluster -f eks/cluster.yaml --disable-nodegroup-eviction`
- 클러스터를 지워도 **`Retain` 때문에 EBS 볼륨은 남는다.** 안 쓸 거면 손으로 지운다 (`aws ec2 describe-volumes` 로 찾는다)

### 단가 (ADR `#62` 조사 2026-10-12 서울 · NAT 만 2026-11-14 로 고침)

| 항목 | 시간당 | 끌 수 있나 |
|---|---|---|
| EKS 컨트롤 플레인 | $0.10 | ❌ 노드 0대여도 과금 |
| NAT 게이트웨이 1개 | $0.045 | ❌ |
| NLB | $0.0225 + NLCU | ❌ 정지 기능 없음 |
| `t4g.xlarge` 온디맨드 (데이터 노드, `#36`) | 약 $0.166 (`t4g.large` 의 2배로 계산, 미확인) | ✅ `--nodes 0` |
| `t4g.large` 온디맨드 | $0.0832 | ✅ `--nodes 0` |
| `t4g.large` Spot | $0.0136 ~ 0.0381 (실측 2026-11-14) | ✅ |
| gp3 볼륨 | $0.0912 / GB / 월 | ❌ 볼륨을 지워야 끝난다 |

## 4. 함정

- **아키텍처** : 노드가 arm64(`t4g`)다. 이미지를 amd64 로 만들어 올리면 `exec format error` 로 죽는다
  - 맥(arm64)에서 그냥 `docker build` 하면 arm64 가 나온다 : 맞는다
  - CI(GitHub Actions `ubuntu-latest`)는 amd64 다 : 거기서 만들면 **안 맞는다**
  - 그래서 이미지를 만드는 CI job 은 **arm 러너 `ubuntu-24.04-arm`** 에서 돈다 (2026-12-07 결정). 레포 넷이 공개라 무료다. QEMU 흉내 빌드(`--platform`)는 Gradle 빌드가 몇 배 느려서 안 쓴다
  - ECR 에 이미 올라간 amd64 태그(2026-11-28 까지)는 EKS 에서 못 쓴다. arm 러너로 바꾼 뒤 develop 머지가 한 번 더 돌아야 쓸 수 있는 태그가 생긴다
  - 확인 : `docker manifest inspect <ECR 주소>/monimo/collector:<태그>` 의 `architecture` 가 `arm64` 인지 본다
- **AZ** : 데이터 노드가 `ap-northeast-2a` 한 곳에 고정이다. EBS 는 만들어진 AZ 에서만 붙으므로 AZ 를 바꾸면 기존 볼륨을 못 찾는다
- **`WaitForFirstConsumer`** : 파드가 안 뜨면 PVC 도 `Pending` 이다. 이건 고장이 아니라 설계다
- **`Retain`** : PVC 를 지워도 볼륨이 남는다. 같은 PVC 를 다시 만들면 **새 빈 볼륨**이 붙고 옛 볼륨은 떠돈다
- **IRSA** : `iam.withOIDC: true` 를 빼면 EBS CSI 가 권한이 없어 볼륨을 못 만든다. 증상은 PVC `Pending` 하나뿐이라 원인이 안 보인다

## 5. 쇼핑몰 배포 (`overlays/eks/4-shop`)

수집 파이프라인(`3-apps`)이 선 **뒤에** 넣는다 : 에이전트가 `collector.apm.svc.cluster.local` 로 보낸다. 모두 네임스페이스 `shop`.

1. Secret 둘을 손으로 만든다 (레포에 값 없음, AGENTS.md §2)
   - `shop-db` : `MYSQL_USER` · `MYSQL_PASSWORD` · `MYSQL_ROOT_PASSWORD`
   - `monimo-tokens` : `MONIMO_AGENT_TOKEN` (`apm` 의 `monimo-tokens` 와 **같은 값**이어야 Collector 가 받는다. 네임스페이스가 달라 `shop` 에 따로 만든다)
2. ConfigMap `shop-pg-stub-mappings` 를 monimo-shop 레포에서 만든다 (JSON 을 이 레포에 복사하지 않는다)
   ```
   kubectl -n shop create configmap shop-pg-stub-mappings --from-file=<monimo-shop 경로>/pg-stub/mappings
   ```
3. 이미지 태그는 shop CI 봇이 `overlays/eks/4-shop` 에 커밋한다 (shop `#62`). 첫 태그 `27c1a9c` 만 손으로 적었다 : 이 overlay 가 develop 에 올라가기 전이라 봇이 쓸 수 없었다
4. `kubectl apply -k overlays/eks/4-shop` (1 · 2 가 먼저 있어야 한다. 없으면 파드가 `CreateContainerConfigError` · `ContainerCreating`)
   - mysql · shop-kafka 가 뜨기 전에 order · inventory 가 먼저 떠 재시작을 몇 번 할 수 있다 (기동 때 `schema.sql` 을 실행하고 실패하면 멈춘다). 저절로 풀린다

**노출** : gateway 는 ClusterIP 뿐이다. Traefik + NLB 가 생기기 전까지 **클러스터 안에서만** 닿는다. 확인은 `kubectl -n shop port-forward svc/gateway 8090:8090`.

## 6. 처음부터 다시 띄우기 (2026-12-12 첫 시험 배포를 그대로 옮긴 순서)

맥 한 대(`AWS_PROFILE=monimo`)에서 한다. 앞 단계가 끝나야 다음으로 간다

| # | 명령 | 확인 | 걸린 시간 (12-12) |
|---|---|---|---|
| 0 | `aws login --profile monimo` · `export AWS_PROFILE=monimo` | `aws sts get-caller-identity` 가 `218549829575` | |
| 1 | `eksctl create cluster -f eks/cluster.yaml` | `kubectl get nodes` 세 대 `Ready` · `arm64` | 17분 |
| 2 | `kubectl apply -f eks/storageclass.yaml` | `ebs-gp3-retain` | |
| 3 | `scripts/eks-prereqs.sh` | Secret 다섯 · ConfigMap 셋 (값은 안 찍힌다) | 수 초 |
| 4 | `kubectl apply -k overlays/eks/1-infra` | `data` PVC 셋 `Bound` · 파드 셋 `Ready` | 1분 |
| 5 | `kubectl apply -k overlays/eks/2-jobs` | Job 셋 `Complete` | 30초 |
| 6 | `kubectl apply -k overlays/eks/3-apps` | `apm` 다섯 `Available` | 1분 |
| 7 | `kubectl apply -k overlays/eks/4-shop` | `shop` 파드 `Running` (order · inventory 는 MySQL 보다 먼저 뜨면 몇 번 재시작한다) | |
| 8 | `kubectl apply -k overlays/eks/5-ingress` | `kubectl -n ingress get svc traefik` 에 NLB 주소. DNS 가 퍼지는 데 2 ~ 3분 | |
| 9 | `curl http://<NLB>/api/v1/...` · `curl -X POST http://<NLB>/api/orders ...` | api-server · 쇼핑몰 응답 | |

- 3번 전에 backend · shop 로컬 레포를 develop 최신으로 둔다 : SQL · pg-stub 응답을 거기서 읽는다
- 6번 이미지 태그는 backend CI 봇이, 7번은 shop CI 봇이 deploy develop 에 커밋한다 (overlay 가 develop 에 있어야 shop 봇이 쓴다)
- 관리자 계정 : `admin@monimo.io` · 비밀번호는 `kubectl -n apm get secret monimo-admin -o jsonpath='{.data.ADMIN_PASSWORD}' | base64 -d` (공개 데모 비밀번호 `monimo2026` 은 EKS 에서 안 쓴다 : `overlays/eks/3-apps/api-server-public.yaml`)

### 바깥에 연결하기 (NLB 주소가 나온 뒤)

| 무엇 | 어디를 바꾸나 | 값 |
|---|---|---|
| 화면 (Vercel) | web 레포 `vercel.json` 의 `/api/:path*` 목적지 (PR) | `http://<NLB>/api/:path*` |
| Watchdog | `monimo-watchdog/infra/terraform.tfvars` (레포에 안 올라간다) | `shop_order_url = "http://<NLB>/api/orders"` · `api_server_url = "http://<NLB>"` |
| Watchdog 토큰 | 터미널 환경변수 | `TF_VAR_monimo_internal_token` ← `kubectl -n apm get secret monimo-tokens` 의 `MONIMO_INTERNAL_TOKEN` |

- Watchdog : `cd monimo-watchdog/infra` → `terraform plan` → `terraform apply` (일정 꺼짐) → `aws lambda invoke` 로 한 번 → 로그 확인 → `schedule_enabled = true` 로 다시 `apply`
- NLB 는 HTTP(80) 만이다 : 도메인이 없어 TLS 는 뒤로 미뤘다. 브라우저는 Vercel(https)을 거친다

### 내리기

- 하루 넘게 안 쓰면 지운다 : Watchdog 일정을 먼저 끄고(`schedule_enabled = false`) → `eksctl delete cluster -f eks/cluster.yaml --disable-nodegroup-eviction` → 남은 EBS 볼륨을 지운다 (`Retain`)
  - `kubectl get pv` 의 `volumeHandle` 을 **지우기 전에** 적어 둔다. 12-12 에는 셋(50 · 10 · 5GB)이었고 쇼핑몰을 올리면 둘(5 · 5GB)이 는다
  - 지운 뒤 확인 : `aws ec2 describe-volumes` · `describe-nat-gateways` · `elbv2 describe-load-balancers` · `eks list-clusters` 가 모두 비어 있다
- 반나절이면 노드만 0 대 (3절). NLB · NAT · 컨트롤 플레인 값은 계속 나간다
