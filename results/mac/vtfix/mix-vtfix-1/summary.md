# mix-vtfix-1: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| on | mix | spring-default | ON | k6 | 4834 | 4834 | 0/4834 (0.0%) | 4834/4834 (100.0%) | 4579/4834 (94.7%) |

## 根になったスパンの内訳

- **on:mix:spring-default:agent**: `{'order-api · POST /orders': 4834}`

## 1 トレースあたりのスパン数

- **on:mix:spring-default:agent**: `{'8': 4754, '10': 33, '12': 25, '14': 22}`
