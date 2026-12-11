# k6-base: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| on | par | spring-default | ON | k6 | 4800 | 12268 | 8182/12268 (66.7%) | 0/4800 (0.0%) | 4700/4800 (97.9%) |
| on | seq | spring-default | ON | k6 | 3699 | 3346 | 0/3346 (0.0%) | 3346/3699 (90.5%) | 3616/3699 (97.8%) |

## 根になったスパンの内訳

- **on:par:spring-default:agent**: `{'order-api · GET /price/*': 4104, 'order-api · GET /stock/*': 4078, 'order-api · POST /orders': 4075}`
- **on:seq:spring-default:agent**: `{'order-api · POST /orders': 3346}`

## 1 トレースあたりのスパン数

- **on:par:spring-default:agent**: `{'1': 26, '2': 4034, '3': 8050, '4': 50, '5': 108}`
- **on:seq:spring-default:agent**: `{'8': 3241, '10': 101, '12': 4}`
