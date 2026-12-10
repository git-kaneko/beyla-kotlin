# 仮想スレッド × 並列呼び出し の 2×2 比較

各セル 30 リクエスト(`POST /orders`)。Beyla 3.46.0 / カーネル 6.18.58.1-microsoft-standard-WSL2 / `CONTEXT_PROPAGATION=all`。

| 構成 | トレース数 | スパン数 | 根が client (断片) | 入口トレース | 期待どおりの形 |
| --- | ---: | ---: | ---: | ---: | ---: |
| VT=OFF + 直列 | 33 | 330 | 0 (0.0%) | 33 | **33/33 (100.0%)** |
| VT=OFF + 並列 | 32 | 299 | 1 (3.1%) | 29 | **29/32 (90.6%)** |
| VT=ON  + 直列 | 33 | 330 | 0 (0.0%) | 33 | **33/33 (100.0%)** |
| VT=ON  + 並列 | 99 | 330 | 66 (66.7%) | 33 | **0/99 (0.0%)** |

## 根になったスパンの内訳

- **VT=OFF + 直列**: `{'order-api · POST /orders': 33}`
- **VT=OFF + 並列**: `{'order-api · POST /orders': 29, 'order-api · INSERT orders': 1, 'inventory-api · GET /price/{sku}': 1, 'inventory-api · GET /stock/{sku}': 1}`
- **VT=ON  + 直列**: `{'order-api · POST /orders': 33}`
- **VT=ON  + 並列**: `{'order-api · GET /stock/*': 33, 'order-api · GET /price/*': 33, 'order-api · POST /orders': 33}`

## 1 トレースあたりのスパン数

正常なら 10 スパン(order server / in queue / processing / client×2 / inventory server×2 / SQL×3)。

- **VT=OFF + 直列**: `{'10': 33}`
- **VT=OFF + 並列**: `{'1': 1, '4': 2, '10': 29}`
- **VT=ON  + 直列**: `{'10': 33}`
- **VT=ON  + 並列**: `{'3': 66, '4': 33}`

## 注記: 30 リクエストなのにトレースが 33 本ある理由(2026-12-10 追記)

集計の時間窓は各構成 5〜7 秒(`results/ctl-*.json` の `window`)で、別の構成の計測とは 1 分以上離れている。
VT=ON + 並列では入口トレース 33 本がすべて「4 スパンで切れた形」なので、余分な 3 件も同じ構成で流したリクエストである。
30 件の前に確認用に 3 件流したものが時間窓に入ったと推測される。当日の操作の記録は残っていない。

この表は手で実行したもの。再実行できる形は `scripts/matrix.sh` にした(リクエスト数はアプリのログから数え、ウォームアップは時間窓から外す)。
