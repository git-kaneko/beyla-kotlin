# gap-local-base: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| on | seq | spring-default | ON | k6 | 4582 | 4582 | 0/4582 (0.0%) | 4582/4582 (100.0%) | 4466/4582 (97.5%) |

## 根になったスパンの内訳

- **on:seq:spring-default:agent**: `{'order-api · POST /orders': 4582}`

## 1 トレースあたりのスパン数

- **on:seq:spring-default:agent**: `{'8': 4499, '10': 52, '12': 31}`
