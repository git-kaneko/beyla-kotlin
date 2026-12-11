# gap-local-vtfix: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| off | seq | spring-default | ON | k6 | 4852 | 4378 | 0/4378 (0.0%) | 4378/4852 (90.2%) | 0/4852 (0.0%) |
| on | seq | spring-default | ON | k6 | 4415 | 3960 | 0/3960 (0.0%) | 3958/4415 (89.6%) | 4363/4415 (98.8%) |

## 根になったスパンの内訳

- **off:seq:spring-default:agent**: `{'order-api · POST /orders': 4378}`
- **on:seq:spring-default:agent**: `{'order-api · POST /orders': 3960}`

## 1 トレースあたりのスパン数

- **off:seq:spring-default:agent**: `{'8': 4270, '10': 96, '12': 12}`
- **on:seq:spring-default:agent**: `{'7': 36, '8': 3826, '10': 64, '12': 32, '13': 1, '14': 1}`
