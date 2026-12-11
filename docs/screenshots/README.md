# 記事用のスクリーンショット

撮影: 2026-12-11、macOS + Docker Desktop、公式の `grafana/beyla:3.46.0`、Grafana 13.2.7 / Tempo 2.10.10。
Grafana の Explore(Tempo データソース、`kiosk`)をヘッドレス Chrome で 2 倍の解像度で撮り、クエリエディタを切り落とした。

| ファイル | 中身 | 条件 | トレース / クエリ |
| --- | --- | --- | --- |
| `tempo-trace-normal.png` | 正常な 1 トレース(10 スパン) | VT=OFF + 並列(Spring 既定) | `f7c2fa92f2333a60f05e375e1fb5b4e3` |
| `tempo-trace-split-orders.png` | 割れたトレースのうち入口側(4 スパン。下流の呼び出しがない) | VT=ON + 並列(Spring 既定) | `bfe77d9a9838a414762539aea7356fe4` |
| `tempo-trace-split-stock.png` | 割れて別トレースになった `GET /stock/*`(3 スパン) | 同上(上と同じリクエスト) | `aee6c010dbfb4bb74a7f6a582736cda3` |
| `tempo-search-split.png` | 3 リクエストが 9 トレースに割れた一覧 | 同上、12:13:52〜12:13:54 | `{ resource.service.namespace = "shop" }` |
| `tempo-traceql-fragments.png` | 断片(根が入口以外)だけを TraceQL で抜き出した一覧 | 同上 | `{ trace:rootService = "order-api" && trace:rootName != "POST /orders" }` |

- 一覧の一番下(12:13:52 の 3 本)は、アプリの再起動直後の 1 件目で、所要時間が長い
- `tempo-trace-normal.png` の直前に流した 1 件目(`5c522ac473bf34674889bcfbb83c5c67`、3.04 秒)も、起動直後なので使っていない
