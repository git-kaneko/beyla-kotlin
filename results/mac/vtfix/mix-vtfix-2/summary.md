# mix-vtfix-2: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| on | mix | spring-default | ON | k6 | 4800 | 4363 | 0/4363 (0.0%) | 4363/4800 (90.9%) | 4629/4800 (96.4%) |

## 根になったスパンの内訳

- **on:mix:spring-default:agent**: `{'order-api · POST /orders': 4363}`

## 1 トレースあたりのスパン数

- **on:mix:spring-default:agent**: `{'8': 4295, '10': 24, '12': 29, '14': 15}`
