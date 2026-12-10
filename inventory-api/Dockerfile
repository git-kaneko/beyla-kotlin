# ビルドコンテキストはリポジトリルート(compose.yaml 側で context: . にしてある)。
# マルチモジュールの Gradle ビルドをそのまま動かすため。
#
# ビルドにも Temurin 21 を使い、Gradle は wrapper で固定する。
# gradle 公式イメージのタグに依存しないので、バージョンがずれにくい。
FROM eclipse-temurin:21-jdk-noble AS build
WORKDIR /src

# 依存解決だけ先に済ませて、src の変更でキャッシュが飛ばないようにする。
COPY gradlew ./
COPY gradle gradle
COPY settings.gradle.kts build.gradle.kts gradle.properties ./
COPY order-api/build.gradle.kts order-api/
COPY inventory-api/build.gradle.kts inventory-api/
RUN ./gradlew --no-daemon :inventory-api:dependencies --configuration runtimeClasspath > /dev/null

COPY inventory-api/src inventory-api/src
RUN ./gradlew --no-daemon :inventory-api:bootJar

# README 5 「アプリ側の決めごと」1: JDK 21 以上、HotSpot 系(Temurin)。
#
# JRE ではなく JDK イメージにしてある。Beyla は Java エージェントを
# 動的に注入する(README 2「JVM での動作」)ので、うまくいかないときに
# コンテナ内の jcmd / jps で切り分けできるほうがよい。
FROM eclipse-temurin:21-jdk-noble
WORKDIR /app

# README 5 「アプリ側の決めごと」5:
# ルート FS は書き込み可のままにする(compose で read_only: true を付けない)。
# Beyla の Java エージェント注入は、対象プロセスのファイルシステムが
# 書き込み可能であることを必要とするため。

COPY --from=build /src/inventory-api/build/libs/app.jar /app/app.jar

EXPOSE 8081
ENTRYPOINT ["java", "-XX:+UseG1GC", "-XX:MaxRAMPercentage=70", "-jar", "/app/app.jar"]
