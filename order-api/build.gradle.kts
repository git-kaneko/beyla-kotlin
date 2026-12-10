dependencies {
    implementation("org.springframework.boot:spring-boot-starter-web")
    implementation("org.springframework.boot:spring-boot-starter-jdbc")
    // HttpClientConfig.kt のコメント参照:
    // 呼び出しスレッドで I/O する HTTP クライアントが必要なので classic を使う。
    implementation("org.apache.httpcomponents.client5:httpclient5")
    runtimeOnly("org.postgresql:postgresql")

    // README 5 「アプリ側の決めごと」3:
    // OpenTelemetry / Micrometer Tracing の依存はあえて入れない。
}

tasks.named<org.springframework.boot.gradle.tasks.bundling.BootJar>("bootJar") {
    archiveFileName.set("app.jar")
}
