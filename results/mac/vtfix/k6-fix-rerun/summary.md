# k6-fix-rerun: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| on | par | spring-default | ON | k6 | 4686 | 4391 | 0/4391 (0.0%) | 4387/4686 (93.6%) | 4522/4686 (96.5%) |

## 根になったスパンの内訳

- **on:par:spring-default:agent**: `{'order-api · POST /orders': 4391}`

## 1 トレースあたりのスパン数

- **on:par:spring-default:agent**: `{'6': 2, '8': 4324, '9': 2, '10': 22, '12': 22, '14': 19}`
