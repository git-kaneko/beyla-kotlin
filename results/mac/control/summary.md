# control: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| off | par | spring-default | OFF | curl | 30 | 32 | 2/32 (6.2%) | 29/30 (96.7%) | 0/30 (0.0%) |
| on | par | spring-default | OFF | curl | 30 | 34 | 31/34 (91.2%) | 0/30 (0.0%) | 29/30 (96.7%) |
| on | seq | spring-default | OFF | curl | 30 | 30 | 0/30 (0.0%) | 30/30 (100.0%) | 0/30 (0.0%) |

## 根になったスパンの内訳

- **off:par:spring-default:noagent**: `{'order-api · POST /orders': 30, 'order-api · GET /stock/*': 1, 'order-api · GET /price/*': 1}`
- **on:par:spring-default:noagent**: `{'order-api · POST /orders': 32, 'order-api · INSERT orders': 29, 'inventory-api · SELECT stock': 3, 'order-api · GET /stock/*': 1, 'inventory-api · SELECT price': 1}`
- **on:seq:spring-default:noagent**: `{'order-api · POST /orders': 30}`

## 1 トレースあたりのスパン数

- **off:par:spring-default:noagent**: `{'3': 2, '4': 1, '10': 29}`
- **on:par:spring-default:noagent**: `{'1': 1, '3': 2, '6': 2, '7': 17, '8': 1, '10': 3, '13': 3, '15': 1, '17': 1, '19': 1, '22': 1, '28': 1}`
- **on:seq:spring-default:noagent**: `{'10': 30}`
