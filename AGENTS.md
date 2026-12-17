# AGENTS.md — 작업을 시작하기 전에 읽는 파일

> **사람이든 AI 도구든, 이 레포에서 무언가를 고치기 전에 이 파일을 먼저 읽는다.**
> 여기에는 레포 구조, 깨면 안 되는 규칙, 지금까지 한 일, 지금 막혀 있는 것이 들어 있다.
>
> 작업을 끝내면 **§5(지금까지 한 일)와 §6(막혀 있는 것)을 갱신해서 같은 PR 에 넣는다.**

## 0. 정본이 어디인가

| 무엇 | 정본 |
|---|---|
| 설계 결정(ADR) | `monimo-backend` 레포 `docs/design/01-decisions.md` |
| 1b 배포 순서 · 다음 할 일 | 이 레포 `docs/plan.md` |
| 환경변수 이름 | 이 레포 `README.md` 와 `.env.example` |
| PG 마이그레이션 · ClickHouse DDL | Phase 1a 동안은 `monimo-backend` 의 `db/` (1b 부터 이 레포 `schema/`, ADR `#49`) |

## 1. 레포 한눈에

설정 레포다. 여기 적힌 내용이 "클러스터가 이래야 한다"는 정답지이고, Argo CD 가 클러스터를 이 레포에 맞춘다 (GitOps). 애플리케이션 코드는 없다.

생 YAML + kustomize overlay · Argo CD. Helm 은 쓰지 않는다 (`docs/plan.md` 「1단계 전에 정한 것」, 2026-10-16 : 다섯 번 복사가 손에 걸리면 공통 차트로 올린다).

위 폴더들이 **base**(로컬과 EKS 에 똑같은 것)이고, 클러스터에 넣는 곳은 `overlays/` 다. overlay 가 base 를 가져와 환경마다 다른 것(이미지 줄 · 볼륨 크기 · 노드)만 덮어쓴다.

| 폴더 | 하는 일 |
|---|---|
| `namespaces/` | `data` · `apm` · `shop` (`argocd` 는 ArgoCD 설치가 만든다). `Prune=false` : ArgoCD 가 지우지 않는다 |
| `infra/` | 저장소 셋 StatefulSet + Headless Service (Kafka · ClickHouse · PostgreSQL) · 토픽 Job `kafka-init` |
| `schema/` | 마이그레이션 Job (`postgres-migrate` · `clickhouse-migrate`). SQL 파일은 두지 않는다 (§2) |
| `apps/` | 서비스 Deployment + Service. **폴더 하나 = 배포 단위 하나** |
| `checks/` | E2E 확인 Job (`telemetrygen`) |
| `overlays/local/` · `overlays/eks/` | 넣는 곳. 단계 `0-namespaces` → `1-infra` → `2-jobs` → `3-apps` (→ `4-checks`) 순서로 넣는다 |
| `scripts/` | 로컬 전용. `up-local.sh` : 단계를 차례로 넣고 `kubectl wait` 로 기다린다 · `up-argocd.sh` : 로컬 ArgoCD 를 띄우고 root 를 넣는다 · 둘이 같이 쓰는 `local-prereqs.sh`(레포 밖 준비물 : Secret · SQL · 인증서) · `check-local.sh`(E2E 확인) · `lib.sh` |
| `argocd/` | `install/` : 공식 install.yaml 고정 버전(`v3.5.5`) + Application 상태 판정 패치 · `root.yaml` : 뿌리(manual) · `apps/local/` : 자식 셋(automated, prune · selfHeal 끔), sync wave 0 · 1 · 3. 준비 Job 셋은 `local-apps` 의 PreSync hook |
| `charts/` | 비어 있다 (Helm 으로 옮기게 되면) |
| `compose/` | Phase 1a 단일 노드 docker-compose |

## 2. 깨면 안 되는 규칙

- **비밀값은 레포에 올리지 않는다.** 레포는 퍼블릭이다. compose 는 `.env.example` 에 이름만, 1b 이후 EKS 비밀값은 AWS Secrets Manager 에 두고 매니페스트에는 Secret 이름만 적는다. 로컬은 `scripts/local-prereqs.sh` 가 Secret 을 넣는다.
- **`image.tag` 는 CI 봇이 갱신하는 값이다.** 손으로 바꿀 때는 PR 설명에 이유를 적는다.
- **`apps/` 는 폴더 하나가 배포 단위 하나다.** 한 폴더에 서비스 두 개의 매니페스트를 섞지 않는다.
- **클러스터를 직접 고치지 않는다.** 바꿀 것은 이 레포에 PR 로 올린다. 직접 고친 내용은 Argo CD 가 되돌리거나, 레포와 어긋난 채 남는다.
- **스키마 파일은 1a 동안 여기 두지 않는다.** 같은 파일이 두 레포에 있으면 어느 쪽이 맞는지 알 수 없다. 로컬은 `local-prereqs.sh` 가 backend `db/` 를 ConfigMap 으로 넣고, EKS 는 5단계에서 마이그레이션 이미지에 굽는다.

## 3. 작업 흐름

1. GitHub 이슈를 만든다. 제목은 커밋 형식과 같게.
2. 브랜치를 판다. `feat/<이슈번호>-<설명>` · `fix/<이슈번호>-<설명>` · `chore/<설명>`. **`origin/develop` 에서 새로 판다.**
3. 커밋 메시지는 `<타입>(<범위>): <요약>`. 타입은 feat · fix · docs · chore · refactor · test.
4. PR 의 base 는 `develop`. `main` · `develop` 직접 push 는 막혀 있다. **예외는 GitHub App `monimo-deploy-bot` 하나다**(2026-11-23, `#27`) : backend CI(`#279`)가 ECR 에 올린 커밋 SHA 를 `overlays/eks/3-apps` 의 이미지 줄 다섯에 적어 커밋한다. Argo CD 는 레지스트리가 아니라 Git 만 보므로 그 커밋이 배포 버튼이다. **사람은 예외가 아니다** : 예외 목록에 봇만 넣었고 리뷰 승인 수 등 나머지 보호 설정은 전과 같은 값이다

## 4. 담당

승조 `@SeungJo-02` 단독.

## 5. 지금까지 한 일

- 레포 초기 구성, PR 라벨 자동화와 머지 슬랙 알림 (`#1`)
- `.env.example` — Phase 1a compose 용 이미지 · 인프라 계정 이름 (`#2`)
- CODEOWNERS (`#3`), develop 브랜치 전략 (`#4`), 설계 문서 링크를 `tree/HEAD` 로 (`#5`)
- `AGENTS.md` · `CLAUDE.md`, README 「AI 와 일한 방법」 절, `docs/prompts/`(프롬프트 로그 : 코드와 같은 PR 에). 하네스 정본은 backend `docs/seungjo/harness.md` 한 곳
- `#62` ⑤ 부분 개정 (`#11`, backend `#159` 에이전트 mTLS · ADR `#64`) : Ingress(Traefik + NLB)에서 Collector gRPC 통로를 뺀다. 바깥 에이전트는 안 받고 TLS 는 Collector 가 직접 끝낸다(mTLS). 문서만. `docs/seungjo/9-eks-foundation/` README 표 E 행 · research 2.6
- 로컬 ArgoCD (`#20`, `docs/plan.md` 3단계). 공식 install.yaml `v3.5.5` 고정 · App of Apps(root manual · 자식 셋 automated, prune · selfHeal 끔) · sync wave · 준비 Job 셋은 `local-apps` 의 PreSync hook · 네임스페이스 `Prune=false` · Application 상태 판정(`argocd-cm`). 스크립트를 `local-prereqs.sh` · `check-local.sh` · `lib.sh` 로 나눠 `up-local.sh` 와 `up-argocd.sh` 가 같이 쓴다. 실측 · 연습 결과는 `docs/seungjo/20-local-argocd/research.md` 9절
- 로컬 쿠버네티스에 수집 경로 (`#14`, `docs/plan.md` 1단계). 생 YAML + kustomize overlay · 저장소 셋 StatefulSet(공식 이미지) · 준비 Job 셋 · Collector · Ingester · `telemetrygen` E2E 확인을 `scripts/up-local.sh` 하나로. 이미지는 로컬 빌드 태그 + `IfNotPresent`. SQL · 인증서 · 비밀값은 레포 밖(스크립트가 넣는다). `overlays/eks/` 는 자리만. `docs/seungjo/14-local-k8s-collect/research.md`
- 1b EKS 배포 기반 결정 (`#9`, backend ADR `#62`). 서울 · 데이터 온디맨드 t3.large 1대(한 AZ) + 앱 Spot t3.large 2대 · 정해진 시간만 켬(발표 전 상시) · NAT 인스턴스(fck-nat) · Traefik + NLB · 공식 이미지 StatefulSet + EBS(Retain) · External Secrets · CI 가 GitHub App 토큰으로 `image.tag` 커밋 · 관리형 노드 그룹 고정. 월 약 $167 ~ 220. `docs/seungjo/9-eks-foundation/`
- 2026-10-26 문서 · 주석의 우리말 조어를 현업 이름으로 바꿨다 (backend `#240` · ADR `#73`).
- 2026-10-26 코드 안 문자열도 같은 이름으로 바꿨다 (backend `#241`) : 스크립트 출력(`step "3 Collector · Ingester"` · `4 E2E 확인`)
- 2026-10-28 `docs/plan.md` 의 4 ~ 7단계 날짜를 다시 잡았다 : 옛 4단계 날짜(10/20~27)가 지났고 **중간발표(10/31) 로컬 시연 영상** 때문에 Terraform 을 그 뒤로 미뤘다. 4단계 11/1~6 · 5단계 11/7~12 · 6단계 11/13~18 · 7단계 11/19~22. 중간발표는 배포 단계가 아니라 표에 넣지 않고 머리에 적었다. **7단계 여유가 줄었다**(E2E · 안정화 사흘 + 촬영 하루) : 더 밀리면 6절의 데모 비상 대책으로 간다
- 2026-11-23 `kafka-init` Job 이 만드는 토픽을 신호별 셋으로 바꿨다 (`#25` · backend `#281` · backend ADR `#74`) : `raw`(파티션 3 · 7일) 하나 → `raw.traces` · `raw.metrics` · `raw.logs`(각 파티션 1 · 7일), `raw.dlq`(파티션 1 · 30일)는 그대로. 브로커가 자동 생성을 꺼 둬서(`KAFKA_AUTO_CREATE_TOPICS_ENABLE=false`) 이 Job 이 안 만들면 그 토픽은 없고 발행이 바로 실패한다. 나눈 이유는 backend ADR `#74` : 실측 쏠림 26배 · 파티션 하나 영구 공백 · 설정 단위가 토픽이라 신호별 보관 · 파티션을 못 준다 · OTel 공식 Kafka receiver 는 토픽당 신호 1종만 읽는다. **`docs/seungjo/14-local-k8s-collect/research.md` 는 그날 기록이라 고치지 않았다**(그때는 토픽이 `raw` 하나였다)
- 2026-11-23 `develop` 보호 규칙에 **봇 예외**를 넣었다 (`#27` · backend `#279`) : 넣기 전에는 backend CI 의 `deploy-tag` 가 `GH006: Protected branch update failed ... Changes must be made through a pull request` 로 세 번 다 거절됐다. 같은 날 그 CI 가 못 읽던 App 비밀 열쇠(`.pem` 이 붙여넣기로 깨져 `DECODER routines::unsupported`)도 파일째 다시 넣어 고쳤다. 두 벽을 넘은 뒤 첫 봇 커밋이 들어왔다 : `6a5966e chore(images): backend ddc9e21 이미지 다섯 (eks)`
- 2026-11-23 로컬 쿠버네티스 · ArgoCD 에 경보 앱 셋(API server · Detector · Notifier)을 더했다 (`#29`, 유경). `overlays/local` · `overlays/eks` 의 `3-apps` 에 등록하고 `up-local.sh` · `local-prereqs.sh` 가 앱 다섯을 본다. 실측(맥 arm64 · Docker Desktop 4.37.2 · k8s v1.30.5) : 빈 클러스터에서 `up-local.sh` 115초(앱 다섯 `/readyz` 200 · 수집 E2E 통과), `up-argocd.sh` 66초 → root sync 107초에 root 와 자식 셋 다 Synced · Healthy · 앱 재시작 0. 머지 전 확인이라 로컬 root 만 `spec.source.kustomize.patches` 로 이 브랜치를 읽게 했다(레포의 `targetRevision` 은 `develop` 그대로). 시작 직후 에이전트가 Collector 를 못 찾은 로그는 Collector 가 뜨면 멈춘다. 경보 E2E 도 같은 클러스터에서 봤다 : 감시 대상은 Notifier 자신(`monimo-notifier`, 에이전트가 보낸 JVM 메트릭), 규칙 HEAP GT 1% → FIRING → 임계값 99% 로 고침 → RESOLVED, outbox 두 줄 다 시도 1번에 SENT · `notification_history` SUCCESS(Slack 응답 `ok`). 사건 기록 → 발송 완료는 11.5초 · 11.3초(1회, 그룹 대기 10초 포함). 규칙 생성 → 발화 시간은 규칙 전에 쌓인 1분 버킷까지 세는 것으로 보여(1 · 38 · 83초) 지연 수치로 쓰지 않는다. Slack 주소는 API 로 PG 에만 넣었다(레포 · 매니페스트에 없음).
- 2026-12-08 API server 에 `MONIMO_INGESTER_MANAGEMENT_URL = http://ingester:18082` 를 더했다 (`#31`, backend `#290` · ADR `#75`). backend 가 자기 점검에 Ingester 컨슈머 랙 항목을 넣으며 넷째 관리 포트 주소가 필요해졌는데 `#29` 매니페스트에는 셋만 있었다. 빠지면 기본값 `localhost:18082` 로 붙어 자기 점검 `ingester` 가 늘 `unreachable` 이다. 실측(맥 arm64 · Docker Desktop 4.101.0 · k8s v1.36.1 · backend develop `389b93c` 로 빌드한 `:dev` 이미지) : `up-local.sh` 88초 통과 뒤 넣기 전 `ingester` = `ok: false · error: unreachable`(나머지 다섯은 ok), 넣고 `3-apps` 를 다시 적용하자 `ok: true · age_sec 0 · refresh_age_sec 4.0`. 이날 걸린 것 둘 : ① Docker Desktop 4.101 의 `docker compose ... build` 가 bake 로 넘어가 `--allow=fs.read=...` 를 요구하며 **이미지를 안 만들고 끝났다**(뒤에 파이프가 있으면 성공처럼 보인다). `COMPOSE_BAKE=false` 를 앞에 붙이면 된다 ② 새로 만든 클러스터에서 VM 의 `bridge-nf-call-iptables` 가 0 이라 서비스 IP 가 안 통해 준비 Job 셋이 300초에 실패했다(CoreDNS 가 API 서버에 못 닿음). Docker Desktop 재시작 뒤 1 이 되어 풀렸다
- 2026-12-08 PR 라벨 워크플로 셋의 트리거를 `pull_request_target` → `pull_request` 로 바꿨다 (`#31` 에 함께). GitHub 가 2026-12-02 부터 공개 레포의 `pull_request_target` 을 기본으로 막아 `startup_failure` 로 시작도 못 한다(backend 는 12/3, watchdog 은 12/8 에 드러났다). 비밀값 없이 `GITHUB_TOKEN` 만 쓰므로 `pull_request` 로 된다. 포크 PR 은 토큰이 읽기 전용이라 라벨이 안 붙는다
- **EKS 첫 시험 배포 (2026-12-12, 승조)** : Terraform 대신 eksctl(`eks/cluster.yaml`, ADR `#44` · `#62` 되돌림 발동) · 노드 arm64(`t4g` · Graviton) 라 backend CI 를 arm 러너로 옮겼다(backend `#307`). 클러스터 17분 → 저장소 셋 · 준비 Job 셋 · 앱 다섯이 떴고 api-server 자기 점검이 전부 `ok`. 화면은 Vercel(web `#113`), 확인 뒤 클러스터와 EBS 셋을 지웠다(남은 과금 0). 이 일로 생긴 것 : `eks/`(클러스터 · StorageClass · README 런북 6절) · `scripts/eks-prereqs.sh`(비밀값 · SQL · pg-stub 을 클러스터에만) · `overlays/eks/2-jobs` 의 clickhouse-migrate 이미지 줄(맥에서 arm64 로 손으로 올림) · 쇼핑몰 `infra/shop-*` · `apps/shop-*` · `overlays/eks/4-shop`(첫 태그 `27c1a9c` 만 손으로, 다음부터 shop CI 봇 : shop `#59` · `#62`) · 들어오는 문 `infra/traefik` · `overlays/eks/5-ingress`(NLB HTTP 80) · `overlays/eks/3-apps/api-server-public.yaml`(local 프로필의 공개 데모 관리자 · 임시 JWT 키 · Secure 꺼진 쿠키 · Swagger 를 바깥에 열기 전에 덮는다). **봇과 안 부딪히게** : 3-apps 의 `patches` 는 `images` 와 떨어뜨려 위에 두고, 4-shop 은 `kustomize edit` 꼴로 맞춰 봇이 태그 줄만 바꾸는 것을 확인했다
- **`#36`** 데이터 노드 `t4g.large` → **`t4g.xlarge`**(CPU 4코어 · 16GB) : backend 재측정 6단계(`#326`)에서 `t4g.large` 는 ClickHouse 몫이 약 1.3코어라 쇼핑몰 서버(인스턴스) 7,500대까지만 버텼고, `t4g.xlarge` 몫(ClickHouse 2 ~ 3코어 · 8GB)은 15,000대를 버텼다. 노드 값은 약 2배. 파티션 · Ingester requests/limits 는 아직이다(backend AGENTS §6)
- **`#40`** backend 재측정(`#324` · `#326`)으로 정한 값을 넣었다 : kafka-init 이 `raw.logs` 를 파티션 2 로 만들고 이미 1 이면 늘린다 · EKS Ingester 2대(`overlays/eks/3-apps/ingester-eks.yaml` : 앱 노드 두 대에 나눠 · CPU 요청 1코어 · 한도 1.5코어 · 메모리 4Gi · `-XX:MaxRAMPercentage=75` · 종료 유예 60초) · ClickHouse 시스템 기록(`system.*_log` 13개) 보관 3일(`infra/clickhouse/configmap-system-log-ttl.yaml`). `opentelemetry_span_log` 는 이미지 기본 설정에 `engine` 이 있어 `ttl` 칸을 쓰면 기동이 실패한다(공식 이미지 26.8.10.6 로 확인) : `engine` 을 같은 모양에 TTL 만 붙여 덮었다
- **`#42`** APM 앱 다섯에 앱 노드 `nodeSelector`(`monimo.io/workload: app`)를 넣었다 (`overlays/eks/3-apps`, `app.kubernetes.io/part-of=monimo-apm` 로 다섯을 한 번에). 없어서 Ingester 1대 · Collector · API server · Detector 가 데이터 노드에 떠 있었다(2026-12-18 실측) : 데이터 노드 몫(ClickHouse 2 ~ 3코어 · Kafka 0.7코어, backend `#326`)을 뺏는다. 쇼핑몰은 원래 고정돼 있었다

## 6. 지금 막혀 있는 것

| 무엇 | 안 풀면 |
|---|---|
| EKS 에서 처음 해 보는 것 셋 : 기본 클라우드 컨트롤러가 NLB 를 만드는지 · 쇼핑몰 매니페스트 첫 기동(앱 노드 메모리) · Vercel 이 http NLB 로 rewrite 하는지 | 다음 띄우는 날 확인한다. NLB 가 안 서면 AWS Load Balancer Controller 를 깐다 (30분 더) · 메모리가 모자라면 앱 노드 3대 |
| api-server 가 아직 `local` 프로필이다 (`api-server-public.yaml` 로 위험한 값만 덮었다) | 운영 프로필(backend `application-eks.yml`)이 없어 DB 주소를 local 이 채운다. SQL 값 trace 로그 같은 남은 local 기본값이 있다 |
| clickhouse-migrate 이미지를 CI 가 안 만든다 | 맥에서 손으로 올린 `1a1bc97` 하나뿐이다. 이미지는 Flyway 실행기만 담고 SQL 은 ConfigMap `ch-migrations` 로 넣으므로 SQL 이 바뀌어도 다시 올릴 필요는 없다. Flyway · 드라이버 버전이 바뀔 때만 손으로 올린다 |
| **~~폴더 7개가 전부 비어 있다~~ (`#14` 로 해소 : `namespaces` · `infra` · `schema` · `apps` 가 찼다. `argocd` 는 `#20`. `charts` · `compose` 는 아직)** | 로컬 쿠버네티스에는 수집 경로가 선다. EKS 값(`overlays/eks/`)은 자리만 있다 |
| `compose/` 단일 노드 compose 가 없다 | Phase 1a 를 한 서버에 올릴 방법이 없다 |
| 로컬 쿠버네티스에 쇼핑몰 · 화면이 없다 (경보 앱 셋은 `#29` 로 올라갔다) | 경보 → Slack 은 우리 모듈의 JVM 메트릭으로만 봤다(`#29`). 쇼핑몰 요청으로 내는 경보(5XX 등)와 화면까지의 E2E 는 compose 로만 된다. 파드 경보의 자동 스레드 덤프는 API server 가 503 을 줬다(원인 미확인). `telemetrygen` 으로는 Service map · 파드 이름표를 못 본다 |
| 마이그레이션 SQL 이 EKS 로 갈 길이 없다 | 로컬은 스크립트가 backend `db/` 를 ConfigMap 으로 넣지만 EKS 에는 그 폴더가 없다. 5단계(CI → ECR)에서 마이그레이션 이미지에 SQL 을 굽는다 (backend 쪽 Dockerfile) |
| 로컬 ArgoCD 를 ECR 이미지로 띄우는 길이 없다 (`#29` 에서 미뤘다) | 로컬 IAM 에 `ecr:BatchGetImage` 가 없다. 맥이 arm64 인데 backend CI 에 arm64 빌드 설정이 없어 권한을 받아도 못 받을 수 있다(미확인) |
| AWS 계정 · 결제 · 예산 알림, 도메인이 없다 (~~GitHub App~~ 은 2026-10-16 준비됨) | Terraform apply(`#17`) · cert-manager 인증서가 막힌다 |
| 발표가 11월 4주로 밀렸다 (날짜 정본 `docs/plan.md`) | Terraform 이 이틀 넘게 막히면 eksctl 로 내린다. EKS 가 끝내 안 되면 로컬 k8s 로 데모를 찍는다 (`scripts/up-local.sh` · `up-argocd.sh` 가 그 바닥이다) |
| ArgoCD 는 로컬에만 있다 (`overlays/eks/` · `argocd/apps/eks/` 없음) | 6단계에서 EKS 자식 Application 과 자동 sync 를 새로 적는다. 준비 Job 셋의 PreSync hook 주석은 base 에 있어 EKS 도 같은 뜻(앱 자식 안에서 앱보다 먼저)으로 받는다. 레포 밖 준비물(Secret · SQL)은 로컬은 스크립트, EKS 는 External Secrets · 마이그레이션 이미지로 바꿔야 ArgoCD 혼자 선다 |

## 7. 참고

- 설계 문서: https://github.com/2026-techeer-project-team-b/monimo-backend/tree/HEAD/docs/design
- 이미지를 만드는 쪽: `monimo-backend` · `monimo-shop` 의 CI
