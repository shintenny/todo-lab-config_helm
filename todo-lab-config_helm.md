# todo-lab-config_helm

[getting-started-todo-app-gemini-agent](https://github.com/shintenny/getting-started-todo-app-gemini-agent) 의 **helm 기반 Config 저장소**입니다 (보충자료 Lab 4).
클러스터가 따라야 할 상태(Kubernetes 매니페스트)만 담고, 앱 소스 코드는 담지 않습니다.
Argo CD 가 이 저장소를 Pull 해서 클러스터에 동기화합니다.

```
todo-lab-config_helm/
├── charts/todo-app/             # Helm 차트 — 세 환경 공통 Deployment(todo-app :3000) · Service(ClusterIP :80 → 3000)
│   ├── Chart.yaml
│   ├── values.yaml              # 공통 기본값 (Kustomize 의 base/ 에 해당)
│   └── templates/               # _helpers.tpl · deployment.yaml · service.yaml
│                                #   cleanup-job.yaml · cleanup-serviceaccount.yaml (stg · prod 만 렌더링 — 5절)
├── envs/
│   ├── dev/values.yaml          # todo-dev  · 자동 Sync
│   ├── stg/values.yaml          # todo-stg  · 수동 Sync (자동이면 Hook 이 즉시 dev 를 지움)
│   └── prod/values.yaml         # todo-prod · LoadBalancer · 메모리 512Mi · 수동 Sync
├── argocd/
│   ├── project.yaml             # AppProject todo — 허용 저장소 · todo-* 네임스페이스 · prod Sync Window
│   ├── applicationset.yaml      # todo-helm-dev · todo-helm-stg · todo-helm-prod 생성 (차트 + envs/<env>/values.yaml, dev 만 automated)
│   ├── env-cleanup-rbac.yaml    # 이전 단계 앱 정리 Hook 용 Role · RoleBinding (5절)
│   ├── root-app.yaml            # (선택) App of Apps
│   └── notifications-cm.yaml    # (선택) Sync 실패 → GitHub repository_dispatch
└── .github/workflows/validate.yml   # PR 마다 helm lint · helm template → kubeconform · kube-linter
```

| 단계 | 누가 | 무엇을 |
|---|---|---|
| dev | App 저장소 `ci-build-promote-publish.yml` (main push → 검사 · 빌드 · publish 성공 후 자동) | 새 이미지 `ghcr.io/shintenny/todo-gemini-agent-workflow:<SHA>` → `envs/dev/values.yaml` `image.tag` PR |
| stg · prod | 사람이 수동 실행 (`target_env`, `image_tag`) | 검증된 SHA 로 `envs/stg` · `envs/prod` 의 `image.tag` PR |
| 반영 | Argo CD | dev 는 자동 Sync, stg · prod 는 수동 Sync (`argocd app sync todo-helm-<env>`) |
| 롤백 | 사람 | 승격 PR 의 머지 커밋을 `git revert` |

`image.tag` 는 항상 **커밋 SHA** 입니다. 비어 있거나 `latest` 면 차트가 렌더링 단계에서 실패합니다 (`_helpers.tpl` 의 `required` · `fail`).
`image.repository` 에는 태그를 붙이지 않습니다 — promote job 의 `env.IMAGE` 와 같아야 합니다.

> **Kustomize → Helm 전환 메모** — 리소스 이름(`todo-app`)과 Deployment selector(`app.kubernetes.io/name: todo-app`)를 그대로 유지했으므로,
> 이미 떠 있는 `todo-dev/stg/prod` 는 ApplicationSet 을 바꿔 적용해도 **삭제 · 재생성 없이** 이어받습니다 (라벨 2개 추가로 한 번 OutOfSync → Sync).
> App 저장소의 promote job 은 4절대로 `envs/<env>/values.yaml` 을 고치도록 바꿔야 합니다.

---

## 1. 왜 이렇게 구성했나

### 1-1. App 저장소와 Config 저장소를 나눈 이유

| 저장소 | 담는 것 | 바뀌는 계기 | 쓰기 권한 |
|---|---|---|---|
| App `shintenny/getting-started-todo-app-gemini-agent` (Public) | 소스 코드 · Dockerfile · CI 워크플로 | 개발자의 코드 변경 | 개발자 |
| Config `shintenny/todo-lab-config_helm` (Public) | **어느 환경에 어떤 이미지를 어떻게 띄울지** (매니페스트) | 승격 PR 머지 | CI 봇(PAT) · 승인자 |

- **Git 이 배포의 단일 기준(Single Source of Truth)** 입니다. 클러스터에 무엇이 떠 있어야 하는지는 이 저장소 main 만 보면 압니다.
- **CI 는 클러스터에 접근하지 않습니다.** GitHub Actions 에 kubeconfig · 클러스터 자격 증명을 줄 필요가 없고, Argo CD 가 클러스터 **안에서** Git 을 Pull 합니다 (Pull 방식 GitOps).
- 코드 커밋과 배포 이력이 분리됩니다. `git log` 가 곧 "언제 · 어느 환경에 · 어떤 SHA 를 배포했는가" 의 감사 기록이고, 롤백은 `git revert` 한 번입니다.
- 매니페스트만 바뀌는 변경(메모리 · replica 등)에 앱 CI 를 다시 돌리지 않습니다.
- 현재 저장소는 **Public** 이라 Argo CD 가 인증 없이 clone 할 수 있습니다 (Private 으로 바꾸면 Argo CD 에 **읽기 전용 PAT** 등록 필요). CI 에는 **쓰기 PAT(`CONFIG_REPO_TOKEN`)** 를 따로 줍니다 (최소 권한).

### 1-2. Helm 차트 + 환경별 values

- **`charts/todo-app/`** — 세 환경 공통의 Deployment · Service 템플릿과 기본값(`values.yaml`). 환경별 차이는 여기 넣지 않습니다.
  - `replicaCount: 1` · `strategy: Recreate` — DB 가 SQLite 파일이라 파드 2개가 동시에 쓰면 안 됨
  - `emptyDir` 볼륨 `/data` · `/tmp` — `readOnlyRootFilesystem: true` 에서 쓰기 가능한 경로만 열어 둠 (학습용: 파드가 바뀌면 데이터 초기화)
  - non-root(10001) · `capabilities: drop ALL` · `seccompProfile: RuntimeDefault` — 보안 기본값 (`podSecurityContext` · `securityContext`)
  - readiness · liveness probe `/api/greeting` — Argo CD 의 **Healthy** 판정 근거
  - `env.AI_CLASSIFY_ENABLED: "false"` — Anthropic API 키 Secret 없이도 동작
  - `fullnameOverride: todo-app` — Release 이름과 무관하게 리소스 이름을 `todo-app` 으로 고정
- **`envs/<env>/values.yaml`** — 환경별 차이만 적습니다. Helm 은 `-f` 로 준 파일을 차트 `values.yaml` 위에 **깊은 병합(deep merge)** 합니다.

| values | 네임스페이스 | 차이 |
|---|---|---|
| `envs/dev` | `todo-dev` | `image.tag` 만 |
| `envs/stg` | `todo-stg` | `image.tag` 만 (dev 와 같은 구성 → "운영 직전 검증") |
| `envs/prod` | `todo-prod` | `image.tag` + `service.type: LoadBalancer`(외부 IP) + `resources.limits.memory: 512Mi` |

- 환경 라벨 `app.kubernetes.io/environment` 는 메타데이터에만 붙입니다. Deployment `selector` 는 생성 후 바꿀 수 없으므로(immutable) `selectorLabels` 에는 `app.kubernetes.io/name` 하나만 둡니다.
- 네임스페이스는 values 에 적지 않습니다. 템플릿은 `{{ .Release.Namespace }}` 를 쓰고, Argo CD 가 destination 네임스페이스(`todo-<env>`)를 넘겨줍니다.
- **이미지 태그는 `image.tag` 한 줄로만** 바꿉니다. 승격 PR 의 diff 가 항상 한 줄이라 리뷰가 쉽고, 기계(yq)가 안전하게 고칠 수 있습니다.
- `image.tag` 는 `main` 같은 가변 태그가 아니라 **커밋 SHA** 입니다. 같은 태그는 항상 같은 이미지이므로 "dev 에서 검증한 바로 그 이미지" 가 stg · prod 로 올라갑니다 (재빌드 없음).

로컬에서 렌더링 결과 확인:

```bash
helm lint charts/todo-app -f envs/prod/values.yaml --strict
helm template todo-app charts/todo-app -n todo-prod -f envs/prod/values.yaml
```

> Argo CD 는 Helm 차트를 `helm template` 으로 렌더링한 뒤 `kubectl apply` 하듯 적용합니다. 클러스터에 Helm release(Secret)가 생기지 않으므로 `helm list` · `helm rollback` 은 쓰지 않고, 이력 · 롤백은 Git 으로 합니다.

### 1-3. `argocd/` — Argo CD 가 읽는 설정

**`project.yaml` — AppProject `todo` (울타리)**

| 설정 | 값 | 이유 |
|---|---|---|
| `sourceRepos` | `todo-lab-config_kustomize` · `todo-lab-config_helm` 두 저장소만 | 그 밖의 저장소 매니페스트가 섞여 배포되는 것을 막음. `_kustomize` 도 허용하는 이유는 config-switch 전환 중 이전 저장소 앱을 정리하기 위해 |
| `destinations` | 같은 클러스터의 `todo-*` 네임스페이스만 | `kube-system` · `argocd` 등을 건드리지 못하게 |
| `clusterResourceWhitelist` | Namespace 만 | `CreateNamespace=true` 에 필요한 최소한 |
| `namespaceResourceWhitelist` | Deployment · Service · ServiceAccount · batch/Job | 그 외(Secret · Ingress 등)가 들어오면 Sync 거부 → 필요하면 여기에 추가. ServiceAccount · Job 은 5절의 PostSync Hook 용 |
| `syncWindows` | `todo-*-prod`(`todo-helm-prod`) 는 평일 10:00 KST 부터 8시간만 허용, `manualSync: true` | 운영 배포 시간 통제. 창 밖이어도 사람의 수동 Sync 는 허용 |

**`applicationset.yaml` — ApplicationSet `todo-helm` (Application 3개를 찍어내는 틀)**

- `list` generator 의 `env: dev · stg · prod` 마다 Application `todo-helm-{{.env}}` 를 만듭니다 (`todo-helm-dev` · `-stg` · `-prod`).
  - source: 이 저장소 `main` 의 Helm 차트 `charts/todo-app` + `helm.valueFiles: ../../envs/{{.env}}/values.yaml`
  - `helm.releaseName: todo-app` — 기본값(Application 이름 `todo-helm-dev` 등) 대신 고정
  - destination: 네임스페이스 `todo-{{.env}}`
- 세 Application 을 따로 쓰면 오타 · 설정 차이가 생기기 쉬워, 하나의 템플릿으로 통일했습니다. 환경을 추가할 때는 `elements` 에 한 줄 + `envs/<env>/values.yaml` 하나면 됩니다.
- `templatePatch` 로 **`auto: true` 인 dev 에만** `automated` (prune · selfHeal) 를 붙입니다. stg 가 자동이면 Sync 즉시 PostSync Hook(5절)이 dev 를 지우므로 stg · prod 는 수동입니다.
  - `prune` — Git 에서 지운 리소스를 클러스터에서도 삭제
  - `selfHeal` — 누가 `kubectl edit` 로 바꿔도 Git 상태로 되돌림 (drift 방지)
  - stg · prod 는 automated 가 없어 머지돼도 **OutOfSync 로 대기** → 사람이 Sync (승인 단계)
- `finalizers: resources-finalizer.argocd.argoproj.io` — Application 이 삭제되면 배포한 Deployment · Service 까지 삭제 (Hook · config-switch 가 앱을 지울 때 필요)
- `CreateNamespace=true` — 네임스페이스를 미리 만들 필요 없음
- `retry` 2회 — 계속 실패하면 phase `Failed` → `notifications-cm.yaml` 의 알림 트리거

**`root-app.yaml` — App of Apps (선택)**

- `argocd/` 폴더 자체를 Application `todo-root` 로 등록합니다. 이후 `project.yaml` · `applicationset.yaml` 수정도 **PR 머지만으로** 반영됩니다 (`kubectl apply` 불필요).
- `project: default` 를 씁니다 — `todo` 프로젝트를 만드는 앱이 `todo` 프로젝트 안에 있을 수 없기 때문입니다. `prune: false` 로 실수로 파일을 지워도 ApplicationSet 이 통째로 사라지지 않게 했습니다.
- **PostSync Hook(5절) · getting-started-todo-app-gemini-agent 의 config-switch 와 함께 쓰지 않습니다.** `selfHeal` 이 Hook 이 지운 `elements` 를 Git 상태로 되돌려 앱이 다시 생깁니다.

**`notifications-cm.yaml` (선택)** — Sync 실패 시 GitHub `repository_dispatch` (`argocd-sync-failed`) 이벤트를 보냅니다. `argocd-notifications-secret` 에 `github-token` 을 넣어야 동작합니다.

### 1-4. `.github/workflows/validate.yml` — PR 검증

승격 PR · 수동 수정 PR 마다 dev · stg · prod 3개 환경을 각각:

1. `helm lint --strict` — 차트 · values 문법 검사
2. `helm template` — 차트 + `envs/<env>/values.yaml` 이 렌더링되는지 (`image.tag` 누락 · `latest` 면 여기서 실패)
3. `kubeconform -strict` — Kubernetes 1.33 스키마에 맞는지
4. `kube-linter` (`.kube-linter.yaml`) — non-root · readOnly 루트 FS · 권한 상승 금지 · CPU/메모리 requests · probe · `latest` 태그 금지 · Service 대상 존재 여부

잘못된 매니페스트가 main 에 들어가 Argo CD Sync 가 실패하는 일을 **머지 전에** 막습니다.

---

## 2. Argo CD 에 이 저장소 등록하기

대상 클러스터: GKE `gke_project-3ccc80be-1810-4175-a15_asia-northeast3-a_suntaechung-k8s-cluster` (Argo CD v3.6.1, 네임스페이스 `argocd`).
설치는 App 저장소의 `GKE-workflow.md` 6절, 자세한 진행 기록은 `ArgoCD-workflow.md` 참고.

### 2-1. Argo CD 로그인

```bash
kubectl config use-context gke_project-3ccc80be-1810-4175-a15_asia-northeast3-a_suntaechung-k8s-cluster
kubectl port-forward svc/argocd-server -n argocd 8080:443        # 별도 터미널에서 계속 실행
argocd admin initial-password -n argocd
argocd login localhost:8080 --username admin --insecure
```

> kind 와 GKE 의 Argo CD 를 같은 `localhost:8080` 으로 번갈아 쓰면 CLI 세션이 꼬여 `invalid session: token signature is invalid` 가 납니다. 다시 `argocd login` 하거나 포트를 나눕니다 (예: kind 8081).

### 2-2. 읽기 전용 PAT 만들기

> 이 절은 저장소가 **Private 일 때만** 필요합니다. 현재는 Public 이라 건너뛰고 2-3절의 저장소 등록 없이도 Argo CD 가 clone 합니다.

Private 이면 Argo CD 의 repo-server 가 clone 할 권한이 필요합니다.

1. GitHub → Settings → Developer settings → **Personal access tokens → Fine-grained tokens** → Generate new token
2. Resource owner `shintenny`, 만료 기간 설정
3. Repository access: **Only select repositories** → `todo-lab-config_helm`
4. Permissions → Repository permissions → **Contents: Read-only** (Metadata: Read-only 는 자동)
5. 생성된 `github_pat_…` 값을 복사 (다시 볼 수 없음)

> CI 의 `CONFIG_REPO_TOKEN`(쓰기 권한)을 재사용하지 않습니다. Argo CD 에는 읽기만 필요합니다.

### 2-3. 저장소 등록

**CLI** — `--password` 를 빼면 프롬프트에 PAT 를 붙여 넣습니다 (셸 히스토리에 남지 않음).

```bash
argocd repo add https://github.com/shintenny/todo-lab-config_helm.git --username shintenny
argocd repo list            # CONNECTION STATUS: Successful
```

**웹 UI** — Settings → Repositories → **+ Connect Repo** → VIA HTTPS, Type `git`, Project `default`, URL 위 주소, Username `shintenny`, Password 에 **GitHub 에서 만든 PAT 값** → Connect.

**Secret (선언형)** — 라벨 `argocd.argoproj.io/secret-type=repository` 가 붙은 Secret 을 Argo CD 가 저장소로 인식합니다.

```bash
kubectl -n argocd create secret generic repo-todo-lab-config-helm \
  --from-literal=type=git \
  --from-literal=url=https://github.com/shintenny/todo-lab-config_helm.git \
  --from-literal=username=shintenny \
  --from-literal=password=<GitHub 에서 만든 PAT 값>
kubectl -n argocd label secret repo-todo-lab-config-helm argocd.argoproj.io/secret-type=repository
```

| 오류 | 원인 |
|---|---|
| `Write access to repository not granted` · `authentication required` | PAT 에 `todo-lab-config_helm` 가 선택되지 않았거나 Contents 권한 없음 → PAT 수정 후 `argocd repo add … --upsert` |
| `invalid session: token signature is invalid` | 다른 Argo CD 인스턴스의 CLI 세션 → `argocd login` 다시 |

### 2-4. AppProject · ApplicationSet 적용

이 저장소를 clone 한 폴더에서:

```bash
kubectl apply -f argocd/env-cleanup-rbac.yaml -f argocd/project.yaml -f argocd/applicationset.yaml   # RBAC · Project 먼저 (5절)
# config-switch 를 쓰면 대신:  kubectl apply -f <getting-started-todo-app-gemini-agent>/argocd/config-switch.yaml

argocd app list
# todo-helm-dev   Synced     Healthy  Auto-Prune   ← dev 만 자동 Sync
# todo-helm-stg   OutOfSync  Missing  Manual
# todo-helm-prod  OutOfSync  Missing  Manual       ← stg · prod 는 사람이 Sync 할 때까지 대기
```

`argocd app get todo-helm-dev` · `kubectl get deploy,pods,svc -n todo-dev` 로 이미지 · 상태를 확인합니다.

---

## 3. GitHub Actions 에서 배포까지의 흐름

GitHub Actions 는 **클러스터에 직접 배포하지 않습니다.** 하는 일은 "이미지를 만들고, 이 저장소에 `image.tag` 를 바꾸는 PR 을 여는 것" 까지이고, 실제 배포는 그 PR 이 머지된 뒤 Argo CD 가 합니다.

```
 ① 개발자: getting-started-todo-app-gemini-agent main 에 push
      │
      ▼
 ② getting-started-todo-app-gemini-agent / ci-build-promote-publish.yml
      check-inputs → backend · client 테스트 → docker build + 스모크
        → publish : ghcr.io/shintenny/todo-gemini-agent-workflow:<SHA> (+ :main)   [GITHUB_TOKEN]
                    GAR …/shintaehyun-repo/todo-lab:<SHA>          [WIF, 선택]
        → promote : todo-lab-config_helm 을 checkout                     [CONFIG_REPO_TOKEN]
                    yq 로 envs/dev/values.yaml 의 image.tag = <SHA>
                    브랜치 promote/dev-<SHA7> push → PR "promote(dev): todo-app <SHA7>"
      │
      ▼
 ③ todo-lab-config_helm / validate.yml   (PR 검사: dev · stg · prod 렌더링 · 스키마 · lint)
      │
      ▼
 ④ 사람: PR 리뷰 · 머지  → main 커밋이 바뀜
      │
      ▼
 ⑤ Argo CD (GKE 안)   3분마다 main 을 Pull (또는 Refresh)
      charts/todo-app + envs/dev 렌더링 결과 ≠ 클러스터 상태 → OutOfSync
      todo-helm-dev 는 automated → 자동 Sync → 새 ReplicaSet → 노드가 ghcr 에서 이미지 pull
      readiness probe 통과 → Synced · Healthy
```

### 3-1. dev — main push 마다 자동

| 단계 | 어디서 | 결과 |
|---|---|---|
| 이미지 빌드 · push | App 저장소 publish job | `todo-lab:<SHA>` |
| 승격 PR | promote job (`TARGET_ENV=dev`, `IMAGE_TAG=github.sha`) | `promote/dev-<SHA7>` → PR |
| 검증 | 이 저장소 `validate.yml` | dev · stg · prod pass |
| 배포 | PR 머지 → Argo CD 자동 Sync | `todo-dev` 에 새 이미지 |

같은 SHA 로 다시 실행해도 브랜치만 갱신하고 PR 을 중복으로 만들지 않습니다. `image.tag` 가 이미 그 SHA 면 "이미 <SHA> 입니다" 로 끝납니다.
여러 번 push 해서 dev 승격 PR 이 여러 개 쌓이면 **가장 최신 PR 만 머지**하고 나머지는 닫습니다.

### 3-2. stg · prod — 검증된 SHA 를 수동 승격 (재빌드 없음)

```bash
# stg
gh workflow run ci-build-promote-publish.yml -R shintenny/getting-started-todo-app-gemini-agent --ref main \
  -f target_env=stg -f image_tag=<dev 에서 검증한 SHA>
# → check-inputs · promote 만 실행 (빌드 · publish 는 skipped) → PR "promote(stg)" → 머지 → argocd app sync todo-helm-stg (수동, 성공하면 Hook 이 dev 삭제)

# prod
gh workflow run ci-build-promote-publish.yml -R shintenny/getting-started-todo-app-gemini-agent --ref main \
  -f target_env=prod -f image_tag=<같은 SHA>
# → PR "promote(prod)" → 머지 → todo-helm-prod 는 OutOfSync 로 대기 (Sync 성공 시 Hook 이 dev · stg 삭제)
argocd app sync todo-helm-prod      # 사람이 승인 = Sync (평일 10~18시 KST 창, manualSync 허용)
argocd app wait todo-helm-prod --health --timeout 300
```

GUI: getting-started-todo-app-gemini-agent → Actions → **CI · Publish · Promote** → **Run workflow** → `target_env` · `image_tag` 입력.

`image_tag` 는 커밋 SHA 형식(`^[0-9a-f]{7,40}$`)만 허용됩니다. 해당 태그 이미지가 레지스트리에 있어야 하므로 반드시 **dev 에 배포됐던 SHA** 를 씁니다.

### 3-3. 실제 진행 예 (8c4095e)

| 환경 | 승격 PR | 반영 | 확인 |
|---|---|---|---|
| dev | #4 (자동 생성 · #2 · #3 은 닫음) | 자동 Sync | port-forward → `/api/greeting` OK |
| stg | #5 (workflow_dispatch run 46559582712) | 자동 Sync | port-forward → `/api/greeting` OK |
| prod | #6 (workflow_dispatch run 46569594736) | `argocd app sync todo-prod` | `http://34.64.252.42/api/greeting` OK |

> 이 표는 당시 구성(ApplicationSet `todo`, 앱 `todo-dev/stg/prod`, dev · stg 자동 Sync) 기준의 기록입니다. 지금은 앱 이름이 `todo-helm-<env>` 이고 stg 도 수동 Sync 입니다.

세 환경 모두 `ghcr.io/shintenny/todo-gemini-agent-workflow:8c4095e3f08b7ebb0e39ab75675a0740bc0c0a42` — Synced · Healthy.

> prod 의 LoadBalancer 는 **HTTP(80) 만** 엽니다. 브라우저가 `https://` 로 자동 전환하면 "This site can't be reached" 가 나므로 `http://<EXTERNAL-IP>` 로 직접 입력합니다.

### 3-4. 확인 · 롤백

```bash
argocd app list                                         # SYNC STATUS · HEALTH
argocd app get todo-helm-stg --refresh                       # 머지 직후 바로 반영하고 싶을 때
kubectl get deploy todo-app -n todo-stg -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
kubectl port-forward -n todo-stg svc/todo-app 8082:80   # dev · stg 는 ClusterIP
curl http://localhost:8082/api/greeting
```

- **롤백**: 해당 승격 PR 의 머지 커밋을 `git revert` (GitHub PR 화면의 **Revert** 버튼) → 머지 → Argo CD 가 이전 SHA 로 Sync (prod 는 다시 수동 Sync).
- 클러스터에서 `kubectl set image` 같은 직접 수정은 dev 에서 `selfHeal` 로 되돌려지고, stg · prod 는 OutOfSync 로 표시됩니다. 변경은 항상 이 저장소의 PR 로 합니다.

### 3-5. 필요한 자격 증명 정리

| 누가 | 무엇에 | 자격 증명 | 권한 |
|---|---|---|---|
| App CI publish | ghcr push | `GITHUB_TOKEN` (자동) | `packages: write` |
| App CI publish | GAR push (선택) | WIF → SA `gha-publisher` | `artifactregistry.writer` |
| App CI promote | 이 저장소에 브랜치 · PR | Secret `CONFIG_REPO_TOKEN` (Fine-grained PAT) | Contents · Pull requests: Read and write |
| Argo CD | 이 저장소 clone | Repository credential (Fine-grained PAT) | Contents: Read-only |
| GKE 노드 | 이미지 pull | 없음 (ghcr · GAR 모두 Public) | — |

---

## 4. App 저장소 promote job 수정 (Kustomize → Helm)

`getting-started-todo-app-gemini-agent/.github/workflows/ci-build-promote-publish.yml` 의 **Update newTag (overlays/<env>)** step 을 아래로 바꿉니다. 나머지(PR 생성 step)는 그대로입니다.

```yaml
      - name: Update image.tag (envs/<env>/values.yaml)
        working-directory: config
        run: |
          F="envs/${TARGET_ENV}/values.yaml"
          # 차트 기본값의 이미지 이름과 env.IMAGE 가 다르면 엉뚱한 이미지로 승격되므로 먼저 확인
          REPO=$(yq '.image.repository' charts/todo-app/values.yaml)
          if [ "$REPO" != "$IMAGE" ]; then
            echo "::error file=charts/todo-app/values.yaml::image.repository('${REPO}') 와 env.IMAGE('${IMAGE}') 가 다릅니다."
            exit 1
          fi
          yq -i '.image.tag = strenv(IMAGE_TAG)' "$F"
          cat "$F"
```

`env.IMAGE` 주석의 "overlays/*/kustomization.yaml images[].name" 도 "charts/todo-app/values.yaml 의 image.repository" 로 고칩니다.

---

## 5. 승격(Sync)할 때마다 이전 단계 앱을 정지 · 삭제하기

새 환경을 **Sync 하고 정상(Healthy)이 되면**, 그보다 앞선 단계 앱을 모두 Argo CD 에서 지우고 리소스(Deployment · Service)까지 삭제합니다. 트리거는 **Sync 성공**이라서 UI(SYNC 버튼) · CLI(`argocd app sync`) · 승격 PR 머지 후 자동 Sync 어느 경로든 같습니다.

### 5-1. 동작 규칙

| Sync 하는 앱 | 성공(Healthy) 후 삭제되는 앱 |
|---|---|
| `todo-dev` | 없음 |
| `todo-stg` | **`todo-dev`** |
| `todo-prod` | **`todo-dev`, `todo-stg`** (살아 있는 것만) |

- 이미 없는 앱은 건너뜁니다. (예: dev 가 이미 지워진 뒤 prod 를 Sync 하면 stg 만 삭제)
- **새 환경이 Healthy 가 된 뒤에만** 지우므로 prod 가 뜨기 전에 stg 가 사라지는 공백이 없습니다. Sync 가 실패하면 Hook 이 실행되지 않아 이전 앱이 그대로 남습니다.

### 5-2. 구조 — Argo CD PostSync Hook

```
todo-stg(또는 prod) Sync ─▶ 리소스 적용 ─▶ Healthy ─▶ PostSync Hook(Job) 실행
                                                       │
         Job: ① 이전 앱 Application 에 finalizer 보장
              ② 클러스터 ApplicationSet `todo-helm` 의 elements 에서 해당 env 항목 제거
                                                       │
         ApplicationSet 컨트롤러 ─▶ Application 삭제 ─▶ finalizer 가 Deployment · Service 까지 삭제
```

**왜 Application 을 직접 지우지 않고 `elements` 를 고치나** — Application 만 지우면 ApplicationSet 이 `elements` 에 남은 항목으로 **곧바로 다시 만듭니다.** 항목 자체를 제거해야 삭제가 유지됩니다.

### 5-3. 추가 · 변경한 파일

| 파일 | 내용 |
|---|---|
| `charts/todo-app/templates/cleanup-job.yaml` | `argocd.argoproj.io/hook: PostSync` Job. `alpine/k8s` 이미지의 `kubectl` 로 위 ①②를 수행. 성공하면 Job 삭제(`HookSucceeded`) |
| `charts/todo-app/templates/cleanup-serviceaccount.yaml` | Job 용 ServiceAccount `env-cleanup` |
| `charts/todo-app/values.yaml` | `cleanup.removeEnvs: ""`(기본: Hook 렌더링 안 함) · `cleanup.image` |
| `envs/stg/values.yaml` | `cleanup.removeEnvs: "dev"` |
| `envs/prod/values.yaml` | `cleanup.removeEnvs: "dev stg"` |
| `envs/dev/values.yaml` | 변경 없음 (지울 이전 단계가 없음) |
| `argocd/env-cleanup-rbac.yaml` | argocd 네임스페이스의 Role · RoleBinding (아래 5-4) |
| `argocd/project.yaml` | `namespaceResourceWhitelist` 에 `ServiceAccount` · `batch/Job` 추가 |
| `argocd/applicationset.yaml` | template 에 `resources-finalizer.argocd.argoproj.io` 추가 (Application 삭제 시 리소스도 삭제), 안내 주석 |

Hook 은 `{{- if .Values.cleanup.removeEnvs }}` 로 감싸져 있어, 값이 있는 환경(stg · prod)에서만 렌더링됩니다. 삭제 대상은 values 한 줄로 바꿉니다.

```yaml
# envs/prod/values.yaml
cleanup:
  removeEnvs: "dev stg"        # 공백으로 구분
```

Job 안의 핵심 로직(요약):

```sh
for E in $REMOVE_ENVS; do
  kubectl -n argocd patch application "$APP_PREFIX-$E" --type=merge -p '{"metadata":{"finalizers":["resources-finalizer.argocd.argoproj.io"]}}'
  IDX=$(kubectl -n argocd get applicationset todo-helm -o jsonpath='{range .spec.generators[0].list.elements[*]}{.env}{"\n"}{end}' | grep -nx "$E" | cut -d: -f1)
  [ -z "$IDX" ] && continue                                   # 이미 없으면 건너뜀
  kubectl -n argocd patch applicationset todo-helm --type=json -p "[{\"op\":\"remove\",\"path\":\"/spec/generators/0/list/elements/$((IDX-1))\"}]"
done
```

`elements` 의 위치를 이름으로 찾아 제거하므로 순서가 바뀌어도 안전합니다.

> Argo CD 는 차트를 `helm template` 으로 렌더링하므로, 이 Job 은 Helm Hook(`helm.sh/hook`)이 아니라 **Argo CD Hook 어노테이션**(`argocd.argoproj.io/hook`)으로 동작합니다.

### 5-4. 권한 (보안상 알아둘 점)

Job 은 argocd 네임스페이스의 리소스를 고쳐야 해서 권한이 필요합니다. **최소 범위로만** 부여했습니다.

| 권한 | 대상 | 동사 |
|---|---|---|
| `applicationsets` | `todo-helm` 하나 (`resourceNames`) | `get`, `patch` |
| `applications` | `todo-helm-dev`, `todo-helm-stg` 두 개만 | `get`, `patch` |

- 이 권한은 ServiceAccount `env-cleanup` (todo-stg · todo-prod 네임스페이스)에만 바인딩됩니다.
- AppProject 의 destination 이 `todo-*` 로 제한돼 있어 argocd 네임스페이스 리소스는 차트에 넣을 수 없습니다. 그래서 Role · RoleBinding 은 `argocd/` 폴더에서 관리합니다.
- **그래도 `envs/stg` · `envs/prod` 와 차트 템플릿을 수정할 수 있는 사람은 Job 을 통해 ApplicationSet 을 patch 할 수 있습니다.** 이 파일들의 변경은 PR 리뷰 · 승인 대상으로 취급하세요. (prod 는 삭제 대상이 아니라서 Application `todo-helm-prod` 에는 권한이 없습니다.)

### 5-5. 적용 순서 (순서가 중요합니다)

`argocd/` 의 설정이 **먼저** 클러스터에 있어야 합니다. 먼저 올리지 않으면 Job · ServiceAccount 가 AppProject 화이트리스트에 막혀 **todo-stg · todo-prod Sync 가 실패**합니다.

```bash
# 1. Argo CD 쪽 설정 먼저 (이 저장소를 clone 한 폴더에서)
kubectl apply -f argocd/env-cleanup-rbac.yaml -f argocd/project.yaml -f argocd/applicationset.yaml

# 2. 차트 · envs · argocd 변경을 main 에 커밋 · push (PR 머지)
# 3. 이후 todo-stg · todo-prod 를 Sync
```

- 1번의 `applicationset.yaml` 은 이 저장소 버전(Helm 차트 `charts/todo-app` 을 소스로 함)이라, **현재 Kustomize 로 운영 중인 클러스터에 apply 하면 앱의 소스가 Helm 으로 바뀝니다.** 전환 메모(위)를 확인한 뒤 적용하세요.
- 이 파일의 `auto` 값(dev · stg = `true`)도 그대로 적용됩니다. 수동 Sync 를 유지하려면 `auto` 를 `false` 로 고쳐서 apply 하세요.
- App 저장소 promote job 은 이 기능 때문에 바꿀 것이 없습니다 (4절의 `image.tag` 수정만 필요).

확인:

```bash
kubectl -n todo-stg get job,sa            # Sync 직후 Job 이 보이다가 성공하면 삭제됨
kubectl -n argocd get applicationset todo-helm -o jsonpath='{.spec.generators[0].list.elements}{"\n"}'
kubectl -n argocd get applications        # 이전 단계 앱이 사라졌는지
```

### 5-6. 주의할 점

| 항목 | 내용 |
|---|---|
| **todo-root(App of Apps) 와 함께 쓰지 마세요** | `todo-root` 의 `selfHeal` 은 Git 의 `elements`(세 항목)로 즉시 되돌려 Hook 이 지운 앱이 **다시 생성**됩니다. 이 구성은 `kubectl apply` 로 직접 관리하는 경우에 맞습니다. |
| **삭제한 앱을 되살리기** | 삭제된 항목은 클러스터에서만 빠진 것이고 Git 에는 남아 있습니다. `kubectl apply -f argocd/applicationset.yaml` 로 복원한 뒤 해당 앱을 Sync 하세요. 새 dev 를 띄울 때도 같습니다. |
| **Git 과 클러스터가 달라짐** | 클러스터의 ApplicationSet 이 Git 파일과 다른 상태가 정상입니다. 같은 파일을 다시 apply 하면 삭제된 앱이 되살아납니다. |
| **자동 Sync 앱에서의 동작** | stg 가 자동 Sync 라면 머지 직후 Sync → Hook 도 자동으로 실행되어 dev 가 곧바로 삭제됩니다. 수동 Sync 라면 사람이 SYNC 를 눌러 Healthy 가 된 시점에 삭제됩니다. |
| **데이터 유실** | 볼륨이 `emptyDir`(SQLite) 라서 삭제된 앱의 데이터는 복구되지 않습니다. |
| **네임스페이스는 남음** | 앱을 지워도 `todo-dev` 등 Namespace 는 빈 채로 남습니다. 필요하면 `kubectl delete ns todo-dev`. |
| **Hook 실패 시** | `PostSync` 가 실패하면 앱이 Degraded 로 보일 수 있습니다. `kubectl -n todo-stg logs job/cleanup-previous-envs` 로 원인을 봅니다. 이미지 pull · RBAC 가 흔한 원인입니다. |
| **롤백** | `git revert` 후 Sync 하면 이전 환경 설정으로 돌아가지만, **이미 삭제된 이전 단계 앱은 자동 복원되지 않습니다** (위 "되살리기" 필요). |
| **`helm list` · `helm rollback`** | 이 Hook 은 `helm template` 렌더링 기준이라 Helm release 가 없습니다. 로컬 확인은 `helm template` 으로 합니다. |

로컬 렌더링으로 Hook 이 어느 환경에 붙는지 확인:

```bash
helm template todo-app charts/todo-app -n todo-dev  -f envs/dev/values.yaml  | grep -c 'kind: Job'   # 0
helm template todo-app charts/todo-app -n todo-stg  -f envs/stg/values.yaml  | grep -A1 REMOVE_ENVS   # dev
helm template todo-app charts/todo-app -n todo-prod -f envs/prod/values.yaml | grep -A1 REMOVE_ENVS   # dev stg
```

### 5-7. 원래 방식(모든 환경 유지)으로 되돌리기

- `envs/stg` · `envs/prod` 의 `cleanup.removeEnvs` 를 `""` 로 두거나 항목을 삭제합니다 (Hook 이 렌더링되지 않음).
- `argocd/applicationset.yaml` 을 다시 apply 해 세 항목을 복원합니다.
- (선택) `argocd/env-cleanup-rbac.yaml` 을 `kubectl delete -f` 하고 `project.yaml` 의 `ServiceAccount` · `Job` 화이트리스트를 제거합니다.
- `finalizers` 는 남겨 두면 앱을 지울 때 리소스까지 삭제되므로, 이전처럼 "앱만 등록 해제" 를 원하면 함께 제거합니다.

### 5-8. UI 의 Delete 를 눌러도 앱이 사라지지 않는 이유와 삭제 방법

**증상** — Argo CD UI 에서 `todo-dev` 등을 Delete 해도 잠시 뒤 같은 앱이 다시 나타납니다.

**원인** — 이 앱들은 ApplicationSet `todo-helm` 가 관리합니다. ApplicationSet 은 "`elements` 목록 = 있어야 할 앱" 규칙으로 동작하므로, 목록에 항목이 남아 있으면 앱을 지워도 **몇 초 안에 다시 만듭니다.** (컨트롤러 로그에 `created Application` 이 Delete 때마다 찍힘) 5-2절의 Hook 은 **Sync 성공 시에만** 항목을 제거하고, UI Delete 는 감지하지 않습니다.

| 방법 | 결과 |
|---|---|
| UI · CLI 의 Delete (`argocd app delete`) | 앱이 지워졌다가 **ApplicationSet 이 다시 생성** |
| **ApplicationSet 의 `elements` 에서 항목 제거** | 앱이 삭제되고 **되살아나지 않음** (finalizer 로 Deployment · Service 도 삭제) |

**삭제 방법 (환경 이름만 바꿔서 한 번에 한 환경씩)**

```bash
E=dev        # dev | stg | prod
IDX=$(kubectl -n argocd get applicationset todo-helm \
        -o jsonpath='{range .spec.generators[0].list.elements[*]}{.env}{"\n"}{end}' | grep -nx "$E" | cut -d: -f1)
[ -n "$IDX" ] && kubectl -n argocd patch applicationset todo-helm --type=json \
  -p "[{\"op\":\"remove\",\"path\":\"/spec/generators/0/list/elements/$((IDX-1))\"}]"
```

- 이름으로 위치를 찾으므로 `elements` 순서가 바뀌어도 안전합니다. (이미 없으면 아무것도 하지 않음)
- 확인: `kubectl -n argocd get applications` 에서 해당 앱이 사라지고, `kubectl get deploy,svc -n todo-<env>` 가 비어 있어야 합니다.
- 네임스페이스 `todo-<env>` 는 빈 채로 남습니다. 필요하면 `kubectl delete ns todo-<env>`.

**다시 띄우기** — 삭제한 항목은 클러스터에서만 빠진 것이고 Git 에는 남아 있으므로, `kubectl apply -f argocd/applicationset.yaml` 로 복원한 뒤 UI 에서 해당 앱을 SYNC 합니다.

**UI 에서 Delete 가 쓸모 있는 경우** — 앱을 지우면 ApplicationSet 이 **새로 만들기** 때문에, 상태가 꼬인 앱을 초기화하는 용도로는 쓸 수 있습니다. (finalizer 가 있어 배포된 리소스도 함께 지워지고, 새 앱은 수동 Sync 이므로 SYNC 를 눌러야 다시 배포됩니다.)

> 이 구성에서는 "이전 단계 앱 삭제" 는 **Sync 성공 후 Hook(자동)** 또는 **위 명령(수동)** 으로 합니다. UI 의 Delete 로 영구 삭제하려면 ApplicationSet 을 쓰지 않고 앱을 독립 Application 으로 분리해야 하는데, 그러면 Hook 으로 이전 앱을 정리할 수 없게 됩니다.

---

## 6. todo-dev · stg · prod 앱을 띄울 때 내부적으로 일어나는 일

> 이 절의 실행 기록(출력 예의 `todo-dev` · `todo-stg` · `todo-prod`)은 Config 저장소 전환 기능을 넣기 전, Application 이름이 `todo-<env>` 이던 때의 것입니다. 현재 이름은 `todo-helm-<env>` 입니다 (7절).

앱을 "띄운다" 는 것은 두 단계입니다.

| 단계 | 하는 일 | 누가 |
|---|---|---|
| **① 앱 생성** | ApplicationSet 이 `todo-dev` · `todo-stg` · `todo-prod` **Application 객체** 3개를 만든다 (이 시점엔 클러스터에 워크로드가 없음 → `OutOfSync / Missing`) | ApplicationSet 컨트롤러 |
| **② Sync(배포)** | 차트를 렌더링해 Deployment · Service 등을 **실제로 생성**한다 → `Synced / Healthy` | Argo CD application-controller |

```
kubectl apply (project · rbac · applicationset)
      │
      ▼  ① ApplicationSet 컨트롤러가 elements(dev · stg · prod)마다 Application 생성
 Application todo-dev / todo-stg / todo-prod   (OutOfSync · Missing, 수동 Sync 라 대기)
      │
      ▼  ② Sync 요청 (UI 의 SYNC 버튼 · argocd app sync · Application 의 operation 필드)
 application-controller ─▶ repo-server : Git clone + helm template
      ─▶ 렌더링 결과와 클러스터 비교 ─▶ 리소스 apply ─▶ 상태 평가(Healthy) ─▶ PostSync Hook
```

### 6-1. 실제로 실행한 명령 (todo-dev 기동, 2026-12-02)

앞서 클러스터의 앱이 모두 삭제된 상태(ApplicationSet `elements` = `[]`)에서 아래 순서로 진행했습니다. 모두 이 저장소를 clone 한 폴더(`todo-lab-config_helm`)에서 실행했습니다.

**① 적용할 Git 상태 확인** — 내 PC 의 로컬 파일이 GitHub `main` 과 같은지 확인

이번 작업에는 서로 다른 두 곳의 파일이 쓰입니다. 둘이 어긋나면 클러스터에 올린 설정과 Argo CD 가 읽는 내용이 달라지므로, apply 전에 "지금 올리려는 로컬 파일 = 원격 `main`" 인지 확인합니다.

| 어디의 파일 | 누가 읽나 | 용도 |
|---|---|---|
| **내 PC 의 로컬 파일** (`argocd/project.yaml` 등) | `kubectl apply` | Argo CD 자체 설정(AppProject · ApplicationSet · RBAC)을 클러스터에 올림 |
| **GitHub 의 `main`** | 클러스터 안의 Argo CD | 앱의 차트 · values(`charts/todo-app` · `envs/<env>`)를 가져와 배포 |

| 명령 | 의미 |
|---|---|
| `git fetch origin -q` | GitHub 의 최신 상태를 내려받아 `origin/main` 정보만 갱신 (작업 파일은 바뀌지 않음) |
| `git rev-parse --short HEAD` · `… origin/main` | 로컬의 현재 커밋 · 원격 `main` 의 최신 커밋 ID. **같으면** 같은 커밋을 가리킴 |
| `git status --short \| wc -l` | 커밋하지 않은 수정 파일 개수. **0** 이면 로컬 파일이 그 커밋과 정확히 같음 |

세 값이 모두 맞아야(ID 동일 · 미커밋 0) 통과입니다. 아니면 `git pull` 또는 커밋 · push 로 먼저 맞춘 뒤 apply 합니다. 이 단계는 클러스터를 변경하지 않는 **확인용** 입니다.

```bash
git fetch origin -q
git rev-parse --short HEAD ; git rev-parse --short origin/main ; git status --short | wc -l
# 이번 결과: HEAD=6d4571d, origin/main=6d4571d, 미커밋=0  → 로컬이 원격 main 과 같음 (통과)
```

**② 세 환경을 수동 Sync 로 올릴 사본 만들기 (Git 파일은 그대로)**

```bash
yq '.spec.generators[0].list.elements[].auto = false' argocd/applicationset.yaml > applicationset-manual.yaml
```

- 당시 저장소 파일은 dev · stg 가 `auto: true` 였습니다 (지금은 dev 만 `true`). 그대로 apply 하면 `todo-stg` 가 **자동 Sync** 되고, 그 순간 PostSync Hook(5절)이 `todo-dev` 를 삭제합니다. 그래서 클러스터에 올릴 **사본에서만** `auto: false` 로 바꿨습니다.

**③ 서버 dry-run 으로 사전 검증 (아무것도 변경하지 않음)**

```bash
kubectl apply --dry-run=server -f argocd/project.yaml -f argocd/env-cleanup-rbac.yaml -f applicationset-manual.yaml
# appproject.argoproj.io/todo configured (server dry run)
# role.rbac.authorization.k8s.io/env-cleanup created (server dry run)
# rolebinding.rbac.authorization.k8s.io/env-cleanup created (server dry run)
# applicationset.argoproj.io/todo configured (server dry run)
```

**④ 실제 적용 → ① 앱 생성**

```bash
kubectl apply -f argocd/project.yaml -f argocd/env-cleanup-rbac.yaml -f applicationset-manual.yaml
kubectl -n argocd get applications
# todo-dev   OutOfSync  Missing
# todo-stg   OutOfSync  Missing
# todo-prod  OutOfSync  Missing
```

| 적용한 파일 | 효과 |
|---|---|
| `project.yaml` | AppProject `todo` 의 `sourceRepos` 가 `…/todo-lab-config_helm.git` 이 됨, `ServiceAccount` · `batch/Job` 허용 (없으면 UI 에서 앱 생성 시 `not permitted in project 'todo'`) |
| `env-cleanup-rbac.yaml` | argocd 네임스페이스에 Role · RoleBinding `env-cleanup` 생성 (stg · prod 의 Hook 이 쓸 최소 권한) |
| `applicationset-manual.yaml` | ApplicationSet `todo-helm` 갱신 → 컨트롤러가 Application 3개 생성 |

생성된 Application 은 `source`(`todo-lab-config_helm.git` · `charts/todo-app` · `valueFiles: ../../envs/<env>/values.yaml` · `releaseName: todo-app`), `destination`(`todo-<env>`), `syncOptions: CreateNamespace=true`, finalizer 를 갖고, `auto: false` 라 **`automated` 가 없습니다.**

**⑤ todo-dev 만 Sync 요청 → ② 배포**

```bash
kubectl -n argocd patch application todo-helm-dev --type=merge \
  -p '{"operation":{"initiatedBy":{"username":"admin"},"sync":{"revision":"main"}}}'
```

- Application 의 `operation` 필드는 "지금 이 작업을 실행하라" 는 요청입니다. application-controller 가 이를 감지해 Sync 를 수행하고 끝나면 `status.operationState` 에 결과를 기록합니다. **UI 의 SYNC 버튼 · `argocd app sync todo-helm-dev` 가 하는 일과 같습니다.** (`argocd` CLI 로그인 없이 `kubectl` 만으로 가능)

**⑥ 완료까지 대기**

```bash
kubectl -n argocd get application todo-helm-dev \
  -o jsonpath='{.status.sync.status}/{.status.health.status}/{.status.operationState.phase}'
# OutOfSync/Missing/Running  →  Synced/Healthy/Succeeded   (약 20초)
```

**⑦ 결과 확인**

```bash
kubectl get deploy,pods,svc -n todo-dev
# deployment.apps/todo-app 1/1 · pod Running · service/todo-app ClusterIP :80
kubectl get deploy todo-app -n todo-dev -o jsonpath='{.spec.template.spec.containers[0].image}'
# ghcr.io/shintenny/todo-gemini-agent-workflow:8c4095e3f08b7ebb0e39ab75675a0740bc0c0a42   ← envs/dev/values.yaml 의 image.tag
kubectl -n todo-dev port-forward svc/todo-app 18090:80   # 다른 셸에서
curl http://localhost:18090/api/greeting                  # {"greeting":"Hello world!"}  HTTP 200
```

### 6-2. Sync 가 내부에서 하는 일 (⑤ 이후 Argo CD 안)

| 순서 | 컴포넌트 | 동작 |
|---|---|---|
| 1 | application-controller | `operation` 을 감지하고 Sync 작업 시작 (AppProject 의 허용 저장소 · 대상 · 리소스 종류, prod 는 Sync Window 도 검사) |
| 2 | repo-server | Git `main` 을 clone 하고 `charts/todo-app` 을 **`helm template`** 으로 렌더링 (릴리스 이름 `todo-app`, 네임스페이스 `todo-<env>`, 값 파일 `envs/<env>/values.yaml`). `helm install` 이 아니라서 Helm release(Secret)는 만들어지지 않음 |
| 3 | application-controller | 렌더링 결과(원하는 상태)와 클러스터 현재 상태를 비교 → 차이 계산 |
| 4 | application-controller | `CreateNamespace=true` 로 `todo-<env>` 가 없으면 생성 → ServiceAccount · Service · Deployment 를 `kubectl apply` 와 같은 방식으로 적용 |
| 5 | application-controller | Deployment 의 readiness probe(`/api/greeting`)가 통과해 **Healthy** 가 될 때까지 대기 |
| 6 | application-controller | (stg · prod 만) **PostSync Hook** Job `cleanup-previous-envs` 실행 → 이전 단계 앱 삭제 (5절) |
| 7 | application-controller | `operationState.phase = Succeeded`, `Synced / Healthy` 기록 |

로컬에서 2번 렌더링 결과를 직접 보려면:

```bash
helm template todo-app charts/todo-app -n todo-dev -f envs/dev/values.yaml
```

### 6-3. 환경별로 띄울 때의 차이

| 항목 | todo-dev | todo-stg | todo-prod |
|---|---|---|---|
| 값 파일 | `envs/dev/values.yaml` | `envs/stg/values.yaml` | `envs/prod/values.yaml` |
| 렌더링되는 리소스 | Service · Deployment | **+ ServiceAccount `env-cleanup` · Job `cleanup-previous-envs`(PostSync)** | 〃 |
| Service 타입 | ClusterIP | ClusterIP | **LoadBalancer** (외부 IP 할당) |
| 메모리 limit | 256Mi | 256Mi | **512Mi** |
| Sync 후 삭제되는 앱 | 없음 | `todo-dev` | `todo-dev`, `todo-stg` |
| Sync Window | 없음 | 없음 | 평일 10:00 KST 부터 8시간 (수동 Sync 는 창 밖에서도 허용) |
| 이번 기동 | ✅ Sync 함 (`Synced / Healthy`) | ❌ 아직 Sync 안 함 (`OutOfSync / Missing`) | ❌ 아직 Sync 안 함 (`OutOfSync / Missing`) |

### 6-4. stg · prod 를 띄울 때 실행하게 될 명령 (아직 실행하지 않음)

명령 형태는 dev 와 같고 앱 이름만 다릅니다.

```bash
kubectl -n argocd patch application todo-helm-stg  --type=merge -p '{"operation":{"initiatedBy":{"username":"admin"},"sync":{"revision":"main"}}}'
kubectl -n argocd patch application todo-helm-prod --type=merge -p '{"operation":{"initiatedBy":{"username":"admin"},"sync":{"revision":"main"}}}'
# 또는 UI 의 SYNC → SYNCHRONIZE,  argocd app sync todo-helm-stg
```

**todo-stg 를 Sync 하면**
1. 6-2 의 1~5 단계로 `todo-stg` 네임스페이스에 ServiceAccount · Service · Deployment 생성, Healthy 대기
2. PostSync Hook Job 이 실행되어 `todo-dev` 의 finalizer 를 보장하고, ApplicationSet `elements` 에서 `dev` 를 제거
3. ApplicationSet 컨트롤러가 `todo-dev` Application 을 삭제 → finalizer 가 `todo-dev` 의 Deployment · Service 까지 삭제
4. 결과: `todo-stg` 만 남음 (`todo-dev` 는 사라짐)

```bash
kubectl -n todo-stg get job,sa            # Job 은 성공하면 곧 삭제됨
kubectl -n argocd get applications        # todo-dev 가 사라졌는지
kubectl -n argocd get applicationset todo-helm -o jsonpath='{.spec.generators[0].list.elements}{"\n"}'
```

**todo-prod 를 Sync 하면**
1. `todo-prod` 에 Service(**LoadBalancer**) · Deployment(512Mi) 생성 — GKE 가 **외부 IP** 를 할당 (수십 초 소요, `kubectl get svc -n todo-prod -w`)
2. Healthy 후 Hook Job 이 `dev` · `stg` 를 `elements` 에서 제거 (이미 없는 앱은 건너뜀) → 해당 Application · 리소스 삭제
3. 결과: `todo-prod` 만 남음

```bash
kubectl get svc todo-app -n todo-prod     # EXTERNAL-IP 확인
curl http://<EXTERNAL-IP>/api/greeting    # HTTP(80) 만 열림 — 브라우저는 http:// 로 직접 입력
```

> 세 환경을 **동시에** 띄워 두려면 이 Hook 을 꺼야 합니다 (`envs/stg` · `envs/prod` 의 `cleanup.removeEnvs: ""`, 5-7절). 지금 구성에서는 stg 를 Sync 하는 순간 dev 가, prod 를 Sync 하는 순간 stg 가 삭제됩니다.

### 6-5. 같은 일을 하는 다른 방법

| 하고 싶은 일 | UI | `argocd` CLI | `kubectl` (이번에 사용) |
|---|---|---|---|
| 앱 생성 | (ApplicationSet 이 자동) | — | `kubectl apply -f applicationset…yaml` |
| Sync | 앱 카드 **SYNC → SYNCHRONIZE** | `argocd app sync todo-helm-dev` | `kubectl -n argocd patch application todo-helm-dev --type=merge -p '{"operation":{…}}'` |
| 완료 대기 | 앱 화면 상태 | `argocd app wait todo-helm-dev --health --timeout 300` | `kubectl -n argocd get application todo-helm-dev -o jsonpath='{.status…}'` 반복 |
| Git 변경 즉시 감지 | **REFRESH** | `argocd app get todo-helm-dev --refresh` | `kubectl -n argocd annotate application todo-helm-dev argocd.argoproj.io/refresh=normal --overwrite` |

`argocd` CLI 는 `argocd login` 이 필요하지만, `kubectl` 방식은 kubeconfig 만 있으면 됩니다.


---

## 7. Config 저장소 선택(`CONFIG_REPO`)에 따른 앱 자동 전환

`getting-started-todo-app-gemini-agent` 워크플로의 `env.CONFIG_REPO` 를 바꿔 push 하면, Argo CD 가 이를 읽어 **비활성 저장소의 앱은 삭제하고 활성 저장소의 앱을 기동**합니다 (전체 설명 · 구조 · 설치 순서: `getting-started-todo-app-gemini-agent/ArgoCD-workflow.md` 6절).

| 이 저장소가 | 클러스터 상태 |
|---|---|
| **활성** (`CONFIG_REPO: shintenny/todo-lab-config_helm`) | ApplicationSet `todo-helm` → Application `todo-helm-dev`(자동 Sync) · `todo-helm-stg` · `todo-helm-prod`(수동 Sync) |
| **비활성** (`…_kustomize` 가 활성) | `todo-helm` ApplicationSet 과 `todo-helm-*` 앱이 삭제됨 (리소스 포함) |

**이 저장소에서 바뀐 것**

| 파일 | 내용 |
|---|---|
| `argocd/applicationset.yaml` | ApplicationSet `todo` → **`todo-helm`**, Application `todo-{{.env}}` → **`todo-helm-{{.env}}`**, 라벨 `config: helm`, `auto` 는 **dev 만 true** (stg 가 자동이면 Sync 즉시 Hook 이 dev 를 삭제) |
| `argocd/project.yaml` | `sourceRepos` 에 helm · kustomize 두 저장소 모두 허용 (전환 중 이전 저장소 앱이 삭제되는 동안에도 필요) |
| `argocd/env-cleanup-rbac.yaml` | Hook 이 고칠 수 있는 이름: ApplicationSet `todo-helm`, Application `todo-helm-dev` · `todo-helm-stg` |
| `charts/todo-app/templates/cleanup-job.yaml` · `values.yaml` | Hook 스크립트가 이름을 `APP_PREFIX` · `APPSET_NAME`(`cleanup.appPrefix` · `cleanup.appSetName` values, 값 `todo-helm`)으로 받음 |

- 이 문서의 명령어에 나오는 `argocd app … todo-helm-<env>` · `applicationset todo-helm` 는 이 이름 규칙을 따릅니다. 본문에서 `todo-dev` 처럼 줄여 쓴 곳은 **환경(네임스페이스)** 을 가리킵니다.
- 전환하면 비활성 저장소의 **prod 도 삭제**됩니다 (LoadBalancer 외부 IP 해제, 서비스 중단 · 데이터 유실). 새 prod 는 수동 Sync 이고 IP 가 새로 할당됩니다.
- 활성이 되는 저장소의 `main` 에 위 변경이 push 되어 있어야 합니다.
