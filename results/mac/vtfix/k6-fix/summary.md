# k6-fix: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| on | par | spring-default | ON | k6 | 4801 | 4367 | 0/4367 (0.0%) | 4367/4801 (91.0%) | 4682/4801 (97.5%) |
| on | seq | spring-default | ON | k6 | 4750 | 4369 | 0/4369 (0.0%) | 4367/4750 (91.9%) | 4694/4750 (98.8%) |

## 根になったスパンの内訳

- **on:par:spring-default:agent**: `{'order-api · POST /orders': 4367}`
- **on:seq:spring-default:agent**: `{'order-api · POST /orders': 4369}`

## 1 トレースあたりのスパン数

- **on:par:spring-default:agent**: `{'8': 4296, '10': 36, '12': 18, '14': 17}`
- **on:seq:spring-default:agent**: `{'6': 1, '8': 4255, '9': 1, '10': 95, '12': 17}`
