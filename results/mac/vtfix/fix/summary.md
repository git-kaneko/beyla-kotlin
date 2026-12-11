# fix: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| off | par | platform-per-task | ON | curl | 30 | 30 | 0/30 (0.0%) | 30/30 (100.0%) | 0/30 (0.0%) |
| off | par | spring-default | ON | curl | 30 | 30 | 0/30 (0.0%) | 30/30 (100.0%) | 0/30 (0.0%) |
| off | seq | spring-default | ON | curl | 30 | 30 | 0/30 (0.0%) | 30/30 (100.0%) | 0/30 (0.0%) |
| on | par | fixed-pool | ON | curl | 30 | 30 | 0/30 (0.0%) | 30/30 (100.0%) | 1/30 (3.3%) |
| on | par | jdk-vt-per-task | ON | curl | 30 | 30 | 0/30 (0.0%) | 30/30 (100.0%) | 26/30 (86.7%) |
| on | par | spring-default | ON | curl | 30 | 30 | 0/30 (0.0%) | 30/30 (100.0%) | 28/30 (93.3%) |
| on | seq | spring-default | ON | curl | 30 | 30 | 0/30 (0.0%) | 30/30 (100.0%) | 0/30 (0.0%) |

## 根になったスパンの内訳

- **off:par:platform-per-task:agent**: `{'order-api · POST /orders': 30}`
- **off:par:spring-default:agent**: `{'order-api · POST /orders': 30}`
- **off:seq:spring-default:agent**: `{'order-api · POST /orders': 30}`
- **on:par:fixed-pool:agent**: `{'order-api · POST /orders': 30}`
- **on:par:jdk-vt-per-task:agent**: `{'order-api · POST /orders': 30}`
- **on:par:spring-default:agent**: `{'order-api · POST /orders': 30}`
- **on:seq:spring-default:agent**: `{'order-api · POST /orders': 30}`

## 1 トレースあたりのスパン数

- **off:par:platform-per-task:agent**: `{'10': 30}`
- **off:par:spring-default:agent**: `{'10': 30}`
- **off:seq:spring-default:agent**: `{'10': 30}`
- **on:par:fixed-pool:agent**: `{'10': 30}`
- **on:par:jdk-vt-per-task:agent**: `{'10': 30}`
- **on:par:spring-default:agent**: `{'10': 30}`
- **on:seq:spring-default:agent**: `{'10': 30}`
