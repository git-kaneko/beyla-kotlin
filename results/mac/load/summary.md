# load: スレッドの受け渡し方ごとのトレースの形

`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。

| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| off | seq | spring-default | ON | k6 | 4850 | 4850 | 0/4850 (0.0%) | 4848/4850 (100.0%) | 0/4850 (0.0%) |
| off | seq | spring-default | OFF | k6 | 4800 | 4800 | 0/4800 (0.0%) | 4800/4800 (100.0%) | 0/4800 (0.0%) |
| on | seq | spring-default | ON | k6 | 4800 | 4800 | 0/4800 (0.0%) | 4796/4800 (99.9%) | 4709/4800 (98.1%) |
| on | seq | spring-default | OFF | k6 | 4765 | 12266 | 8035/12266 (65.5%) | 967/4765 (20.3%) | 4611/4765 (96.8%) |

## 根になったスパンの内訳

- **off:seq:spring-default:agent**: `{'order-api · POST /orders': 4850}`
- **off:seq:spring-default:noagent**: `{'order-api · POST /orders': 4800}`
- **on:seq:spring-default:agent**: `{'order-api · POST /orders': 4800}`
- **on:seq:spring-default:noagent**: `{'order-api · POST /orders': 4768, 'order-api · INSERT orders': 2139, 'inventory-api · SELECT stock': 1850, 'inventory-api · SELECT price': 1800, 'order-api · GET /price/*': 1702, 'order-api · GET /stock/*': 1626}`

## 1 トレースあたりのスパン数

- **off:seq:spring-default:agent**: `{'6': 1, '8': 4747, '9': 1, '10': 99, '12': 2}`
- **off:seq:spring-default:noagent**: `{'8': 4705, '10': 77, '12': 18}`
- **on:seq:spring-default:agent**: `{'6': 2, '8': 4685, '9': 2, '10': 84, '12': 27}`
- **on:seq:spring-default:noagent**: `{'1': 6577, '2': 1897, '3': 1441, '4': 511, '5': 239, '6': 151, '7': 262, '8': 307, '9': 127, '10': 94, '11': 98, '12': 72, '13': 64, '14': 44, '15': 37, '16': 37, '17': 35, '18': 29, '19': 22, '20': 25, '21': 16, '22': 11, '23': 15, '24': 13, '25': 10, '26': 18, '27': 13, '28': 9, '29': 6, '30': 11, '31': 7, '32': 5, '33': 5, '34': 6, '35': 1, '36': 3, '37': 3, '38': 4, '39': 4, '40': 4, '41': 3, '42': 1, '43': 3, '44': 1, '45': 1, '46': 5, '47': 2, '48': 1, '49': 1, '50': 1, '52': 2, '53': 1, '57': 1, '58': 1, '59': 1, '60': 1, '62': 1, '64': 1, '67': 1, '72': 1, '74': 1, '76': 1, '90': 1}`
