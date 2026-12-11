# base: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| on | par | fixed-pool | ON | curl | 30 | 90 | 60/90 (66.7%) | 0/30 (0.0%) | 0/30 (0.0%) |
| on | par | jdk-vt-per-task | ON | curl | 30 | 90 | 58/90 (64.4%) | 0/30 (0.0%) | 25/30 (83.3%) |
| on | par | spring-default | ON | curl | 30 | 90 | 58/90 (64.4%) | 0/30 (0.0%) | 27/30 (90.0%) |

## 根になったスパンの内訳

- **on:par:fixed-pool:agent**: `{'order-api · GET /stock/*': 30, 'order-api · GET /price/*': 30, 'order-api · POST /orders': 30}`
- **on:par:jdk-vt-per-task:agent**: `{'order-api · POST /orders': 30, 'order-api · GET /price/*': 29, 'order-api · GET /stock/*': 29}`
- **on:par:spring-default:agent**: `{'order-api · POST /orders': 30, 'order-api · GET /price/*': 29, 'order-api · GET /stock/*': 29}`

## 1 トレースあたりのスパン数

- **on:par:fixed-pool:agent**: `{'3': 60, '4': 30}`
- **on:par:jdk-vt-per-task:agent**: `{'2': 2, '3': 58, '4': 30}`
- **on:par:spring-default:agent**: `{'2': 2, '3': 58, '4': 30}`
