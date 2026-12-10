package com.example.orderapi

import org.apache.hc.client5.http.config.ConnectionConfig
import org.apache.hc.client5.http.config.RequestConfig
import org.apache.hc.client5.http.impl.classic.HttpClients
import org.apache.hc.client5.http.impl.io.PoolingHttpClientConnectionManagerBuilder
import org.apache.hc.core5.util.Timeout
import org.springframework.context.annotation.Bean
import org.springframework.context.annotation.Configuration
import org.springframework.http.client.HttpComponentsClientHttpRequestFactory
import org.springframework.web.client.RestClient

/**
 * README 5 「アプリ側の決めごと」2: HTTP は RestClient(ブロッキング)。
 *
 * 実装に Apache HttpClient 5(classic)を選んでいるのには理由がある。
 *
 * Beyla の Java エージェントはトレースコンテキストを「スレッド」に紐付けて持つ。
 * そのため、送信側のソケット write が、受信側のリクエストスレッドと
 * 同じスレッドで起きてくれないと、traceparent の引き継ぎが切れる。
 *
 *   - JDK の HttpClient は内部の selector / executor スレッドで I/O する → 相性が悪い
 *   - Apache HttpClient 5 の classic は呼び出しスレッドで I/O する      → 相性がよい
 *
 * あわせて HTTP/1.1 の平文に固定している。Beyla は平文 HTTP ヘッダへの
 * traceparent 注入が一番素直に動く経路なので、HTTP/2 や TLS を挟まない。
 */
@Configuration(proxyBeanMethods = false)
class HttpClientConfig {

    @Bean
    fun inventoryRestClient(props: AppProperties): RestClient {
        val connectionManager = PoolingHttpClientConnectionManagerBuilder.create()
            .setDefaultConnectionConfig(
                ConnectionConfig.custom()
                    .setConnectTimeout(Timeout.ofMilliseconds(props.connectTimeoutMs))
                    .setSocketTimeout(Timeout.ofMilliseconds(props.readTimeoutMs))
                    .build(),
            )
            // 同時 50 以上をかける README 6 手順 3 でプールが詰まらないようにしておく。
            .setMaxConnTotal(props.maxConnections)
            .setMaxConnPerRoute(props.maxConnections)
            .build()

        val httpClient = HttpClients.custom()
            .setConnectionManager(connectionManager)
            .setDefaultRequestConfig(
                RequestConfig.custom()
                    .setConnectionRequestTimeout(Timeout.ofMilliseconds(props.readTimeoutMs))
                    .build(),
            )
            .build()

        return RestClient.builder()
            .baseUrl(props.inventoryBaseUrl)
            .requestFactory(HttpComponentsClientHttpRequestFactory(httpClient))
            .build()
    }
}
