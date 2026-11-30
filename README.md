# KWU_DS_06
2026-2 광운대학교 자료구조 6팀:
서울시 버스노선별 정류장별 시간대별 승하차 인원 현황

---

## 1. 프로젝트 토픽 및 문제 정의

서울시 공공 버스 데이터(노선-정류장 순번, 구간별 운행시간, 시간대별 승하차 인원)를 결합해 **시간대별 구간 혼잡도를 추정**하고, 출발 시각 이후 **시간 경과에 따라 변화하는 교통 상황을 반영하여 혼잡 회피 경로를 탐색**하는 자료구조 및 알고리즘 프로젝트입니다.

### 핵심 문제 모델링

| 구분 | 설명 |
| :--- | :--- |
| 그래프 모델 | 정류장을 정점(Node), 노선별 연속 정류장 구간을 간선(Edge)으로 두는 **방향 있는 멀티그래프(Directed Multigraph)** |
| 시간 의존성 | 00시~23시까지 24개 시간대별 그래프(`graph_00.bin` ~ `graph_23.bin`)를 구축하고, 이동 중 정각 경과 시 다음 시간대 그래프로 상태 전이 |
| 목적 함수 | 단순 최단 시간뿐 아니라 혼잡도 페널티(`alpha`) 및 극단적 혼잡 회피 비용을 비교 탐색 |

### 경로 탐색 비용 함수 (`Search/Graph.hpp`)

| 탐색 모드 | 간선 가중치 수식 | 비고 |
| :--- | :--- | :--- |
| 최단 시간 (`alpha = 0`) | `cost = travelTime` | 순수 이동 시간 최소화 |
| 혼잡 회피 (`alpha > 0`) | `cost = travelTime * (1.0 + alpha * congestion)` | 혼잡도 가중치 부여, 기본값: `alpha = 4.0` |
| 극단적 혼잡 회피 (`--extreme`) | `cost = congestion * travelTime` | 혼잡 구간 노출 최소화 |

---

## 2. 전체 데이터 파이프라인

```mermaid
flowchart LR
    RAW["원본 CSV 데이터\n(노선ID / 정류소순번 / 구간속도 / 승하차)"]
    EDGE["Postprocessing/bus_edge.cpp\n노선 순번 기반 방향 간선 생성"]
    CONG["Postprocessing/congestion.cpp\n승하차 균형 보정 및 혼잡도 추정"]
    BIN["Search/graphs/graph_00..23.bin\n24개 시간대 바이너리 그래프 (BUSG v2)"]
    PATH["Search/Pathfinder.cpp\n자체 ds 자료구조 기반\n시간 의존 Dijkstra / 도달성 탐색"]
    UI["UI/bus_route_logic.py & dashboard.py\nHaversine 매핑, 후보 필터링,\n경로 비교 및 지도 시각화"]

    RAW --> EDGE
    EDGE --> CONG
    CONG --> BIN
    BIN --> PATH
    PATH --> UI
```

---

## 3. 자료구조 설계

탐색 엔진(`Search/`)은 C++ STL 컨테이너 및 알고리즘 헤더(`<vector>`, `<unordered_map>`, `<queue>`, `<set>`, `<algorithm>`)에 의존하지 않고 `Search/Datastructure.hpp`의 `ds` 네임스페이스에 직접 구현한 자료구조를 사용합니다.

### 3.1 자체 구현 자료구조 요약 (`Search/Datastructure.hpp`)

| 자료구조 | 내부 구현 방식 | 시간 복잡도 (핵심 연산) | 주요 활용처 |
| :--- | :--- | :--- | :--- |
| `ds::Array<T, N>` | 고정 크기 정적 배열 | 인덱스 접근 $O(1)$ | `UnifiedStopIndex`의 24시간대 노드 매핑 (`Array<int, 24>`) |
| `ds::Vector<T>` | 배치 `new` / 명시적 소멸자, 2배 용량 확장(초기 8) | 임의 접근 $O(1)$, 끝 삽입 분할 상환 $O(1)$ | 정점/간선 저장소, 인접 리스트, 힙 내부 버퍼 |
| `ds::Queue<T>` | 원형 버퍼(Circular Buffer, 초기 16, 2배 확장) | `push` / `pop` / `front` 분할 상환 $O(1)$ | `Graph::reachable` BFS 탐색 큐 |
| `ds::PriorityQueue<T, Cmp>` | `ds::Vector<T>` 기반 완전 이진 힙 (`siftUp` / `siftDown`) | `push` / `pop` $O(\log N)$, `top` $O(1)$ | `shortestPath`, `shortestPathTimeDependent` 최소 힙 |
| `ds::HashMap<K, V, H>` | Separate Chaining, 2의 거듭제곱 버킷, Load Factor 0.75 리해싱 | 탐색 / 삽입 평균 $O(1)$ | `idToIdx`, `UnifiedStopIndex`, `StopDirectory` |
| `ds::HashSet<K, H>` | `ds::HashMap<K, char>` 래퍼 | 삽입 / 포함 확인 평균 $O(1)$ | `Graph::neighbors` 인접 정류장 중복 제거 |
| `ds::OrderedSet<T>` | AVL 트리 (높이 균형, LL/RR/LR/RL 회전) | 삽입 / 탐색 $O(\log N)$, 중위 순회 $O(N)$ | `Graph::routesAt` 노선명 사전순 정렬 및 중복 제거 |

### 3.2 해시맵 / 원형 큐 / AVL 트리 내부 구조

```text
[1] ds::HashMap<K, V> (Separate Chaining + Bitmask Indexing)
    hasher_(key) ──> mix64 (정수 키) 또는 FNV-1a 64-bit (바이트 버퍼)
         │
         ▼  bucket = hash & (bucketCount_ - 1)   [Load Factor > 0.75 시 2배 rehash]
    buckets_[0] ──> nullptr
    buckets_[1] ──> [key | val | next] ──> [key | val | next] ──> nullptr
    buckets_[2] ──> [key | val | next] ──> nullptr

[2] ds::Queue<T> (Circular Buffer, 원형 큐)
    ┌───┬───┬───┬───┬───┬───┬───┬───┐
    │   │   │ A │ B │ C │ D │   │   │   tail_ = (tail_ + 1) % cap_
    └───┴───┴───┴───┴───┴───┴───┴───┘   head_ = (head_ + 1) % cap_
              ▲               ▲
            head_           tail_

[3] ds::OrderedSet<T> (AVL Tree: |height(L) - height(R)| <= 1)
    불균형(|bf| > 1) 발생 시 LL(우회전), RR(좌회전), LR(좌->우), RL(우->좌) 회전 후
    inorder(root) 중위 순회로 정렬된 Vector<T> 반환
```

### 3.3 그래프 및 통합 인덱스 관계 (`Search/Graph.hpp`, `Search/Pathfinder.cpp`)

```mermaid
classDiagram
    class Graph {
        +int hour
        +double capLoad
        +Vector~Node~ nodes
        +Vector~Edge~ edges
        +HashMap~int,int~ idToIdx
        +addNode(stopId)
        +addEdge(Edge)
        +reachable(srcId)
        +shortestPath(srcId, dstId, alpha)
    }

    class Node {
        +int id
        +Vector~int~ out
        +Vector~int~ in
    }

    class Edge {
        +int u
        +int v
        +int srcId
        +int dstId
        +int routeId
        +string routeName
        +int seq
        +double travelTime
        +double load
        +double congestion
        +cost(alpha)
        +extremeCost()
    }

    class UnifiedStopIndex {
        +HashMap~int,int~ stopToDense
        +Vector~int~ denseToStop
        +Vector~Array_int_24~ nodeIdxInHour
        +build(graphs)
        +denseOf(stopId)
    }

    Graph "1" *-- "many" Node : stores in Vector
    Graph "1" *-- "many" Edge : stores in Vector
    Node "1" o-- "many" Edge : out / in edge indices
    UnifiedStopIndex ..> Graph : indexes 24 hourly graphs
```

### 3.4 바이너리 그래프 직렬화 포맷 (`BUSG` v2, Little-Endian)

```text
┌────────┬─────────┬──────┬─────────┬──────────┬──────────────────┬──────────┬────────────────────────┐
│ MAGIC  │ VERSION │ hour │ capLoad │ numNodes │ node.id[0..nn-1] │ numEdges │ Edge[0..ne-1]          │
│ "BUSG" │ int32=2 │int32 │ double  │  int32   │ int32 * numNodes │  int32   │ srcId, dstId, routeId, │
│  (4B)  │  (4B)   │ (4B) │  (8B)   │   (4B)   │                  │   (4B)   │ len+routeName, seq,    │
│        │         │      │         │          │                  │          │ travelTime, load, cong │
└────────┴─────────┴──────┴─────────┴──────────┴──────────────────┴──────────┴────────────────────────┘
```

- 로드 시 `MAX_ROUTE_NAME_LEN`, `MAX_GRAPH_RECORDS` 상한 검사로 손상된 바이너리 입력을 방어합니다.
- `nodes.reserve(nn)` 및 `idToIdx.reserve(nn * 2)`로 적재 시 불필요한 재할당/리해싱을 방지합니다.

---

## 4. 핵심 알고리즘

### 4.1 시간 의존 확장 상태 공간 다익스트라 (`shortestPathTimeDependent`)

단일 시간대 정적 최단 경로와 달리, 버스 이동 중 시각이 다음 시간대로 넘어갈 수 있습니다. 이를 반영하기 위해 정류장 인덱스 `dense`와 현재 시간대 `hour`를 결합한 **2차원 확장 상태 공간** $(v, h) \in \{0..N-1\} \times \{0..23\}$ 위에서 다익스트라 알고리즘을 수행합니다.

```mermaid
flowchart TD
    INIT["초기화: startState = (s, startHour)\nbestCost[startState] = 0, bestElapsed[startState] = 0\n최소 힙에 (0, 0, s, startHour) 삽입"]
    POP["최소 힙에서 최소 (cost, elapsed, u, curHour) 추출"]
    CHECK{"이미 더 좋은 상태가\n기록되었는가?"}
    GOAL{"u == dst인가?"}
    LOOK["graphs[curHour]에서 정류장 u의\n노드 인덱스 uInHour 조회"]
    EDGE["진출 간선 e 순회\n(hasData && travelTime >= 0 검사)"]
    TRANS["다음 상태 계산:\nnd = d + stepCost\nnt = elapsed + e.travelTime\nnextHour = ((startSec + floor(nt)) / 3600) mod 24"]
    RELAX{"(nd, nt)가\n(bestCost[vh], bestElapsed[vh])\n보다 작은가?"}
    PUSH["상태 갱신 및 역추적 배열 기록\n(prevDense, prevHour, prevEdge, prevStepDep)\n최소 힙에 (nd, nt, v, nextHour) 삽입"]
    RECON["prev* 배열 역추적 후\nds::reverse로 정방향 경로 복원"]

    INIT --> POP
    POP --> CHECK
    CHECK -- "Yes (Lazy Deletion)" --> POP
    CHECK -- "No" --> GOAL
    GOAL -- "Yes" --> RECON
    GOAL -- "No" --> LOOK
    LOOK --> EDGE
    EDGE --> TRANS
    TRANS --> RELAX
    RELAX -- "Yes" --> PUSH
    RELAX -- "No" --> EDGE
    PUSH --> EDGE
    EDGE -- "모든 간선 완료" --> POP
```

- **상태 인덱스 선형화**: `stateIdx(dense, h) = dense * 24 + h`로 1차원 배열(`ds::Vector`)에 배치하여 캐시 지역성을 높입니다.
- **우선순위 타이브레이크**: 비용 `cost`가 같을 경우 누적 소요시간 `elapsed`가 짧은 상태를 우선 선택합니다.
- **비-FIFO 시간대 전환 처리**: 시간대 경계 전후로 간선 비용이 변할 수 있으므로, 정점이 아니라 `(정류장, 시간대)` 쌍마다 최적 상태를 별도로 유지합니다.

### 4.2 도달성 탐색: 정적 BFS vs 시간 의존 다중 목적지 탐색

| 알고리즘 | 위치 | 사용 자료구조 | 동작 방식 |
| :--- | :--- | :--- | :--- |
| `Graph::reachable` | `Search/Graph.cpp` | `ds::Queue<int>`, `ds::Vector<char>` | 단일 시간대 그래프에서 출발 정류장으로부터 도달 가능한 모든 정류장을 BFS로 탐색 |
| `findReachableTargetsTimeDependent` | `Search/Pathfinder.cpp` | `UnifiedStopIndex`, `ds::PriorityQueue` | `--check-pairs` 모드에서 시간 경과에 따른 시간대 전환을 반영해 여러 목적지 후보(`dstIds`)의 도달 여부를 한 번의 탐색으로 판별 (모든 고유 타깃 도달 시 조기 종료) |

### 4.3 구간 혼잡도 추정 알고리즘 (`Postprocessing/congestion.cpp`)

노선별 정류장 순번과 월간 시간대별 승하차 통계를 결합해 각 방향 간선의 시간대별 혼잡도($0 \sim 1$)를 산출합니다.

```mermaid
flowchart LR
    M["1. RouteMatcher\n선행 0 제거 / 접미 알파벳 /\nUTF-8 최장 접두 / 출퇴근 매핑"]
    S["2. 정류장 순번 정렬 및 분배\nstd::map(seq -> stopId)\n중복 방문 정류장은 repeat 수로 균등 분할"]
    BAL["3. 시간대별 승하차 균형 보정\nf_h = sum(B_h) / sum(A_h)\n하차 A[i][h] *= f_h"]
    CUM["4. 누적 재차인원 스캔\ncum = max(cum + B - A, 0)\n일평균 재차 l = cum / days"]
    CAP["5. 99백분위수 정규화\nc = clamp(l / P99, 0, 1)\n일평균 탑승 1명 미만 시간대는 미운행(NaN)"]

    M --> S --> BAL --> CUM --> CAP
```

### 4.4 노선 토폴로지 정합, 정렬 및 공간 매칭

- **노선 순번 기반 간선 집합 차집합 (`Postprocessing/bus_edge.cpp`)**:
  - 노선별 정류장 목록을 `std::map<string, std::map<int, string>>`로 순번 정렬한 뒤, 인접 순번 `(seq, seq + 1)`을 `EdgeKey` 5-튜플로 구성해 `std::set<EdgeKey>`에 저장합니다.
  - 실측 운행시간 CSV에서 관측된 간선 집합(`observedEdges`)과 비교해 운행시간이 누락된 토폴로지 간선 및 고립 정류장까지 빠짐없이 보존합니다.
- **안정 병합 정렬 (`ds::stableSort`, `Search/Datastructure.hpp`)**:
  - Top-Down 병합 정렬(`mergeSortRange`)을 구현해 $O(N \log N)$ 시간 복잡도를 보장하며, 동명/근접 다중 후보 정류장 쌍(`pairOrder`)의 우선순위 정렬 등에 활용됩니다.
- **공간 거리 및 다단계 정류장 매칭 (`UI/bus_route_logic.py`)**:
  - **Haversine 공식**(`distance_between`, 지구 반지름 `6371.0 km`)으로 출발/도착 후보 정류장과 도보 환승 반경(`max_dist_km = 0.6 km`, 최대 `6`개)을 산출합니다.
  - 입력 해석은 `좌표 파싱 -> 정확 정류장/ARS 일치 -> Nominatim 지오코딩 -> 문자열 부분 일치 스코어링` 순으로 수행되며, `filter_reachable_stop_candidates`가 C++ `--check-pairs` 결과로 실제 연결 가능한 정류장 쌍만 필터링하고 `(출발 도보거리 + 도착 도보거리)` 최소 쌍을 기본값으로 선택합니다.

---

## 5. 모듈별 파일 구성

| 디렉터리 / 파일 | 역할 | 주요 알고리즘 및 자료구조 |
| :--- | :--- | :--- |
| `Postprocessing/bus_edge.cpp` | 노선-정류장-운행시간 CSV 결합 | `std::map` 순번 정렬, `std::set` 토폴로지 간선 차집합, RFC 4180 CSV 파서 |
| `Postprocessing/congestion.cpp` | 시간대별 재차인원 및 혼잡도 계산 | `RouteMatcher` 문자열 매칭, 승하차 균형 보정, 누적 재차 스캔, P99 백분위 정규화 |
| `Search/Datastructure.hpp` | 자체 C++ 자료구조/알고리즘 라이브러리 | `Array`, `Vector`, `Queue`, `PriorityQueue`, `HashMap`, `HashSet`, `OrderedSet`(AVL), `stableSort` |
| `Search/Graph.hpp`, `Graph.cpp` | 방향 멀티그래프 및 바이너리 I/O | `idToIdx` 해시 매핑, 인접/역인접 리스트, `BUSG` v2 직렬화, BFS, 정적 Dijkstra |
| `Search/Pathfinder.cpp` | 시간 의존 경로 탐색 C++ 엔진 | `UnifiedStopIndex`, 확장 상태 공간 `(stop, hour)` Dijkstra, 다중 목적지 도달성 탐색 |
| `UI/bus_route_logic.py`, `dashboard.py` | 공간 매칭, C++ 연동 및 웹 시각화 | Haversine 거리, 후보 정류장 연결성 필터링, 연속 구간 병합(`group_legs_with_styles`), Folium 지도 |
| `tests/test_pipeline.cpp`, `test_ui_pathfinder.py` | C++ / Python 파이프라인 통합 검증 | 그래프 단위 테스트, 바이너리 손상 방어, 시간 경계 전이 및 UI 연동 테스트 |
