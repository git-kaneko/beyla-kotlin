dependencies {
    implementation("org.springframework.boot:spring-boot-starter-web")
    implementation("org.springframework.boot:spring-boot-starter-jdbc")
    runtimeOnly("org.postgresql:postgresql")

    // README 5 「アプリ側の決めごと」3:
    // OpenTelemetry / Micrometer Tracing の依存はあえて入れない。
    // Beyla が eBPF 側で作るスパンと二重計上させないため。
}

tasks.named<org.springframework.boot.gradle.tasks.bundling.BootJar>("bootJar") {
    archiveFileName.set("app.jar")
}
