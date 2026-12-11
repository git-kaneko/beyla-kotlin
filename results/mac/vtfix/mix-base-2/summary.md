# mix-base-2: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| on | mix | spring-default | ON | k6 | 4850 | 8834 | 4456/8834 (50.4%) | 2141/4850 (44.1%) | 4743/4850 (97.8%) |

## 根になったスパンの内訳

- **on:mix:spring-default:agent**: `{'order-api · POST /orders': 4376, 'order-api · GET /price/*': 2230, 'order-api · GET /stock/*': 2226}`

## 1 トレースあたりのスパン数

- **on:mix:spring-default:agent**: `{'1': 1, '2': 2214, '3': 4397, '4': 23, '5': 58, '8': 2104, '10': 27, '11': 3, '12': 7}`
