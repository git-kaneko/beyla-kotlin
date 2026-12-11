# gap-3.46.0: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| on | seq | spring-default | ON | k6 | 4871 | 4871 | 0/4871 (0.0%) | 4869/4871 (100.0%) | 4739/4871 (97.3%) |

## 根になったスパンの内訳

- **on:seq:spring-default:agent**: `{'order-api · POST /orders': 4871}`

## 1 トレースあたりのスパン数

- **on:seq:spring-default:agent**: `{'6': 1, '8': 4761, '9': 1, '10': 90, '12': 17, '14': 1}`
