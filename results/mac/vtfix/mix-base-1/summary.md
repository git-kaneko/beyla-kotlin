# mix-base-1: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| on | mix | spring-default | ON | k6 | 4850 | 9588 | 4738/9588 (49.4%) | 2481/4850 (51.2%) | 4688/4850 (96.7%) |

## 根になったスパンの内訳

- **on:mix:spring-default:agent**: `{'order-api · POST /orders': 4850, 'order-api · GET /price/*': 2369, 'order-api · GET /stock/*': 2369}`

## 1 トレースあたりのスパン数

- **on:mix:spring-default:agent**: `{'2': 2342, '3': 4672, '4': 27, '5': 66, '8': 2452, '10': 13, '12': 16}`
